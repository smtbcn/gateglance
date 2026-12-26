import CryptoKit
import Darwin
import Foundation
import Security
import XCTest
@testable import GateGlanceCore
@testable import GateGlanceHelperCore

// MARK: Bekleme

/// Koşul sağlanana kadar 10 ms aralıkla yoklar (sabit uyku yok). Süre dolarsa false.
func eventually(timeout: TimeInterval = 15, _ condition: () async -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return await condition()
}

func waitForStatus(_ controller: TunnelController, timeout: TimeInterval = 15, _ predicate: @escaping (TunnelStatus) -> Bool) async -> Bool {
    await eventually(timeout: timeout) { predicate(await controller.status()) }
}

// MARK: Süreç yardımcıları (yalnız testin kendi geçici klasöründeki süreçler)

enum TestProcesses {
    /// Liste alınamazsa test düşer: boş liste "kalan süreç yok" diye okunmamalı.
    static func allPIDs() -> [Int32] {
        do {
            return try SystemExternalScanner.allPIDs()
        } catch {
            XCTFail("süreç listesi alınamadı, kalan süreçler denetlenemiyor")
            return []
        }
    }

    /// Yolu verilen önekle başlayan canlı süreçler.
    static func pids(withPathPrefix prefix: String) -> [Int32] {
        allPIDs().filter { pid in
            guard pid > 0, let path = SystemProcessInspector.path(of: pid) else { return false }
            return ProcessPaths.resolved(path).hasPrefix(prefix)
        }
    }

    /// Testlerin yarattığı her geçici klasör ve fikstür bu önekle başlar.
    static var ownPathPrefix: String {
        ProcessPaths.resolved(NSTemporaryDirectory()).appending("/gg-helper-test-")
    }

    /// Bu pid'i test mi başlattı? Canlı sürecin ikili yolu testin kendi geçici klasörlerinden birinde olmalı.
    /// Gerçek `openfortivpn`/`pppd` ya da başka bir süreç buradan geçemez.
    static func isOwn(_ pid: Int32) -> Bool {
        guard pid > 1, let path = SystemProcessInspector.path(of: pid) else { return false }
        return ProcessPaths.resolved(path).hasPrefix(ownPathPrefix)
    }

    /// Testlerdeki TEK `kill(` çağrısı. Başka dosyada `kill(`/`killpg(` bulunamaz (kaynak taraması denetler).
    private static func rawKill(_ pid: Int32, _ signal: Int32) -> (result: Int32, error: Int32) {
        let result = kill(pid, signal)
        return (result, errno)
    }

    /// Süreç var mı? Sinyal 0 yalnız varlık yoklar, sürece dokunmaz.
    static func isAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        let (result, error) = rawKill(pid, 0)
        return result == 0 || error == EPERM
    }

    static func isGone(_ pid: Int32) -> Bool { !isAlive(pid) }

    /// Yalnız testin kendi başlattığı sürece sinyal yollar; değilse hiçbir şey yollamaz ve false döner.
    @discardableResult
    static func signal(_ pid: Int32, _ signal: Int32) -> Bool {
        guard signal != 0, isOwn(pid) else { return false }
        return rawKill(pid, signal).result == 0
    }

    /// Testin kendi başlattığı süreci durdurur. `waitUntilExit` eşzamanlı tearDown'da takılabildiği için yoklar.
    static func stop(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        var waited = 0
        while process.isRunning, waited < 300 {
            usleep(10_000)
            waited += 1
        }
        if process.isRunning {
            signal(process.processIdentifier, SIGKILL)
            waited = 0
            while process.isRunning, waited < 300 {
                usleep(10_000)
                waited += 1
            }
        }
    }

    /// `KERN_PROCARGS2`: çalışan sürecin argv ve ortamı (aynı kullanıcının süreçleri).
    static func argumentsAndEnvironment(of pid: Int32) -> (argv: [String], env: [String])? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 8 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        buffer = Array(buffer.prefix(size))
        let argc = Int(buffer.withUnsafeBytes { $0.load(as: Int32.self) })
        var index = 4
        while index < buffer.count, buffer[index] != 0 { index += 1 }  // yürütülebilir yol
        while index < buffer.count, buffer[index] == 0 { index += 1 }
        var strings: [String] = []
        var current: [UInt8] = []
        while index < buffer.count {
            if buffer[index] == 0 {
                strings.append(String(decoding: current, as: UTF8.self))
                current = []
            } else {
                current.append(buffer[index])
            }
            index += 1
        }
        if !current.isEmpty { strings.append(String(decoding: current, as: UTF8.self)) }
        let argv = Array(strings.prefix(argc))
        // Ortam, ilk boş dizeyle biter; sonrasında çekirdeğin "apple" dizeleri gelir.
        let env = strings.dropFirst(argc).prefix { !$0.isEmpty }
        return (argv, Array(env))
    }
}

