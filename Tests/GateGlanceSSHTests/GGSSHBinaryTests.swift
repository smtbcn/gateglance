import Darwin
import Foundation
import XCTest
@testable import GateGlanceCore
@testable import GateGlanceSSH

/// Kilit ardında sayaç (soket işleyicileri ayrı iş parçacıklarında çalışır).
private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    func add(_ value: String) { lock.withLock { values.append(value) } }
    var all: [String] { lock.withLock { values } }
}

/// gg-ssh ikilisi ve soket sunucusu: uygulama yok, donmuş, kötü ad, bozuk istek, sınırlar.
final class GGSSHBinaryTests: XCTestCase {
    private var directory: URL!
    private var socketPath: String { directory.appendingPathComponent("s").path }

    override func setUpWithError() throws {
        directory = try makeShortTempDirectory("ggb")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func environment(_ socketDirectory: String? = nil) -> [String: String] {
        ["PATH": "/usr/bin:/bin", "GG_SSH_DIR": socketDirectory ?? directory.path]
    }

    /// Ad `sunucu1` kayıtlı; `yavas` önce "bekle" yollar; `yavas-hayir` bekledikten sonra reddeder.
    private func startServer(limits: GGSocketServer.Limits = .init(), prepared: Counter, asked: Counter,
                             secret: String? = nil) throws -> GGSocketServer {
        let server = GGSocketServer(path: socketPath, limits: limits, handlers: GGSocketHandlers(
            prepare: { _, alias, wait in
                prepared.add(alias)
                switch alias {
                case "sunucu1": return true
                case "yavas", "yavas-hayir":
                    wait()
                    try? await Task.sleep(for: .milliseconds(300))
                    return alias == "yavas"
                default: return false
                }
            },
            askpass: { peer, nonce, prompt in
                asked.add("\(peer.pid) \(nonce) \(prompt)")
                return secret.map { Secret($0) }
            }
        ))
        try server.start()
        return server
    }

    func testAppMissingDeadOrUnsafeDirectoryFailsFastAndSilently() throws {
        let dead = directory.appendingPathComponent("olu")
        mkdir(dead.path, 0o700)
        UnixSocketTools.deadSocket(at: dead.appendingPathComponent("s").path)
        let empty = directory.appendingPathComponent("bos")
        mkdir(empty.path, 0o700)
        // Geniş izinli klasör: canlı (ama yanıtsız) soket olsa da kullanılmaz; kullanılsaydı 2 sn sürerdi.
        let wide = directory.appendingPathComponent("genis")
        mkdir(wide.path, 0o755)
        chmod(wide.path, 0o755)
        let frozen = UnixSocketTools.listenWithoutAccepting(at: wide.appendingPathComponent("s").path)
        defer { close(frozen) }
        let notDirectory = directory.appendingPathComponent("dosya")
        FileManager.default.createFile(atPath: notDirectory.path, contents: Data())

        for (label, path) in [("klasör yok", directory.appendingPathComponent("yok").path), ("ölü soket", dead.path),
                              ("soket yok", empty.path), ("0755 klasör", wide.path), ("klasör değil", notDirectory.path)] {
            let result = runGGSSH(["hazirla", "sunucu1"], environment: environment(path))
            XCTAssertEqual(result.status, 1, label)
            XCTAssertEqual(result.stdout, "", label)
            XCTAssertEqual(result.stderr, "", "\(label): ssh'ın çıktısına satır eklenmez")
            XCTAssertLessThan(result.seconds, 1, label)
        }
    }

    func testFrozenAppEndsWithinUpperBound() throws {
        let fd = UnixSocketTools.listenWithoutAccepting(at: socketPath)
        defer { close(fd) }
        let result = runGGSSH(["hazirla", "sunucu1"], environment: environment(), timeout: 10)
        XCTAssertEqual(result.status, 1, "yanıt gelmezse eşleşme yok: kullanıcının kendi ayarı geçerli")
        XCTAssertEqual(result.stderr, "")
        XCTAssertGreaterThan(result.seconds, 1.5)
        XCTAssertLessThan(result.seconds, 3.5, "üst sınır ~2 sn")
    }

    func testBadNamesNeverReachTheApp() throws {
        let prepared = Counter()
        let server = try startServer(prepared: prepared, asked: Counter())
        defer { server.stop() }
        let marker = directory.appendingPathComponent("isaret").path
        let bad = ["../x", "*", "$(touch \(marker))", "`touch \(marker)`", "a b", "-oProxyCommand=x", "", "a/b", "%n", "ş",
                   "sunucu1\nhazirla x", "a'b", String(repeating: "a", count: 65), ".gizli"]
        for name in bad {
            let result = runGGSSH(["hazirla", name], environment: environment())
            XCTAssertEqual(result.status, 1, name)
            XCTAssertEqual(result.stderr, "", name)
        }
        XCTAssertEqual(prepared.all, [], "geçersiz ad uygulamaya hiç sorulmaz")
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker))

