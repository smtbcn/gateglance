import Darwin
import Foundation
import XCTest
@testable import GateGlanceCore
@testable import GateGlanceHelperCore

// MARK: Takılma testleri için sınırlı bekleme

/// FIFO'da okumak için bekleyen (açılışta takılan) okuyucuyu çözer: yazma ucu bloklamadan açılıp kapatılır.
func unblockFIFO(_ path: String) {
    let fd = open(path, O_WRONLY | O_NONBLOCK)
    if fd >= 0 { close(fd) }
}

private final class ResultBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Result<T, Error>?
    func set(_ result: Result<T, Error>) { lock.lock(); value = result; lock.unlock() }
    var result: Result<T, Error>? { lock.lock(); defer { lock.unlock() }; return value }
}

/// İşi ayrı bir thread'de koşar. `seconds` içinde bitmezse nil döner; o durumda iş bitene dek (en çok 10 sn)
/// `unblock` yinelenir ki test kendi takılı thread'ini geride bırakmasın.
func bounded<T>(_ seconds: TimeInterval, unblock: @escaping () -> Void, _ work: @escaping () throws -> T) -> Result<T, Error>? {
    let box = ResultBox<T>()
    let done = DispatchSemaphore(value: 0)
    let thread = Thread {
        box.set(Result { try work() })
        done.signal()
    }
    thread.start()
    if done.wait(timeout: .now() + seconds) == .success { return box.result }
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline {
        unblock()
        if done.wait(timeout: .now() + .milliseconds(50)) == .success { break }
    }
    return nil
}

/// `bounded`'ın eşzamansız biçimi: iş bir görevde koşar; süre dolarsa nil döner ve iş bitene dek `unblock` yinelenir.
func boundedAsync<T: Sendable>(
    _ seconds: TimeInterval, unblock: @escaping () -> Void, _ work: @escaping @Sendable () async throws -> T
) async -> Result<T, Error>? {
    let box = ResultBox<T>()
    let task = Task {
        do { box.set(.success(try await work())) } catch { box.set(.failure(error)) }
    }
    let finished = await eventually(timeout: seconds) { box.result != nil }
    if finished { return box.result }
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline, box.result == nil {
        unblock()
        try? await Task.sleep(for: .milliseconds(50))
    }
    _ = await task.result
    return nil
}

private func registrationError<T>(_ result: Result<T, Error>?) -> RegistrationError? {
    guard case .failure(let error)? = result else { return nil }
    return error as? RegistrationError
}

// MARK: Paket gezici

final class BundleWalkTests: XCTestCase {
    var directory: URL!
    var app: URL!

    override func setUpWithError() throws {
        let base = URL(fileURLWithPath: ProcessPaths.resolved(NSTemporaryDirectory()), isDirectory: true)
        directory = base.appendingPathComponent("gg-walk-\(UUID().uuidString.prefix(8))", isDirectory: true)
        app = directory.appendingPathComponent("Deneme.app", isDirectory: true)
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents/Frameworks/K.framework/Versions/A"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: app.appendingPathComponent("Contents/MacOS/Deneme"))
        try Data("y".utf8).write(to: app.appendingPathComponent("Contents/Info.plist"))
        try Data("z".utf8).write(to: app.appendingPathComponent("Contents/Frameworks/K.framework/Versions/A/K"))
    }

