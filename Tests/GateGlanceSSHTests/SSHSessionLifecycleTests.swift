import Darwin
import Foundation
import XCTest
@testable import GateGlanceCore
@testable import GateGlanceSSH

/// Yaşam döngüsü kenarları: açılış sürerken kapatma, durdurmanın engelleri silmesi, soketi tutmayan ikinci kopyanın
/// dosyalara dokunmaması.
final class SSHSessionLifecycleTests: XCTestCase {
    private var context: SSHTestContext!
    private var fakeDirectory: URL!
    private let password = "gg-test-sifre-" + UUID().uuidString.prefix(8)

    override func setUpWithError() throws {
        try TestSSHD.shared.require()
    }

    override func tearDown() async throws {
        await context?.cleanup()
        if let fakeDirectory { try? FileManager.default.removeItem(at: fakeDirectory) }
    }

    private var ggEnvironment: [String: String] {
        ["PATH": "/usr/bin:/bin", "GG_SSH_DIR": context.base.path]
    }

    private func startFake(storedPassword: String) async throws -> SSHServer {
        fakeDirectory = try makeShortTempDirectory("ggfake")
        let fake = try FakeSSH.install(in: fakeDirectory, expectedPassword: password)
        context = try SSHTestContext(sshPath: fake, openTimeout: 8)
        let server = context.service.add(context.passwordlessServer(), password: storedPassword)
        try await context.manager.start()
        return server
    }

    // MARK: Açılış sürerken kapatma

    func testCloseDuringOpeningCancelsTheSpawnedSSHAndStaysClosed() async throws {
        let server = try await startFake(storedPassword: password)
        try Data().write(to: fakeDirectory.appendingPathComponent("bekle"))
        let prepare = Task.detached { [env = ggEnvironment] in runGGSSH(["hazirla", "sunucu1"], environment: env, timeout: 15) }
        var spawnedIdentity: SSHProcessIdentity?
        let spawned = await eventually {
            spawnedIdentity = await self.context.manager.liveChildIdentities().first { $0.path == "/bin/zsh" }
            return spawnedIdentity != nil
        }
        XCTAssertTrue(spawned)
        let fake = try XCTUnwrap(spawnedIdentity)
        let opening = await context.manager.currentState(for: server.id)
        XCTAssertEqual(opening, .opening)

        let start = Date()
        await context.manager.close(id: server.id)
        _ = await prepare.value
        XCTAssertLessThan(Date().timeIntervalSince(start), 5, "açılış süre sınırını beklemeden biter")
        let gone = await eventually(timeout: 3) { allGone([fake]) }
        XCTAssertTrue(gone, "açılmakta olan ssh sonlandırılır")
        let closed = await context.manager.currentState(for: server.id)
        XCTAssertEqual(closed, .closed)
        let master = await context.manager.masterIdentity(for: server.id)
        XCTAssertNil(master)
        let live = await context.manager.liveChildIdentities()
        XCTAssertEqual(live, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: context.configuration.layout.controlPath(for: server.id)))