/// Klasördeki tüm dosyalarda (alt klasörler dahil) bayt dizisi arar; bulunan dosya yollarını döner.
func filesContaining(_ needle: String, under directory: URL) -> [String] {
    let bytes = Data(needle.utf8)
    var found: [String] = []
    let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey], options: [])
    while let url = enumerator?.nextObject() as? URL {
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              let data = try? Data(contentsOf: url) else { continue }
        if data.range(of: bytes) != nil { found.append(url.path) }
    }
    return found
}

// MARK: Fikstürler

/// Test paketi boyunca bir kez derlenen küçük ikililer. Süreç sonunda silinir.
final class Fixtures: NSObject, XCTestObservation, @unchecked Sendable {
    static let shared: Fixtures = {
        let fixtures = Fixtures()
        XCTestObservationCenter.shared.addTestObserver(fixtures)
        return fixtures
    }()

    static let clientIdentifier = "com.example.gateglance-test-client"
    static let appIdentifier = "com.smtbcn.gateglance"

    let directory: URL
    private(set) var fakeVPN: URL!
    private(set) var clientBuild5: URL!
    private(set) var clientImpostor: URL!
    private(set) var clientBuild2: URL!
    private(set) var appBundle: URL!
    private(set) var buildError: String?

    private override init() {
        let base = URL(fileURLWithPath: ProcessPaths.resolved(NSTemporaryDirectory()), isDirectory: true)
        directory = base.appendingPathComponent("gg-helper-test-fixtures-\(UUID().uuidString)", isDirectory: true)
        super.init()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try build()
        } catch {
            buildError = "\(error)"
        }
    }

    func testBundleDidFinish(_ testBundle: Bundle) {
        try? FileManager.default.removeItem(at: directory)
    }

    private var sourceDirectory: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures")
    }

    private func writePlist(identifier: String, build: String, name: String) throws -> URL {
        let url = directory.appendingPathComponent("\(name).plist")
        let plist: [String: Any] = [
            "CFBundleIdentifier": identifier, "CFBundleName": name, "CFBundleVersion": build,
            "CFBundleShortVersionString": "1.0",
        ]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: url)
        return url
    }

    private func run(_ launch: String, _ arguments: [String]) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launch)
        process.arguments = arguments
        let sink = FileHandle(forWritingAtPath: "/dev/null")
        process.standardOutput = sink
        process.standardError = sink
        try process.run()
        return process
    }

    private func build() throws {
        let fake = directory.appendingPathComponent("fake-openfortivpn")
        let clientA = directory.appendingPathComponent("client-build5")
        let clientImpostor = directory.appendingPathComponent("client-impostor")
        let clientLow = directory.appendingPathComponent("client-build2")
        let plist5 = try writePlist(identifier: Self.clientIdentifier, build: "5", name: "client5")
        let plist2 = try writePlist(identifier: Self.clientIdentifier, build: "2", name: "client2")
        let source = sourceDirectory

        func compile(_ input: String, _ output: URL, extra: [String] = []) throws -> Process {
            try run("/usr/bin/xcrun", ["swiftc", "-o", output.path, source.appendingPathComponent(input).path] + extra)
        }
        func plistFlags(_ plist: URL) -> [String] {
            ["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist", "-Xlinker", plist.path]
        }
        let jobs: [(Process, String)] = [
            (try compile("fake-openfortivpn.swift", fake), "fake"),
            (try compile("client.swift", clientA, extra: plistFlags(plist5)), "client5"),
            (try compile("client.swift", clientImpostor, extra: ["-DIMPOSTOR"] + plistFlags(plist5)), "impostor"),
            (try compile("client.swift", clientLow, extra: plistFlags(plist2)), "client2"),
        ]
        for (process, name) in jobs {
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw FixtureError.compile(name) }
        }

        // Ad-hoc imza (kullanıcının Developer ID kimliği hiçbir zaman kullanılmaz).
        for binary in [clientA, clientImpostor, clientLow] {
            let sign = try run("/usr/bin/codesign", ["--force", "--sign", "-", "--identifier", Self.clientIdentifier, binary.path])
            sign.waitUntilExit()
            guard sign.terminationStatus == 0 else { throw FixtureError.sign(binary.lastPathComponent) }
        }

        // Uygulama paketi (gerçek denetçi testi için), ad-hoc imzalı.
        let app = directory.appendingPathComponent("Fixture.app")
        let macOS = app.appendingPathComponent("Contents/MacOS")
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: clientA, to: macOS.appendingPathComponent("client"))
        let bundlePlist: [String: Any] = [
            "CFBundleIdentifier": Self.appIdentifier, "CFBundleExecutable": "client", "CFBundleName": "Fixture",
            "CFBundleVersion": "7", "CFBundlePackageType": "APPL",
        ]
        try PropertyListSerialization.data(fromPropertyList: bundlePlist, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        let signApp = try run("/usr/bin/codesign", ["--force", "--sign", "-", "--identifier", Self.appIdentifier, app.path])
        signApp.waitUntilExit()
        guard signApp.terminationStatus == 0 else { throw FixtureError.sign("Fixture.app") }

        fakeVPN = fake
        clientBuild5 = clientA
        self.clientImpostor = clientImpostor
        clientBuild2 = clientLow
        appBundle = app
    }

    enum FixtureError: Error {
        case compile(String)
        case sign(String)
    }
}

