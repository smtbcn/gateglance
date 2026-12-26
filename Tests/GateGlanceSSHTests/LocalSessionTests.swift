import Darwin
import XCTest
@testable import GateGlanceCore
@testable import GateGlanceSSH

/// Yerel oturum ölçümünün saf kuralları, gerçek unix soketiyle `proc_pidfdinfo` okuması, `engellendi` isteği ve kayıt dosyası.
final class LocalSessionTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = try makeShortTempDirectory("ggl")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: İstek

    func testBlockedRequestParsing() {
        XCTAssertEqual(GGRequest.parse(Array("engellendi sunucu1".utf8)), .blocked(alias: "sunucu1"))
        XCTAssertNil(GGRequest.parse(Array("engellendi ../x".utf8)), "geçersiz ad reddedilir")
        XCTAssertNil(GGRequest.parse(Array("engellendi a b".utf8)))
        XCTAssertNil(GGRequest.parse(Array("engellendi".utf8)))
        XCTAssertNil(GGRequest.parse(Array("engellendi *".utf8)))
        XCTAssertNil(GGRequest.parse(Array("engellendi \(String(repeating: "a", count: 200))".utf8)))
    }

    // MARK: Saf kurallar

    func testControlPathMatching() {
        let control = "/tmp/m/abc123"
        XCTAssertTrue(LocalSessionProbe.matches(control, controlPath: control))
        XCTAssertTrue(LocalSessionProbe.matches(control + ".AbCdEf0123456789", controlPath: control))
        XCTAssertFalse(LocalSessionProbe.matches(control + "x", controlPath: control), "başka bir yolun öneki sayılmaz")
        XCTAssertFalse(LocalSessionProbe.matches("/tmp/m/abc12", controlPath: control))
        XCTAssertFalse(LocalSessionProbe.matches("", controlPath: control))
        XCTAssertFalse(LocalSessionProbe.matches("", controlPath: ""))
    }

    func testSessionCountOnlyCountsConnectedSocketsOfThisControlPath() {
        let control = "/tmp/m/abc123"
        let sockets = [
            UnixSocketInfo(local: control + ".0123456789abcdef", peer: "", connected: false),  // dinleyen
            UnixSocketInfo(local: control + ".0123456789abcdef", peer: "", connected: true),
            UnixSocketInfo(local: control + ".0123456789abcdef", peer: "", connected: true),
            UnixSocketInfo(local: "/tmp/m/baska.0123456789abcdef", peer: "", connected: true),
            UnixSocketInfo(local: "", peer: "/tmp/agent", connected: true),
        ]
        XCTAssertEqual(LocalSessionProbe.sessionCount(in: sockets, controlPath: control), 2)
        XCTAssertEqual(LocalSessionProbe.sessionCount(in: [], controlPath: control), 0)
        XCTAssertTrue(LocalSessionProbe.isConnected([UnixSocketInfo(local: "", peer: control + ".0123456789abcdef", connected: true)], controlPath: control))
        XCTAssertFalse(LocalSessionProbe.isConnected([UnixSocketInfo(local: "", peer: control, connected: false)], controlPath: control))
        XCTAssertFalse(LocalSessionProbe.isConnected(sockets, controlPath: control), "ana sürecin kendi soketleri istemci sayılmaz")
    }

    // MARK: Gerçek soket

    /// Bu sürecin içinde: önce geçici adla bağlanan, sonra asıl ada taşınan bir sunucu soketi (ssh ana bağlantısı gibi) ve iki istemci.
    func testReadsRealUnixSocketsOfOwnProcess() throws {
        let control = directory.appendingPathComponent("c").path
        let temporary = control + ".0123456789abcdef"
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(listener) }
        var address = UnixSocketTools.address(temporary)
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        XCTAssertEqual(bound, 0)
        XCTAssertEqual(listen(listener, 4), 0)
        XCTAssertEqual(rename(temporary, control), 0)

        let own = try XCTUnwrap(ProcessInfoReader.identity(of: getpid()))
        let idle = try XCTUnwrap(LocalSessionProbe.sockets(of: own))
        XCTAssertEqual(LocalSessionProbe.sessionCount(in: idle, controlPath: control), 0, "yalnız dinleyen soket var")

        var clients: [Int32] = []
        var accepted: [Int32] = []
        defer { (clients + accepted).forEach { close($0) } }
        for _ in 0..<2 {
            let client = socket(AF_UNIX, SOCK_STREAM, 0)
            var target = UnixSocketTools.address(control)
            let connected = withUnsafePointer(to: &target) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(client, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
            XCTAssertEqual(connected, 0)
            clients.append(client)
            accepted.append(accept(listener, nil, nil))
        }
        let busy = try XCTUnwrap(LocalSessionProbe.sockets(of: own))
        XCTAssertEqual(LocalSessionProbe.sessionCount(in: busy, controlPath: control), 2)
        XCTAssertTrue(LocalSessionProbe.isConnected(busy, controlPath: control))

        close(accepted.removeLast())
        close(clients.removeLast())
        let one = try XCTUnwrap(LocalSessionProbe.sockets(of: own))
        XCTAssertEqual(LocalSessionProbe.sessionCount(in: one, controlPath: control), 1)
    }

    func testWrongStartTimeOrDeadProcessIsUnreadable() throws {
        var own = try XCTUnwrap(ProcessInfoReader.identity(of: getpid()))
        XCTAssertNotNil(LocalSessionProbe.sockets(of: own))
        own.startSeconds += 1
        XCTAssertNil(LocalSessionProbe.sockets(of: own), "başlangıç zamanı uymuyorsa okunmaz")
        let dead = SSHProcessIdentity(pid: 999_999, startSeconds: 1, startMicroseconds: 1, path: "/x")
        XCTAssertNil(LocalSessionProbe.sockets(of: dead))
    }

    func testFindSSHWalksParentChainOfOwnProcessOnlyWhenNamedSSH() {
        // Test sürecinin atalarında "ssh" adlı süreç yoktur (xctest, swift-test, kabuk...).
        XCTAssertNil(ProgramProbe.findSSH(startingAt: getpid()))
        XCTAssertNil(ProgramProbe.findSSH(startingAt: 999_999))
        XCTAssertNil(ProgramProbe.findSSH(startingAt: 0))
        let paths = ProgramProbe.chainPaths(from: ProcessInfoReader.identity(of: getpid())!)
        XCTAssertFalse(paths.isEmpty)
        XCTAssertLessThanOrEqual(paths.count, ProgramProbe.nameSearchSteps + 1)
    }

    // MARK: Kayıt dosyası

    private func event(_ kind: ActivityEvent.Kind, _ seconds: Double, program: String? = nil) -> ActivityEvent {
        ActivityEvent(subject: UUID(), kind: kind, program: program, date: Date(timeIntervalSince1970: 1_800_000_000 + seconds))
    }

    private var storePath: String { directory.appendingPathComponent("hareketler.json").path }

    func testStoreWritesPrivateFileWithOnlyAllowedFields() async throws {
        let store = ActivityStore(path: storePath)
        let events = [event(.serverEntered, 2, program: "Claude"), event(.vpnConnected, 1)]
        await store.save(events, sequence: 1)
        let info = try XCTUnwrap(PrivateFiles.lstatInfo(storePath))
        XCTAssertEqual(info.st_mode & 0o777, 0o600)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: storePath))) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["version", "events"])
        XCTAssertEqual(json["version"] as? Int, 1)
        let stored = try XCTUnwrap(json["events"] as? [[String: Any]])
        XCTAssertEqual(stored.count, 2)
        for item in stored { XCTAssertTrue(Set(item.keys).isSubset(of: ["subject", "kind", "program", "date"]), "\(item.keys)") }
        let loaded = await ActivityStore(path: storePath).load()
        XCTAssertEqual(loaded, events)
    }

    func testStoreKeepsFiftyAndSanitizesProgramNames() async throws {
        let store = ActivityStore(path: storePath)
        var many = (0..<70).map { event(.serverEntered, Double($0), program: "p\($0)") }
        many[69].program = "Kötü\u{07}Ad" + String(repeating: "x", count: 100)
        await store.save(many, sequence: 1)
        let loaded = await ActivityStore(path: storePath).load()
        XCTAssertEqual(loaded.count, 50)
        let first = try XCTUnwrap(loaded.first?.program)
        XCTAssertTrue(first.hasPrefix("KötüAdx"))
        XCTAssertEqual(first.count, ProgramNamer.maxNameLength)
        // Dosyaya elle şişirilmiş kayıt konsa da okuma 50'de keser.
        let big = (0..<80).map { event(.vpnConnected, Double($0)) }
        let envelope = ActivityStore.Envelope(version: 1, events: big)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        try PrivateFiles.writeAtomically(try encoder.encode(envelope), to: storePath)
        let capped = await ActivityStore(path: storePath).load()
        XCTAssertEqual(capped.count, 50)
    }

    func testStoreIgnoresCorruptWideUnknownVersionOversizedAndSymlinkFiles() async throws {
        let store = ActivityStore(path: storePath)
        let good = [event(.vpnConnected, 1)]
        await store.save(good, sequence: 1)
        let valid = try Data(contentsOf: URL(fileURLWithPath: storePath))

        // Bozuk
        try PrivateFiles.writeAtomically(Data("{bozuk".utf8), to: storePath)
        var loaded = await ActivityStore(path: storePath).load()
        XCTAssertEqual(loaded, [])
        // Bilinmeyen sürüm
        var text = String(decoding: valid, as: UTF8.self)
        text = text.replacingOccurrences(of: "\"version\":1", with: "\"version\":99")
        try PrivateFiles.writeAtomically(Data(text.utf8), to: storePath)
        loaded = await ActivityStore(path: storePath).load()
        XCTAssertEqual(loaded, [])
        // Geniş izin
        try PrivateFiles.writeAtomically(valid, to: storePath, mode: 0o644)
        loaded = await ActivityStore(path: storePath).load()
        XCTAssertEqual(loaded, [], "grup ve herkese açık izinli dosya okunmaz")
        // Çok büyük
        try PrivateFiles.writeAtomically(Data(repeating: 0x20, count: ActivityStore.maxBytes + 1) + valid, to: storePath)
        loaded = await ActivityStore(path: storePath).load()
        XCTAssertEqual(loaded, [])
        // Simge bağı
        let target = directory.appendingPathComponent("hedef.json").path
        try PrivateFiles.writeAtomically(valid, to: target)
        unlink(storePath)
        XCTAssertEqual(symlink(target, storePath), 0)
        loaded = await ActivityStore(path: storePath).load()
        XCTAssertEqual(loaded, [], "simge bağı izlenmez")
        // Dosya yok
        unlink(storePath)
        loaded = await ActivityStore(path: storePath).load()
        XCTAssertEqual(loaded, [])
    }

    func testStoreSaveReplacesSymlinkWithoutWritingThroughIt() async throws {
        let target = directory.appendingPathComponent("hedef.json").path
        try Data("dokunulmamali".utf8).write(to: URL(fileURLWithPath: target))
        XCTAssertEqual(symlink(target, storePath), 0)
        await ActivityStore(path: storePath).save([event(.vpnConnected, 1)], sequence: 1)
        XCTAssertEqual(try String(contentsOfFile: target, encoding: .utf8), "dokunulmamali")
        let info = try XCTUnwrap(PrivateFiles.lstatInfo(storePath))
        XCTAssertEqual(info.st_mode & S_IFMT, S_IFREG)
    }

    func testClearDeletesFileAndLateWriteCannotBringItBack() async throws {
        let store = ActivityStore(path: storePath)
        await store.save([event(.vpnConnected, 1)], sequence: 1)
        XCTAssertTrue(PrivateFiles.exists(storePath))
        // "Temizle" (3) önce ulaştı, eski yazma (2) sonradan geldi.
        await store.clear(sequence: 3)
        XCTAssertFalse(PrivateFiles.exists(storePath))
        await store.save([event(.vpnConnected, 1)], sequence: 2)
        XCTAssertFalse(PrivateFiles.exists(storePath), "eski numaralı yazma silinen kaydı geri getirmez")
        // Temizledikten sonraki yeni kayıt yazılır.
        await store.save([event(.vpnDropped, 5)], sequence: 4)
        XCTAssertTrue(PrivateFiles.exists(storePath))
    }

    func testStoreWriteFailureIsSilent() async {
        let store = ActivityStore(path: directory.appendingPathComponent("yok/alt/hareketler.json").path)
        await store.save([event(.vpnConnected, 1)], sequence: 1)
        let loaded = await store.load()
        XCTAssertEqual(loaded, [])
    }
}