    override func tearDown() {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func link(_ relative: String, to target: String) throws {
        try FileManager.default.createSymbolicLink(atPath: app.appendingPathComponent(relative).path, withDestinationPath: target)
    }

    private func problem(_ root: URL? = nil, maxEntries: Int = BundleWalk.maxEntries, maxDepth: Int = BundleWalk.maxDepth) -> BundleWalk.Problem? {
        do {
            try BundleWalk.check(root ?? app, maxEntries: maxEntries, maxDepth: maxDepth)
            return nil
        } catch let problem as BundleWalk.Problem {
            return problem
        } catch {
            XCTFail("beklenmeyen hata: \(error)")
            return nil
        }
    }

    /// Düz dosya, klasör ve paket içini gösteren göreli bağlar (çerçeve düzeni) kabul edilir.
    func testOrdinaryBundleWithInnerLinksPasses() throws {
        try link("Contents/Frameworks/K.framework/Versions/Current", to: "A")
        try link("Contents/Frameworks/K.framework/K", to: "Versions/Current/K")
        try link("Contents/Bozuk", to: "olmayan-dosya")
        XCTAssertNil(problem())
    }

    func testFIFOIsRefused() throws {
        let fifo = app.appendingPathComponent("Contents/MacOS/boru").path
        XCTAssertEqual(mkfifo(fifo, 0o600), 0)
        XCTAssertEqual(problem(), .specialFile(fifo))
    }

    func testSocketIsRefused() throws {
        // Soket yolu 104 baytı geçemez; kısa yol için gezilen kökü kısa tutuyoruz.
        let short = directory.appendingPathComponent("s.app", isDirectory: true)
        try FileManager.default.createDirectory(at: short, withIntermediateDirectories: true)
        let path = short.appendingPathComponent("k").path
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        XCTAssertLessThan(bytes.count, MemoryLayout.size(ofValue: address.sun_path))
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            for (index, byte) in bytes.enumerated() { buffer[index] = byte }
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        XCTAssertEqual(bound, 0, String(cString: strerror(errno)))
        XCTAssertEqual(problem(short), .specialFile(path))
    }

    /// Paket dışını gösteren bağ (mutlak yol ya da `..`) reddedilir; aygıta giden bağ da bu yoldan düşer.
    func testLinksLeavingTheBundleAreRefused() throws {
        for (index, target) in ["/dev/null", "/etc/hosts", "../Disari", "MacOS/../../Disari", "a/../b", ""].enumerated() {
            let name = "Contents/bag\(index)"
            if target.isEmpty {
                // Boş hedefli bağ kurulamaz; bu vaka atlanır.
                continue
            }
            try link(name, to: target)
            let path = app.appendingPathComponent(name).path
            XCTAssertEqual(problem(), .outsideLink(path), target)
            try FileManager.default.removeItem(atPath: path)
        }
        XCTAssertNil(problem())
    }

    func testEntryAndDepthLimits() throws {
        // Kurulumdaki girdiler: Contents, MacOS, Deneme, Info.plist, Frameworks, K.framework, Versions, A, K = 9.
        XCTAssertNil(problem(maxEntries: 9))
        XCTAssertEqual(problem(maxEntries: 8), .tooManyEntries)
        // En derin klasör Contents/Frameworks/K.framework/Versions/A: 5 düzey.
        XCTAssertNil(problem(maxDepth: 5))
        XCTAssertEqual(problem(maxDepth: 4), .tooDeep)
        XCTAssertGreaterThanOrEqual(BundleWalk.maxEntries, 1000, "gerçek paket sınıra takılmamalı")
    }

    func testRootMustBeARealDirectory() throws {
        let file = directory.appendingPathComponent("dosya.app")
        try Data().write(to: file)
        XCTAssertEqual(problem(file), .notDirectory)
        let linked = directory.appendingPathComponent("bag.app")
        try FileManager.default.createSymbolicLink(atPath: linked.path, withDestinationPath: app.path)
        XCTAssertEqual(problem(linked), .notDirectory, "kök bağ olamaz; çağıran yolu önceden çözer")
        XCTAssertNotNil(problem(directory.appendingPathComponent("yok.app")))
    }
}

// MARK: Gerçek denetçi ve tanıtma hizmetinin takılmaya karşı davranışı

private let stubInfo = BundleInfo(identifier: HelperInstallation.appIdentifier, cdhash: String(repeating: "cd", count: 20), build: 5, teamID: "ABCDE12345")

/// Yolu `stallSuffix` ile biten paketin incelemesinde `release` çağrılana dek takılır; diğerlerine hemen yanıt verir.
private final class StallingInspector: BundleInspector, @unchecked Sendable {
    let stallSuffix: String
    private let gate = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var entered = 0
    private var left = 0

    init(stallSuffix: String = "Takilan.app") { self.stallSuffix = stallSuffix }

    var stalled: Int { lock.lock(); defer { lock.unlock() }; return entered - left }

    func inspect(bundleURL: URL, requirement: String) throws -> BundleInfo {
        if bundleURL.path.hasSuffix(stallSuffix) {
            lock.lock(); entered += 1; lock.unlock()
            gate.wait()
            lock.lock(); left += 1; lock.unlock()
        }
        return stubInfo
    }