// MARK: Test klasörü

/// Her test için ayrı geçici klasör: destek klasörü (0700) ve sahte openfortivpn kopyası.
final class TestRoot {
    let directory: URL
    let paths: HelperPaths
    private let fixtures: Fixtures

    var binaryDirectory: URL { paths.toolDir }
    var observedURL: URL { paths.toolDir.appendingPathComponent("observed.json") }

    init(file: StaticString = #filePath, line: UInt = #line) throws {
        fixtures = Fixtures.shared
        if let error = fixtures.buildError { throw XCTSkip("Fikstürler derlenemedi: \(error)") }
        let base = URL(fileURLWithPath: ProcessPaths.resolved(NSTemporaryDirectory()), isDirectory: true)
        directory = base.appendingPathComponent("gg-helper-test-\(UUID().uuidString)", isDirectory: true)
        let support = directory.appendingPathComponent("support", isDirectory: true)
        let tools = directory.appendingPathComponent("tools", isDirectory: true)
        paths = HelperPaths(supportDir: support, toolDir: tools)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        try FileManager.default.copyItem(at: fixtures.fakeVPN, to: URL(fileURLWithPath: paths.openfortivpn))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: paths.openfortivpn)
    }

    func setScenario(_ name: String, password: String? = nil, closeDelayMs: Int = 0, dropAfterMs: Int = 200, ignoreTerm: Bool = false) throws {
        var object: [String: Any] = ["scenario": name, "closeDelayMs": closeDelayMs, "dropAfterMs": dropAfterMs, "ignoreTerm": ignoreTerm]
        if let password { object["passwordSHA256"] = Self.sha256(password) }
        let data = try JSONSerialization.data(withJSONObject: object)
        try data.write(to: paths.toolDir.appendingPathComponent("scenario.json"))
    }

    static func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func observed() -> [String: Any]? {
        guard let data = try? Data(contentsOf: observedURL) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// Bu klasördeki canlı süreçler (yol önekiyle).
    func livePIDs() -> [Int32] {
        TestProcesses.pids(withPathPrefix: directory.path)
    }

    /// Kalan süreç varsa öldürür (yalnız bu klasörün altındaki ikililer) ve klasörü siler. Kalanları döner.
    @discardableResult
    func cleanup() -> [Int32] {
        let left = livePIDs()
        for pid in left { TestProcesses.signal(pid, SIGKILL) }
        if !left.isEmpty {
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline, !left.allSatisfy({ TestProcesses.isGone($0) || !livePIDs().contains($0) }) {
                usleep(10_000)
            }
        }
        try? FileManager.default.removeItem(at: directory)
        return left
    }
}