        // Sahte ssh devam etse bile (ölü) durum açığa dönmez; yeni istek yeniden açar.
        try Data().write(to: fakeDirectory.appendingPathComponent("devam"))
        try await Task.sleep(for: .milliseconds(200))
        let still = await context.manager.currentState(for: server.id)
        XCTAssertEqual(still, .closed)
        XCTAssertEqual(runGGSSH(["hazirla", "sunucu1"], environment: ggEnvironment).status, 0)
        let reopened = await context.manager.currentState(for: server.id)
        XCTAssertEqual(reopened, .open)
        let spawnCount = await context.manager.masterSpawnCount
        XCTAssertEqual(spawnCount, 2)
    }

    // MARK: Yer tutucu ayar

    /// Ana bağlantı açılırken gg-ssh yanıt bekler; yer tutucu ("kapalı") ayar bu süre boyunca diskte kalır, ayar dosyasının
    /// olağan ömrü dolsa da silinmez. gg-ssh'in süresi dolup eşleşme verdiği an ssh yer tutucuyu okur ve kullanıcının
    /// ayarına düşmeden başarısız olur. Yanıt gelince son ayar yazılır ve olağan ömrünü yaşar.
    func testPlaceholderLivesWhileWaitingAndSSHFailsClosed() async throws {
        fakeDirectory = try makeShortTempDirectory("ggfake")
        let fake = try FakeSSH.install(in: fakeDirectory, expectedPassword: password)
        context = try SSHTestContext(sshPath: fake, openTimeout: 8, runFileLifetime: 0.3)
        let server = context.service.add(context.passwordlessServer(), password: password)
        try await context.manager.start()
        try Data().write(to: fakeDirectory.appendingPathComponent("bekle"))

        let prepare = Task.detached { [env = ggEnvironment] in runGGSSH(["hazirla", "sunucu1"], environment: env, timeout: 15) }
        let spawned = await eventually { await self.context.manager.liveChildIdentities().contains { $0.path == "/bin/zsh" } }
        XCTAssertTrue(spawned)
        try await Task.sleep(for: .milliseconds(900))  // olağan ömür (0,3 sn) çoktan doldu

        let runFile = context.configuration.layout.runFile(alias: "sunucu1")
        XCTAssertTrue(FileManager.default.fileExists(atPath: runFile), "yer tutucu bekleme boyunca silinmemeli")
        let placeholder = (try? String(contentsOfFile: runFile, encoding: .utf8)) ?? ""
        XCTAssertTrue(placeholder.contains("kapali sunucu1 zaman"), placeholder)

        // gg-ssh'in süresinin dolup eşleşme verdiği an: Match exec hep başarılı, ssh aynı klasördeki ayarı okur.
        let timedOut = context.root.appendingPathComponent("suresi-dolmus-ayar").path
        try context.writeClientConfig(ggSSHPath: "/usr/bin/true", to: timedOut)
        let ssh = context.ssh(["sunucu1", "true"], config: timedOut)
        XCTAssertNotEqual(ssh.status, 0)
        XCTAssertTrue(ssh.output.contains("zamanında açılamadı"), "kullanıcının ayarına düşmemeli: \(ssh.output)")

        try Data().write(to: fakeDirectory.appendingPathComponent("devam"))
        let result = await prepare.value
        XCTAssertEqual(result.status, 0, result.stderr)
        let state = await context.manager.currentState(for: server.id)
        XCTAssertEqual(state, .open)
        let final = (try? String(contentsOfFile: runFile, encoding: .utf8)) ?? ""
        XCTAssertTrue(final.contains("Kip: Şifresiz"), final)
        let expired = await eventually(timeout: 3) { !FileManager.default.fileExists(atPath: runFile) }
        XCTAssertTrue(expired, "son ayar olağan ömrünü yaşar")
    }

    /// Anahtar açıldı, ajan hazır, ssh henüz başlamadı: o anda gelen kapatma ssh'ı hiç başlatmaz, anahtarı bırakır.
    func testCloseAfterKeyLoadPreventsSpawn() async throws {
        context = try SSHTestContext()
        let server = context.service.add(context.passwordlessServer(), privateKey: TestSSHD.shared.userKey)
        try context.writeClientConfig()
        try await context.manager.start()
        let manager = context.manager
        let id = server.id
        await manager.setAgentReadyHook { _ in await manager.close(id: id) }
        let result = context.ssh(["-o", "BatchMode=yes", "sunucu1", "echo girdi"], timeout: 10)
        XCTAssertNotEqual(result.status, 0)
        XCTAssertFalse(result.output.contains("girdi"))
        let spawned = await manager.masterSpawnCount
        XCTAssertEqual(spawned, 0, "iptal edilen açılış ssh başlatmaz")
        let state = await manager.currentState(for: id)
        XCTAssertEqual(state, .closed)
        let names = try FileManager.default.contentsOfDirectory(atPath: context.configuration.layout.base.path)
        XCTAssertFalse(names.contains { $0.hasPrefix("a-") }, "ajan klasörü kalmaz")

        await manager.setAgentReadyHook(nil)
        let again = context.ssh(["-o", "BatchMode=yes", "sunucu1", "echo tamam"], timeout: 10)
        XCTAssertEqual(again.status, 0, again.output)
    }

    // MARK: Durdurma engelleri siler

    func testStopClearsBlocksSoStoredSecretIsRetriedAfterRestart() async throws {
        let server = try await startFake(storedPassword: "yanlis-sifre")
        XCTAssertEqual(runGGSSH(["hazirla", "sunucu1"], environment: ggEnvironment).status, 0)
        let blocked = await context.manager.currentState(for: server.id)
        XCTAssertEqual(blocked, .failed(.wrongCredentials))
        _ = runGGSSH(["hazirla", "sunucu1"], environment: ggEnvironment)
        XCTAssertEqual(FakeSSH.calls(in: fakeDirectory), 1, "aynı çalışmada yeniden denenmez")

        await context.manager.stop()
        try await context.manager.start()
        _ = runGGSSH(["hazirla", "sunucu1"], environment: ggEnvironment)
        XCTAssertEqual(FakeSSH.calls(in: fakeDirectory), 2, "yeniden başlayınca engel yok: kayıtlı sır bir kez daha denenir")
        _ = runGGSSH(["hazirla", "sunucu1"], environment: ggEnvironment)
        XCTAssertEqual(FakeSSH.calls(in: fakeDirectory), 2, "yeni çalışmada engel yeniden konur")
    }

    // MARK: İkinci kopya

    func testSecondInstanceWithoutSocketTouchesNoFiles() async throws {
        context = try SSHTestContext()
        var disabled = context.passwordlessServer()
        disabled.accessEnabled = false
        let server = context.service.add(disabled, privateKey: TestSSHD.shared.userKey)
        let other = context.service.add(context.passwordlessServer(alias: "sunucu2"), privateKey: TestSSHD.shared.userKey)
        try await context.manager.start()
        // Birinci kopya ayar dosyalarını yazar (erişim kapalı: sunucuya gitmeden).
        XCTAssertEqual(runGGSSH(["hazirla", "sunucu1"], environment: ggEnvironment).status, 0)
        let runFile = context.configuration.layout.runFile(alias: "sunucu1")
        let before = try Data(contentsOf: URL(fileURLWithPath: runFile))
        let snapshot = try directorySnapshot(context.configuration.layout.base.path)

        let second = SSHSessionManager(configuration: context.configuration, serverService: context.service)
        do {
            try await second.start()
            XCTFail("ikinci kopya soketi alamamalı")
        } catch {
            XCTAssertEqual(error as? SSHSessionError, .alreadyRunning)
        }
        let original = context.service.entries()
        await second.serversChanged(original)
        context.service.update(server.id) { $0.port += 1 }
        context.service.remove(other.id)
        await second.serversChanged(context.service.entries())
        await second.stop()
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: runFile)), before, "birincinin ayar dosyası silinmez")
        XCTAssertEqual(try directorySnapshot(context.configuration.layout.base.path), snapshot, "hiçbir dosya değişmez")

        // Aynı değişiklik soketi tutan kopyada dosyayı siler: test boşa geçmiyor.
        await context.manager.serversChanged(original)
        await context.manager.serversChanged(context.service.entries())
        XCTAssertFalse(FileManager.default.fileExists(atPath: runFile))
    }

    /// Klasördeki her girdinin yolu, türü ve (düz dosyaysa) içeriği.
    private func directorySnapshot(_ path: String) throws -> [String: Data] {
        var result: [String: Data] = [:]
        let enumerator = FileManager.default.enumerator(atPath: path)
        while let relative = enumerator?.nextObject() as? String {
            let full = path + "/" + relative
            guard let info = PrivateFiles.lstatInfo(full) else { continue }
            let kind = info.st_mode & S_IFMT
            result[relative] = kind == S_IFREG ? (try Data(contentsOf: URL(fileURLWithPath: full))) : Data("tür \(kind)".utf8)
        }
        return result
    }
}