    func release(_ count: Int = 1) { for _ in 0..<count { gate.signal() } }
}

/// Paketin ana ikilisini FIFO ile değiştirir (gerçek denetçinin takıldığı biçim).
private func replaceWithFIFO(_ path: String) -> Bool {
    unlink(path)
    return mkfifo(path, 0o600) == 0
}

/// `Yaris.app` için gerçek denetçiyi fikstür paketinin kopyasıyla ve gezintiden sonra ana ikiliyi FIFO ile değiştiren
/// kancayla çalıştırır.
private struct RacingInspector: BundleInspector {
    let copy: URL
    let fifo: String

    func inspect(bundleURL: URL, requirement: String) throws -> BundleInfo {
        guard bundleURL.lastPathComponent == "Yaris.app" else { return stubInfo }
        let fifo = self.fifo
        let real = SecBundleInspector(afterWalk: { _ in _ = replaceWithFIFO(fifo) })
        _ = try real.inspect(bundleURL: copy, requirement: "identifier \"\(Fixtures.appIdentifier)\"")
        return stubInfo
    }
}

final class RegistrarInspectionTests: XCTestCase {
    var root: TestRoot!
    let team = "ABCDE12345"
    let caller: UInt32 = 501

    override func setUpWithError() throws { root = try TestRoot() }
    override func tearDown() { root?.cleanup() }

    private func registrar(_ inspector: BundleInspector, timeout: Duration = .seconds(30), slots: Int = 2) -> VersionRegistrar {
        VersionRegistrar(
            policyFile: root.paths.clientPolicyFile, owner: geteuid(), teamID: team, inspector: inspector, gate: RecordingGate(),
            inspectionTimeout: timeout, maxConcurrentInspections: slots
        )
    }

    private func register(_ registrar: VersionRegistrar, _ name: String) async throws -> BundleInfo {
        try await registrar.register(bundlePath: "/x/\(name)", authorization: Data(count: 32), callerUID: caller)
    }

    private func fixtureCopy(_ name: String = "Kopya.app") throws -> URL {
        let copy = root.directory.appendingPathComponent(name)
        try FileManager.default.copyItem(at: Fixtures.shared.appBundle, to: copy)
        return copy
    }

    /// Paket içinde FIFO varsa (ana ikili, Info.plist ya da imza kaydı yerine ya da yeni dosya olarak) gerçek denetçi
    /// takılmadan reddeder.
    func testRealInspectorRefusesBundleWithFIFOWithoutHanging() throws {
        let places = ["Contents/MacOS/client", "Contents/Info.plist", "Contents/_CodeSignature/CodeResources", "Contents/MacOS/boru"]
        for (index, place) in places.enumerated() {
            let copy = try fixtureCopy("Kopya\(index).app")
            let fifo = copy.appendingPathComponent(place).path
            XCTAssertTrue(replaceWithFIFO(fifo), place)
            let started = Date()
            let result = bounded(5, unblock: { unblockFIFO(fifo) }) {
                try SecBundleInspector().inspect(bundleURL: copy, requirement: "identifier \"\(Fixtures.appIdentifier)\"")
            }
            XCTAssertNotNil(result, "denetçi FIFO'da takıldı: \(place)")
            XCTAssertEqual(registrationError(result), .invalidBundle, place)
            XCTAssertLessThan(Date().timeIntervalSince(started), 5, place)
        }
    }

    /// Takılan bir inceleme sürerken tanıtma hizmeti başka isteklere yanıt verir.
    func testStalledInspectionDoesNotBlockOtherRequests() async throws {
        let inspector = StallingInspector()
        let registrar = registrar(inspector)
        let stuck = Task { try await self.register(registrar, "Takilan.app") }
        let entered = await eventually(timeout: 5) { inspector.stalled == 1 }
        XCTAssertTrue(entered)
        let other = await boundedAsync(5, unblock: { inspector.release() }) { try await self.register(registrar, "GateGlance.app") }
        XCTAssertNotNil(other, "takılan inceleme hizmeti kilitledi")
        if case .failure(let error)? = other { XCTFail("ikinci istek reddedildi: \(error)") }
        inspector.release(2)
        _ = await stuck.result
    }