// MARK: Taklitler

final class StubSource: ProfileSource, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [UUID: (VPNProfile, String)] = [:]

    func add(_ profile: VPNProfile, password: String) {
        lock.lock()
        items[profile.id] = (profile, password)
        lock.unlock()
    }

    func loadForConnect(id: UUID) throws -> (VPNProfile, Secret) {
        lock.lock()
        defer { lock.unlock() }
        guard let item = items[id] else { throw VPNServiceError.notFound }
        return (item.0, Secret(item.1))
    }

    func trustedCerts(for id: UUID) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return items[id]?.0.trustedCerts ?? []
    }
}

final class StubScanner: ExternalScanner, @unchecked Sendable {
    private let lock = NSLock()
    private var pids: [Int32] = []
    private var failing = false

    func set(_ values: [Int32]) {
        lock.lock()
        pids = values
        lock.unlock()
    }

    /// Açıkken süreç listesi alınamıyormuş gibi davranır.
    func fail(_ on: Bool = true) {
        lock.lock()
        failing = on
        lock.unlock()
    }

    func externalPIDs() throws -> [Int32] {
        lock.lock()
        defer { lock.unlock() }
        if failing { throw ProcessInspectionError.listUnavailable }
        return pids
    }
}

/// Gerçek denetçi; `unreadable` açıkken her okuma "okunamadı" hatası verir (izin ya da başka hata taklidi).
final class FlakyInspector: ProcessInspector, @unchecked Sendable {
    private let lock = NSLock()
    private var failing: Bool

    init(unreadable: Bool = false) {
        failing = unreadable
    }

    var unreadable: Bool {
        get { lock.lock(); defer { lock.unlock() }; return failing }
        set { lock.lock(); failing = newValue; lock.unlock() }
    }

    func identity(of pid: Int32) throws -> ProcessIdentity? {
        if unreadable { throw ProcessInspectionError.unreadable }
        return try SystemProcessInspector().identity(of: pid)
    }
}

/// Başka bir sürecin kimliğini taklit eder (pid yeniden kullanımı).
struct SkewedInspector: ProcessInspector {
    var offsetSeconds: Int64 = 1000

    func identity(of pid: Int32) throws -> ProcessIdentity? {
        guard var real = try SystemProcessInspector().identity(of: pid) else { return nil }
        real.startSeconds += offsetSeconds
        return real
    }
}

/// Sahte onay kapısı. Her soruyu (form boyu, hak, metin) kaydeder. Onay yalnız `allowed`, 32 baytlık form ve
/// hassas hak birlikteyse verilir. `hold()` ile sonraki sorular `release()` gelene kadar yanıtsız bekler:
/// kullanıcının onay penceresine bakıp henüz karar vermediği an.
final class RecordingGate: AuthorizationGate, @unchecked Sendable {
    struct Question: Equatable {
        let formSize: Int?
        let right: String
        let prompt: String
    }

    private let lock = NSLock()
    private var allowed: Bool
    private var setupMissing = false
    private var held = 0
    private var generation = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var asked: [Question] = []

    init(allowed: Bool = true) {
        self.allowed = allowed
    }

    func set(_ value: Bool) { locked { allowed = value } }

    /// Açıkken hak tanımı eksikmiş gibi davranır: soru sorulmadan (kaydedilmeden) `setupIncomplete` atar.
    func setSetupMissing(_ value: Bool) { locked { setupMissing = value } }

    /// Sonraki `count` soru `release()` çağrılana kadar askıda kalır.
    func hold(_ count: Int = 1) { locked { held += count } }

