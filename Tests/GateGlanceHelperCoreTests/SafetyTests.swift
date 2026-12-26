import Darwin
import XCTest
@testable import GateGlanceCore
@testable import GateGlanceHelperCore

/// Kaynak taraması yardımcıları: depo kökü, Swift dosyaları ve yorumları atılmış satırlar.
private enum SourceScan {
    static var repoRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    static func swiftFiles(under folder: String) -> [URL] {
        let enumerator = FileManager.default.enumerator(at: repoRoot.appendingPathComponent(folder), includingPropertiesForKeys: nil)
        var files: [URL] = []
        while let url = enumerator?.nextObject() as? URL { if url.pathExtension == "swift" { files.append(url) } }
        return files
    }

    static func code(of url: URL) -> [String] {
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        return text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            if let range = line.range(of: "//") { return String(line[..<range.lowerBound]) }
            return String(line)
        }
    }
}

/// Kaynak taraması + sinyal yardımcısı: testler yalnız kendi başlattıkları süreçlere sinyal yollar.
final class SignalSafetyTests: XCTestCase {
    private var repoRoot: URL { SourceScan.repoRoot }
    private func swiftFiles(under folder: String) -> [URL] { SourceScan.swiftFiles(under: folder) }
    private func code(of url: URL) -> [String] { SourceScan.code(of: url) }