    /// İnceleme zaman sınırını aşarsa istek `invalidBundle` ile biter; takılı thread yuvasını bitene dek tutar.
    func testInspectionHasATimeLimitAndKeepsItsSlotUntilItEnds() async throws {
        let inspector = StallingInspector()
        let registrar = registrar(inspector, timeout: .milliseconds(300), slots: 1)
        let stuck = await boundedAsync(5, unblock: { inspector.release() }) { try await self.register(registrar, "Takilan.app") }
        XCTAssertNotNil(stuck, "zaman sınırı işlemedi")
        XCTAssertEqual(registrationError(stuck), .invalidBundle)
        XCTAssertEqual(inspector.stalled, 1, "thread hâlâ takılı olmalı")

        let whileStuck = await boundedAsync(5, unblock: { inspector.release() }) { try await self.register(registrar, "GateGlance.app") }
        XCTAssertEqual(registrationError(whileStuck), .busy, "tek yuva takılı incelemede")

        inspector.release()
        let freed = await eventually(timeout: 5) { inspector.stalled == 0 }
        XCTAssertTrue(freed)
        var accepted = false
        let deadline = Date().addingTimeInterval(5)
        while !accepted, Date() < deadline {
            do {
                _ = try await register(registrar, "GateGlance.app")
                accepted = true
            } catch RegistrationError.busy {
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        XCTAssertTrue(accepted, "yuva thread bitince boşalmalı")
    }

    /// Eşzamanlı inceleme sayısı sınırlıdır: sınır doluyken yeni istek beklemeden `busy` alır.
    func testConcurrentInspectionsAreLimited() async throws {
        let inspector = StallingInspector()
        let registrar = registrar(inspector, slots: 2)
        let first = Task { try await self.register(registrar, "Takilan.app") }
        let second = Task { try await self.register(registrar, "Takilan.app") }
        let entered = await eventually(timeout: 5) { inspector.stalled == 2 }
        XCTAssertTrue(entered)
        let third = await boundedAsync(5, unblock: { inspector.release(2) }) { try await self.register(registrar, "GateGlance.app") }
        XCTAssertEqual(registrationError(third), .busy)
        inspector.release(2)
        _ = await first.result
        _ = await second.result
    }

    /// Gezintiden sonra araya konan FIFO da hizmeti kilitlemez: zaman sınırı işler, hizmet sonra da yanıt verir.
    func testFIFOSlippedInAfterTheWalkCannotLockTheService() async throws {
        let copy = try fixtureCopy()
        let fifo = copy.appendingPathComponent("Contents/MacOS/client").path
        let registrar = registrar(RacingInspector(copy: copy, fifo: fifo), timeout: .seconds(1))
        let raced = await boundedAsync(8, unblock: { unblockFIFO(fifo) }) { try await self.register(registrar, "Yaris.app") }
        XCTAssertNotNil(raced, "araya konan FIFO hizmeti kilitledi")
        XCTAssertEqual(registrationError(raced), .invalidBundle)
        var info = stat()
        XCTAssertEqual(lstat(fifo, &info), 0)
        XCTAssertEqual(info.st_mode & S_IFMT, S_IFIFO, "kanca ana ikiliyi FIFO ile değiştirmiş olmalı")

        let after = await boundedAsync(5, unblock: { unblockFIFO(fifo) }) { try await self.register(registrar, "GateGlance.app") }
        XCTAssertNotNil(after)
        if case .failure(let error)? = after { XCTFail("hizmet sonra yanıt vermedi: \(error)") }
        // Takılı denetçi thread'ini çöz (yoksa test süreci kapanana dek bekler).
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline {
            unblockFIFO(fifo)
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Yardımcının her tanıtma hatası uygulamada kendi hatasına düşer (bilinmeyen kod sayılmaz); `busy` dahil.
    func testEveryRegistrationErrorReachesTheAppAsItself() {
        let all: [RegistrationError] = [.disabledForAdHoc, .invalidBundle, .buildTooLow, .ownerMismatch, .authorizationFailed, .setupIncomplete, .storage, .busy]
        for error in all {
            XCTAssertNotEqual(HelperRegistrationError(wire: error.wire), .helperUnavailable, "\(error)")
        }
        XCTAssertEqual(HelperRegistrationError(wire: RegistrationError.busy.wire), .busy)
    }
}