    /// Bekleyen bütün soruları bırakır (yanıt o anki `allowed` değerine göre verilir). Sonraki sorular beklemez.
    func release() {
        let resumed: [CheckedContinuation<Void, Never>] = locked {
            held = 0
            generation += 1
            defer { waiting.removeAll() }
            return waiting
        }
        for continuation in resumed { continuation.resume() }
    }

    var questions: [Question] { locked { asked } }
    var timesAsked: Int { questions.count }
    /// Şu anda yanıt bekleyen soru sayısı.
    var pending: Int { locked { waiting.count } }

    func verify(_ externalForm: Data?, right: String, prompt: String) async throws -> Bool {
        if locked({ setupMissing }) { throw VPNServiceError.setupIncomplete }
        let holdGeneration: Int? = locked {
            asked.append(Question(formSize: externalForm?.count, right: right, prompt: prompt))
            guard held > 0 else { return nil }
            held -= 1
            return generation
        }
        if let holdGeneration {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                // Karar ile bekleme arasında `release()` geldiyse beklemeden devam eder.
                let releasedMeanwhile: Bool = locked {
                    guard generation == holdGeneration else { return true }
                    waiting.append(continuation)
                    return false
                }
                if releasedMeanwhile { continuation.resume() }
            }
        }
        let allowed = locked { self.allowed }
        return allowed && externalForm?.count == 32 && right == HelperServiceNames.sensitiveRight
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

extension TunnelTimings {
    /// Testler için hızlı değerler.
    static let fast = TunnelTimings(logPoll: .milliseconds(10), monitor: .milliseconds(50), closeGrace: .milliseconds(400), confGrace: .seconds(5))
}

func sampleProfile(id: UUID = UUID(), certs: [String] = [], username: String = "deneme") -> VPNProfile {
    VPNProfile(id: id, name: "Deneme", host: "vpn.example.com", username: username, trustedCerts: certs)
}

// MARK: İmza ölçümü (yalnız testler)

/// Yardımcı bağlantı kabul ederken süreç ölçmez (`ClientPolicyEnforcer`); testler aynı şartın bir ikiliyi ya da çalışan
/// süreci kapsayıp kapsamadığını burada ölçer.
enum TestSigning {
    static func staticCode(_ url: URL) -> SecStaticCode? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess else { return nil }
        return code
    }

    static func cdhash(of url: URL) -> String? { staticCode(url).flatMap { BundleSigning.cdhash(of: $0) } }

    /// İkili (diskte) şartı sağlıyor mu.
    static func binary(_ url: URL, satisfies text: String) -> Bool {
        var requirement: SecRequirement?
        guard let code = staticCode(url), SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    /// Çalışan süreç şartı sağlıyor mu; süreç henüz imza açısından görünmüyorsa nil.
    static func process(_ pid: Int32, satisfies text: String) -> Bool? {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else { return false }
        var guest: SecCode?
        let attributes = [kSecGuestAttributePid: Int(pid)] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &guest) == errSecSuccess, let guest else { return nil }
        return SecCodeCheckValidity(guest, [], requirement) == errSecSuccess
    }

    /// Süreç görünür olana kadar bekler.
    static func eventualProcess(_ pid: Int32, satisfies text: String) async -> Bool? {
        var result: Bool?
        _ = await eventually(timeout: 10) {
            result = process(pid, satisfies: text)
            return result != nil
        }
        return result
    }

    /// Test sürecinin (xctest) kimliği, cdhash'i ve tasarım şartı. Okunamazsa nil.
    static func own() -> (identifier: String, cdhash: String, designated: String)? {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var requirement: SecRequirement?
        var text: CFString?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopyDesignatedRequirement(staticCode, [], &requirement) == errSecSuccess, let requirement,
              SecRequirementCopyString(requirement, [], &text) == errSecSuccess, let text,
              let identifier = BundleSigning.identifier(of: staticCode), let cdhash = BundleSigning.cdhash(of: staticCode)
        else { return nil }
        return (identifier, cdhash, text as String)
    }
}