    /// `kill(`/`killpg(` yalnız üç yerde olabilir: kimlik denetimli `TunnelController.signalTracked`, yine kimlik denetimli
    /// `ProcessControl.signal` (SSH çocukları) ve testlerin tek yardımcısı.
    func testKillCallsExistOnlyInTheGuardedPlaces() throws {
        let allowed: [String: Int] = [
            "Sources/GateGlanceHelperCore/TunnelController.swift": 1,
            "Sources/GateGlanceSSH/ChildProcess.swift": 1,
            "Tests/GateGlanceHelperCoreTests/TestSupport.swift": 1,
        ]
        let pattern = try NSRegularExpression(pattern: #"(?<![A-Za-z0-9_.])(kill|killpg)\s*\("#)
        var counts: [String: Int] = [:]
        let files = swiftFiles(under: "Sources") + swiftFiles(under: "Tests")
        XCTAssertGreaterThan(files.count, 20, "tarama dosyaları bulamadı")
        for url in files {
            let relative = String(url.path.dropFirst(repoRoot.path.count + 1))
            for line in code(of: url) {
                let matches = pattern.numberOfMatches(in: line, range: NSRange(line.startIndex..., in: line))
                if matches > 0 { counts[relative, default: 0] += matches }
            }
        }
        XCTAssertEqual(counts, allowed, "kill çağrısı beklenmeyen yerde: \(counts)")
    }

    /// Ad ile öldürme (`pkill`, `killall`, `/bin/kill`) hiçbir dosyada olmamalı (bu tarama dosyası hariç).
    func testNoKillByNameAnywhere() {
        let me = URL(fileURLWithPath: #filePath).standardizedFileURL
        let forbidden = ["pkill", "killall", "/bin/kill", "/usr/bin/kill"]
        for url in swiftFiles(under: "Sources") + swiftFiles(under: "Tests") where url.standardizedFileURL != me {
            for line in code(of: url) {
                for word in forbidden { XCTAssertFalse(line.contains(word), "\(url.lastPathComponent): \(word)") }
            }
        }
    }

    func testSignalHelperRefusesProcessesTheTestDidNotStart() throws {
        // Testin kendisi, init ve test dışından başlatılmış bir süreç: hiçbirine sinyal gitmez.
        XCTAssertFalse(TestProcesses.signal(getpid(), SIGCONT))
        XCTAssertFalse(TestProcesses.signal(1, SIGCONT))
        XCTAssertFalse(TestProcesses.signal(0, SIGCONT))
        XCTAssertFalse(TestProcesses.signal(-1, SIGCONT))

        let outsider = Process()
        outsider.executableURL = URL(fileURLWithPath: "/bin/sleep")
        outsider.arguments = ["30"]
        try outsider.run()
        defer { outsider.terminate() }
        let pid = outsider.processIdentifier
        XCTAssertFalse(TestProcesses.isOwn(pid))
        XCTAssertFalse(TestProcesses.signal(pid, SIGKILL), "test dışı klasördeki süreç öldürülmemeli")
        XCTAssertTrue(outsider.isRunning)
    }

    func testSignalHelperAcceptsOwnFixtureProcess() throws {
        let root = try TestRoot()
        defer { root.cleanup() }
        let process = Process()
        process.executableURL = Fixtures.shared.clientBuild5
        process.standardOutput = FileHandle(forWritingAtPath: "/dev/null")
        try process.run()
        defer { TestProcesses.stop(process) }
        let pid = process.processIdentifier
        let own = TestProcesses.isOwn(pid)
        XCTAssertTrue(own)
        XCTAssertTrue(TestProcesses.signal(pid, SIGKILL))
        let gone = !process.isRunning || waitUntilStopped(process)
        XCTAssertTrue(gone)
    }

    private func waitUntilStopped(_ process: Process) -> Bool {
        for _ in 0..<300 {
            if !process.isRunning { return true }
            usleep(10_000)
        }
        return false
    }
}

/// Testler koşarken kullanıcının ekranında şifre penceresi açılmamalı: testlerde gerçek onay kapısı yalnız
/// `interactive: false` ile kurulur ve hiçbir test etkileşime izin veren yetki bayrağı kullanmaz.
final class AuthorizationPromptSafetyTests: XCTestCase {
    func testSystemGateIsBuiltOnlyNonInteractiveInTests() {
        // Adlar parçalanarak yazılır; bu dosya kendi taramasına takılmaz ve hariç tutulmaz.
        let gateName = "SystemAuthorization" + "Gate"
        let safeForm = gateName + "(interactive: false)"
        let interactionFlag = "interaction" + "allowed"
        let files = SourceScan.swiftFiles(under: "Tests")
        XCTAssertGreaterThan(files.count, 5, "tarama dosyaları bulamadı")

        var unsafe: [String] = []
        var safeUses = 0
        for url in files {
            for (index, line) in SourceScan.code(of: url).enumerated() {
                let uses = line.components(separatedBy: gateName).count - 1
                let safe = line.components(separatedBy: safeForm).count - 1
                safeUses += safe
                if uses > safe || line.lowercased().contains(interactionFlag) {
                    unsafe.append("\(url.lastPathComponent):\(index + 1)")
                }
            }
        }
        XCTAssertEqual(unsafe, [], "testte etkileşimli onay kapısı ya da etkileşim bayrağı: \(unsafe)")
        XCTAssertGreaterThan(safeUses, 0, "tarama gerçek kapının hiçbir kullanımını bulamadı")
    }
}

/// `proc_listallpids` sarmalayıcısı: süreç SAYISI döner, bayt değil.
final class PIDListTests: XCTestCase {
    func testRealListContainsOwnAndLaunchdPIDs() throws {
        let pids = try SystemExternalScanner.allPIDs()
        XCTAssertTrue(pids.contains(getpid()), "testin kendi pid'i listede olmalı")
        XCTAssertTrue(pids.contains(1), "pid 1 listede olmalı")
        XCTAssertGreaterThan(pids.count, 20)
        XCTAssertEqual(Set(pids).count, pids.count, "yinelenen pid olmamalı")
    }

    private func fakeList(_ all: [Int32]) -> (UnsafeMutablePointer<Int32>?, Int32) -> Int32 {
        { buffer, bytes in
            let capacity = Int(bytes) / MemoryLayout<Int32>.size
            let filled = min(all.count, capacity)
            for index in 0..<filled { buffer?[index] = all[index] }
            return Int32(filled)
        }
    }

    func testCountIsNotDividedByFour() throws {
        let all = (1...500).map { Int32($0) }
        XCTAssertEqual(try SystemExternalScanner.collectPIDs(initialCapacity: 1000, call: fakeList(all)), all)
    }

    func testBufferGrowsWhenListGrows() throws {
        let all = (1...5000).map { Int32($0) }
        XCTAssertEqual(try SystemExternalScanner.collectPIDs(initialCapacity: 64, call: fakeList(all)), all)
    }

    /// Hep kapasiteden büyük sayı döndüren bozuk çağrı: taşma yok; liste eksik olabileceği için hata, boş liste değil.
    func testResultIsBoundedByCapacityEvenIfCallLies() {
        var calls = 0
        XCTAssertThrowsError(try SystemExternalScanner.collectPIDs(initialCapacity: 64) { _, _ in calls += 1; return 10_000_000 }) {
            XCTAssertEqual($0 as? ProcessInspectionError, .listUnavailable)
        }
        XCTAssertEqual(calls, 10, "deneme sayısı sınırlı")
    }

    /// Liste alınamadı (-1) ya da hiç süreç yok (0; en az launchd ve bu süreç vardır): "dışarıda VPN yok" sayılmaz.
    func testFailedListIsNotAnEmptyList() {
        for result: Int32 in [-1, 0] {
            XCTAssertThrowsError(try SystemExternalScanner.collectPIDs(initialCapacity: 64) { _, _ in result }, "dönüş \(result)") {
                XCTAssertEqual($0 as? ProcessInspectionError, .listUnavailable)
            }
        }
    }
}

/// Gerçek tarayıcı (salt okunur) + denetleyici: test kendi `openfortivpn` adlı sahte sürecini başlatır.
/// Bu Mac'te gerçek bir VPN açık olabilir; testler yalnız kendi pid'ini sınar ve hiçbir yabancı sürece sinyal yollamaz.
final class RealScannerTests: XCTestCase {
    var root: TestRoot!
    var foreign: Process?
    var controller: TunnelController!

    override func setUpWithError() throws { root = try TestRoot() }

    override func tearDown() async throws {
        await controller?.shutdown()
        if let foreign { TestProcesses.stop(foreign) }
        XCTAssertEqual(root?.cleanup() ?? [], [])
    }

    func testRealScannerFindsForeignProcessAndControllerRefusesToSpawn() async throws {
        let directory = root.directory.appendingPathComponent("foreign", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let copy = directory.appendingPathComponent("openfortivpn")
        try FileManager.default.copyItem(at: Fixtures.shared.clientBuild5, to: copy)
        let process = Process()
        process.executableURL = copy
        process.standardOutput = FileHandle(forWritingAtPath: "/dev/null")
        try process.run()
        foreign = process
        let foreignPID = process.processIdentifier

        let scanner = SystemExternalScanner()
        let found = await eventually { (try? scanner.externalPIDs())?.contains(foreignPID) ?? false }
        XCTAssertTrue(found, "gerçek tarayıcı adı openfortivpn olan süreci bulmalı")

        let id = UUID()
        let source = StubSource()
        source.add(sampleProfile(id: id), password: "tarayici-gizli-1")
        try root.setScenario("success", password: "tarayici-gizli-1")
        controller = TunnelController(paths: root.paths, source: source, scanner: scanner, timings: .fast)

        await controller.refresh()
        let status = await controller.status()
        XCTAssertEqual(status.state, .external)
        do {
            try await controller.connect(id: id)
            XCTFail("dışarıdan açık VPN varken başlatılmamalı")
        } catch { XCTAssertEqual(error as? VPNServiceError, .externalActive) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.observedURL.path), "hiçbir süreç başlatılmamalı")
        XCTAssertEqual(root.livePIDs(), [foreignPID], "yalnız testin kendi yabancı süreci canlı olmalı")
        XCTAssertTrue(TestProcesses.isAlive(foreignPID))

        // Denetleyici yabancı sürece dokunmaz.
        await controller.disconnect()
        XCTAssertTrue(TestProcesses.isAlive(foreignPID))

        TestProcesses.stop(process)
        let gone = await eventually { (try? scanner.externalPIDs()).map { !$0.contains(foreignPID) } ?? false }
        XCTAssertTrue(gone)
    }
}

/// Yardımcı bağlanan süreci pid ile ölçmez: ikilisinin yerine FIFO konan süreç `SecCodeCopyGuestWithAttributes`'ı
/// sonsuza dek bekletip kabul yolunu kilitliyordu. Kod denetimi yalnız `setCodeSigningRequirement` ile yapılır.
final class ClientPolicySourceTests: XCTestCase {
    func testHelperNeverMeasuresClientsByPID() {
        let files = SourceScan.swiftFiles(under: "Sources/GateGlanceHelperCore") + SourceScan.swiftFiles(under: "Sources/gateglance-helper")
        XCTAssertFalse(files.isEmpty)
        for url in files {
            for (number, line) in SourceScan.code(of: url).enumerated() {
                for forbidden in ["SecCodeCopyGuestWithAttributes", "kSecGuestAttributePid", "processIdentifier"] {
                    XCTAssertFalse(line.contains(forbidden), "\(url.lastPathComponent):\(number + 1): \(forbidden)")
                }
            }
        }
    }
}