        XCTAssertEqual(runGGSSH(["hazirla", "sunucu1"], environment: environment()).status, 0)
        XCTAssertEqual(runGGSSH(["hazirla", "baska"], environment: environment()).status, 1, "bilinmeyen ad: hayır")
        let slow = runGGSSH(["hazirla", "yavas"], environment: environment())
        XCTAssertEqual(slow.status, 0)
        XCTAssertGreaterThan(slow.seconds, 0.25, "bekle sonrası son yanıt beklenir")
        XCTAssertEqual(runGGSSH(["hazirla", "yavas-hayir"], environment: environment()).status, 1)
        XCTAssertEqual(prepared.all, ["sunucu1", "baska", "yavas", "yavas-hayir"])
        XCTAssertEqual(runGGSSH(["hazirla"], environment: environment()).status, 2)
        XCTAssertEqual(runGGSSH(["sil", "sunucu1"], environment: environment()).status, 2)
    }

    func testClosedMessagesAreSpecificAndNeverEchoBadNames() {
        let codes = ["erisim", "sifre", "anahtar", "onay", "ulasilamadi", "zaman", "reddedildi", "cakisma", "gecersiz", "sir",
                     "aktarim", "bicim", "baglanti"]
        var messages: Set<String> = []
        for code in codes {
            let result = runGGSSH(["kapali", "sunucu1", code], environment: environment())
            XCTAssertEqual(result.status, 1, code)
            XCTAssertEqual(result.stdout, "", code)
            XCTAssertTrue(result.stderr.hasPrefix("GateGlance: 'sunucu1'"), result.stderr)
            messages.insert(result.stderr)
        }
        XCTAssertEqual(messages.count, codes.count, "her neden ayrı ileti")
        for reason in SSHClosedReason.allCases { XCTAssertTrue(codes.contains(reason.rawValue), reason.rawValue) }
        let unknown = runGGSSH(["kapali", "sunucu1", "bilinmeyen"], environment: environment())
        let fallback = runGGSSH(["kapali", "sunucu1", "baglanti"], environment: environment())
        XCTAssertEqual(unknown.stderr, fallback.stderr)
        XCTAssertTrue(fallback.stderr.contains("ControlPath") && fallback.stderr.contains("Ansible"),
                      "kendi ControlPath'ini veren araç için ipucu: \(fallback.stderr)")
        let unusable = runGGSSH(["kapali", "sunucu1", "bicim"], environment: environment())
        XCTAssertTrue(unusable.stderr.contains("anahtarı yeniden seçin"), unusable.stderr)
        let hostile = runGGSSH(["kapali", "$(id)\u{1b}[2J", "erisim"], environment: environment())
        XCTAssertEqual(hostile.status, 1)
        XCTAssertTrue(hostile.stderr.contains("bu sunucu"))
        XCTAssertFalse(hostile.stderr.contains("$(id)") || hostile.stderr.contains("\u{1b}"))
    }

    func testAskpassAnswersOnlyThroughPipeWithValidNonce() throws {
        let asked = Counter()
        let server = try startServer(prepared: Counter(), asked: asked, secret: "test-sir-1")
        defer { server.stop() }
        let nonce = String(repeating: "ab", count: 16)
        var env = environment()
        env["GG_ASKPASS_NONCE"] = nonce

        // Onay istemi (SSH_ASKPASS_PROMPT=confirm/none) hiç yanıtlanmaz.
        var confirm = env
        confirm["SSH_ASKPASS_PROMPT"] = "confirm"
        XCTAssertEqual(runGGSSH(["Are you sure (yes/no)? "], environment: confirm).stdout, "")
        // stdout boru değil (dosya): sır yazılmaz, uygulamaya sorulmaz bile.
        let toFile = Shell.run(TestBinaries.ggSSH, ["Password: "], environment: env)
        XCTAssertEqual(toFile.status, 1)
        XCTAssertEqual(toFile.output, "")
        // Bozuk numara.
        var shortNonce = env
        shortNonce["GG_ASKPASS_NONCE"] = "1234"
        XCTAssertEqual(runGGSSH(["Password: "], environment: shortNonce).status, 1)
        XCTAssertEqual(asked.all, [])

        let answered = runGGSSH(["Password: "], environment: env)
        XCTAssertEqual(answered.status, 0)
        XCTAssertEqual(answered.stdout, "test-sir-1\n")
        XCTAssertEqual(asked.all.count, 1)
        let parts = asked.all[0].split(separator: " ", maxSplits: 2)
        XCTAssertEqual(String(parts[1]), nonce)
        XCTAssertEqual(String(parts[2]), "Password: ")
        XCTAssertGreaterThan(Int32(parts[0]) ?? 0, 1, "karşı ucun pid'i denetim belirtecinden okunur")
    }

    func testSocketServerLimitsAndPermissions() throws {
        let prepared = Counter()
        let limits = GGSocketServer.Limits(maxConnections: 1, maxRequestBytes: 64, requestTimeout: 0.3)
        let server = try startServer(limits: limits, prepared: prepared, asked: Counter())
        defer { server.stop() }
        let info = try XCTUnwrap(PrivateFiles.lstatInfo(socketPath))
        XCTAssertEqual(info.st_mode & 0o777, 0o600)
        XCTAssertThrowsError(try GGSocketServer(path: socketPath, handlers: GGSocketHandlers(
            prepare: { _, _, _ in true }, askpass: { _, _, _ in nil })).start()) { error in
            XCTAssertEqual(error as? GGSocketServer.StartError, .alreadyRunning, "ikinci uygulama örneği soketi devralamaz")
        }

        let garbage = UnixSocketTools.exchange(socketPath, send: Array("sil her şeyi\n".utf8), timeout: 2)
        XCTAssertEqual(garbage.reply, "")
        XCTAssertTrue(garbage.closedByPeer)
        let oversize = UnixSocketTools.exchange(socketPath, send: Array(repeating: UInt8(ascii: "a"), count: 200), timeout: 2)
        XCTAssertEqual(oversize.reply, "")
        XCTAssertTrue(oversize.closedByPeer)
        let idle = UnixSocketTools.exchange(socketPath, send: [], timeout: 3)
        XCTAssertTrue(idle.closedByPeer, "boş bekleyen bağlantı süre sınırıyla kapanır")
        XCTAssertLessThan(idle.seconds, 1.5)

        // Tek bağlantı hakkı: biri boşta beklerken ikincisi hemen kapatılır.
        let holder = Thread { _ = UnixSocketTools.exchange(self.socketPath, send: [], timeout: 1) }
        holder.start()
        usleep(100_000)
        let refused = UnixSocketTools.exchange(socketPath, send: Array("hazirla sunucu1\n".utf8), timeout: 2)
        XCTAssertEqual(refused.reply, "")
        XCTAssertLessThan(refused.seconds, 0.25)
        usleep(500_000)
        let accepted = UnixSocketTools.exchange(socketPath, send: Array("hazirla sunucu1\n".utf8), timeout: 2)
        XCTAssertEqual(accepted.reply, "evet\n")
        XCTAssertGreaterThanOrEqual(server.rejectedCount, 4)
        XCTAssertEqual(prepared.all, ["sunucu1"])

        server.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: socketPath))
        // Yolda soket olmayan dosya varsa başlamaz.
        FileManager.default.createFile(atPath: socketPath, contents: Data())
        XCTAssertThrowsError(try GGSocketServer(path: socketPath, handlers: GGSocketHandlers(
            prepare: { _, _, _ in true }, askpass: { _, _, _ in nil })).start())
    }

    /// Aynı anda başlayan araçlar (ör. 40 paralel git/rsync) ana bağlantı açılırken hep birlikte bekler: okuma yuvası
    /// istek ayrıştırılınca bırakılır, hiçbiri reddedilip yedek girişe düşmez.
    func testFortyConcurrentSlowPreparesAllGetYes() throws {
        let prepared = Counter()
        let server = try startServer(prepared: prepared, asked: Counter())
        defer { server.stop() }
        let results = LockedBox<[GGSSHRun]>([])
        let group = DispatchGroup()
        let start = Date()
        for _ in 0..<40 {
            group.enter()
            Thread.detachNewThread { [environment = environment()] in
                let run = runGGSSH(["hazirla", "yavas"], environment: environment, timeout: 15)
                results.update { $0.append(run) }
                group.leave()
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 20), .success)
        let all = results.value
        XCTAssertEqual(all.count, 40)
        XCTAssertEqual(all.filter { $0.status == 0 }.count, 40, all.map { "\($0.status) \($0.stderr)" }.joined(separator: "\n"))
        XCTAssertEqual(prepared.all.count, 40)
        XCTAssertEqual(server.rejectedCount, 0)
        XCTAssertLessThan(Date().timeIntervalSince(start), 10, "bekleyenler sırayla değil birlikte biter")
    }

    /// Bekleyen istek sayısı ayrı ve sınırlı: sınırın üstündekiler hemen kapatılır, bekleyenler bitince yer açılır.
    func testPendingRequestsAreBoundedSeparately() throws {
        let prepared = Counter()
        let server = try startServer(limits: GGSocketServer.Limits(maxConnections: 32, maxPending: 2), prepared: prepared, asked: Counter())
        defer { server.stop() }
        let replies = LockedBox<[String]>([])
        let group = DispatchGroup()
        for _ in 0..<6 {
            group.enter()
            Thread.detachNewThread { [socketPath] in
                let result = UnixSocketTools.exchange(socketPath, send: Array("hazirla yavas\n".utf8), timeout: 3)
                replies.update { $0.append(result.reply) }
                group.leave()
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 5), .success)
        let all = replies.value.sorted()
        XCTAssertEqual(all.filter { $0 == "bekle\nevet\n" }.count, 2, "\(all)")
        XCTAssertEqual(all.filter(\.isEmpty).count, 4, "\(all)")
        XCTAssertEqual(server.rejectedCount, 4)
        let after = UnixSocketTools.exchange(socketPath, send: Array("hazirla sunucu1\n".utf8), timeout: 2)
        XCTAssertEqual(after.reply, "evet\n", "bekleyenler bitince yer açılır")
    }
}
