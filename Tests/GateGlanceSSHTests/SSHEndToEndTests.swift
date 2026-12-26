import Darwin
import Foundation
import XCTest
@testable import GateGlanceCore
@testable import GateGlanceSSH

/// Gerçek `sshd` (kullanıcı yetkisiyle, 127.0.0.1) ve gerçek gg-ssh ile uçtan uca. Her ssh çağrısı `-F` ile ve süre
/// sınırıyla yapılır; istem bekleyip takılan çağrı `timedOut` olarak düşer.
final class SSHEndToEndTests: XCTestCase {
    private var context: SSHTestContext!

    // Eşzamanlı: test gözlemcisi (sshd'yi paket sonunda kapatır) ana iş parçacığında kaydedilmeli.
    override func setUpWithError() throws {
        try TestSSHD.shared.require()
        context = try SSHTestContext()
    }

    override func tearDown() async throws {
        await context?.cleanup()
    }

    private func startPasswordless(key: Data? = nil, passphrase: String? = nil, extra: String = "") async throws -> SSHServer {
        let server = context.service.add(context.passwordlessServer(), privateKey: key ?? TestSSHD.shared.userKey, passphrase: passphrase)
        try context.writeClientConfig(extra: extra)
        try await context.manager.start()
        return server
    }

    func testPasswordlessSSHScpSftpRsyncGitInBatchMode() async throws {
        let server = try await startPasswordless()
        let ssh = context.ssh(["-o", "BatchMode=yes", "sunucu1", "echo tamam"])
        XCTAssertEqual(ssh.status, 0, ssh.output)
        XCTAssertTrue(ssh.output.contains("tamam"))
        let state = await context.manager.currentState(for: server.id)
        XCTAssertEqual(state, .open)

        let env = context.clientEnvironment
        let source = context.root.appendingPathComponent("kaynak.txt")
        try "veri\n".write(to: source, atomically: true, encoding: .utf8)
        let scpTarget = context.root.appendingPathComponent("scp.txt")
        let scp = Shell.run("/usr/bin/scp", ["-F", context.configPath, "-o", "BatchMode=yes", source.path, "sunucu1:\(scpTarget.path)"],
                            environment: env, timeout: 10)
        XCTAssertEqual(scp.status, 0, scp.output)
        XCTAssertEqual(try String(contentsOf: scpTarget, encoding: .utf8), "veri\n")

        let sftp = Shell.run("/usr/bin/sftp", ["-F", context.configPath, "-b", "-", "sunucu1"], environment: env,
                             input: Data("ls \(context.root.path)\n".utf8), timeout: 10)
        XCTAssertEqual(sftp.status, 0, sftp.output)
        XCTAssertTrue(sftp.output.contains("kaynak.txt"))

        let rsyncTarget = context.root.appendingPathComponent("rsync.txt")
        let rsync = Shell.run("/usr/bin/rsync", ["-e", "ssh -F \(context.configPath) -o BatchMode=yes", source.path, "sunucu1:\(rsyncTarget.path)"],
                              environment: env, timeout: 10)
        XCTAssertEqual(rsync.status, 0, rsync.output)
        XCTAssertEqual(try String(contentsOf: rsyncTarget, encoding: .utf8), "veri\n")

        let bare = context.root.appendingPathComponent("depo.git")
        var gitEnv = env
        gitEnv["GIT_CONFIG_NOSYSTEM"] = "1"
        gitEnv["GIT_SSH_COMMAND"] = "ssh -F \(context.configPath) -o BatchMode=yes"
        XCTAssertEqual(Shell.run("/usr/bin/git", ["init", "-q", "--bare", bare.path], environment: gitEnv).status, 0)
        let clone = Shell.run("/usr/bin/git", ["clone", "-q", "sunucu1:\(bare.path)", context.root.appendingPathComponent("klon").path],
                              environment: gitEnv, timeout: 15)
        XCTAssertEqual(clone.status, 0, clone.output)
        let spawned = await context.manager.masterSpawnCount
        XCTAssertEqual(spawned, 1, "tüm araçlar tek ana bağlantıyı kullanır")
    }

    func testEightParallelSessionsShareOneMaster() async throws {
        _ = try await startPasswordless()
        let results = await withTaskGroup(of: CommandResult.self) { group in
            for index in 0..<8 {
                group.addTask { [context] in context!.ssh(["-o", "BatchMode=yes", "sunucu1", "echo oturum\(index)"]) }
            }
            var all: [CommandResult] = []
            for await result in group { all.append(result) }
            return all
        }
        XCTAssertEqual(results.filter { $0.status == 0 }.count, 8, results.map(\.output).joined(separator: "\n"))
        let spawned = await context.manager.masterSpawnCount
        XCTAssertEqual(spawned, 1, "eşzamanlı istekler tek açılışı bekler")
    }

    func testPromptModeRefusesBatchModeAndIgnoresValidAgentKey() async throws {
        let agent = try TestAgent(key: TestSSHD.shared.userKey, directory: context.root)
        defer { agent.stop() }
        var server = context.passwordlessServer()
        server.mode = .prompt
        context.service.add(server)
        let sshd = TestSSHD.shared
        // Kullanıcının sonraki blokları ajanı ve anahtarı açar; Şifreli ayar ilk okunduğu için geçersiz kalır.
        try context.writeClientConfig(extra: """
        Host sunucu1 normal
          IdentityAgent \(agent.socket)
          PubkeyAuthentication yes
          IdentitiesOnly no
        Host normal
          HostName 127.0.0.1
          Port \(sshd.port)
          User \(context.currentUser)

        """)
        try await context.manager.start()
        let env = ["SSH_AUTH_SOCK": agent.socket]
        let control = context.ssh(["-o", "BatchMode=yes", "normal", "echo ajan-gecerli"], environment: env, timeout: 8)
        XCTAssertEqual(control.status, 0, "ajandaki anahtar gerçekten geçerli: \(control.output)")

        let refused = context.ssh(["-v", "-o", "BatchMode=yes", "sunucu1", "echo girdi"], environment: env, timeout: 8)
        XCTAssertFalse(refused.timedOut, "BatchMode istem bekleyip takılmamalı")
        XCTAssertEqual(refused.status, 255)
        XCTAssertFalse(refused.output.contains("girdi"))
        XCTAssertFalse(refused.output.contains("Offering public key"), "Şifreli kipte anahtar denenmemeli")
        XCTAssertFalse(refused.output.contains("Will attempt key"))
        XCTAssertFalse(refused.output.contains("Authenticated to"))
        let spawned = await context.manager.masterSpawnCount
        XCTAssertEqual(spawned, 0)
        XCTAssertEqual(context.service.loginSecretCalls, 0, "Şifreli sunucunun sırrı istenmez")
    }

    func testAccessDisabledFailsImmediatelyWithMessage() async throws {
        var server = context.passwordlessServer()
        server.accessEnabled = false
        context.service.add(server, privateKey: TestSSHD.shared.userKey)
        try context.writeClientConfig()
        try await context.manager.start()
        let start = Date()
        let result = context.ssh(["sunucu1", "echo girdi"], timeout: 8)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        XCTAssertEqual(result.status, 255)
        XCTAssertTrue(result.output.contains("GateGlance: 'sunucu1' için erişim kapalı."), result.output)
        XCTAssertFalse(result.output.contains("girdi"))
        XCTAssertEqual(context.service.loginSecretCalls, 0)
    }

    func testModeSwitchAndAccessCloseDropOpenSessions() async throws {
        let server = try await startPasswordless()
        let session = try context.backgroundSSH(["sunucu1", "sleep 20"])
        defer { if session.isRunning { session.terminate() } }
        let opened = await eventually { await self.context.manager.currentState(for: server.id) == .open }
        XCTAssertTrue(opened)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(session.isRunning)

        // Şifreli yapınca açık oturum düşer ve yeni BatchMode girişi reddedilir.
        context.service.update(server.id) { $0.mode = .prompt }
        await context.syncEntries()
        let dropped = await eventually(timeout: 5) { !session.isRunning }
        XCTAssertTrue(dropped, "kip değişince açık oturum düşmeli")
        XCTAssertNotEqual(context.ssh(["-o", "BatchMode=yes", "sunucu1", "true"], timeout: 8).status, 0)

        // Yeniden Şifresiz: yeni ana bağlantı açılır.
        context.service.update(server.id) { $0.mode = .passwordless }
        await context.syncEntries()
        let second = try context.backgroundSSH(["sunucu1", "sleep 20"])
        defer { if second.isRunning { second.terminate() } }
        let reopened = await eventually { await self.context.manager.currentState(for: server.id) == .open }
        XCTAssertTrue(reopened)
        try await Task.sleep(for: .milliseconds(300))
        let spawned = await context.manager.masterSpawnCount
        XCTAssertEqual(spawned, 2)

        // Erişimi kapatınca açık oturum düşer, yeni giriş iletiyle reddedilir.
        context.service.update(server.id) { $0.accessEnabled = false }
        await context.syncEntries()
        let droppedAgain = await eventually(timeout: 5) { !second.isRunning }
        XCTAssertTrue(droppedAgain, "erişim kapatınca açık oturum düşmeli")
        let refused = context.ssh(["sunucu1", "true"], timeout: 8)
        XCTAssertTrue(refused.output.contains("erişim kapalı"), refused.output)
    }

    func testHostKeyChangeStopsAndIsNotRetried() async throws {
        let sshd = TestSSHD.shared
        let server = context.service.add(context.passwordlessServer(hostKeys: [sshd.otherHostKeyLine]), privateKey: sshd.userKey)
        try context.writeClientConfig()
        try await context.manager.start()
        let first = context.ssh(["sunucu1", "true"], timeout: 10)
        XCTAssertEqual(first.status, 255)
        XCTAssertTrue(first.output.contains("anahtarı değişti"), first.output)
        let state = await context.manager.currentState(for: server.id)
        XCTAssertEqual(state, .failed(.hostKeyChanged))
        let second = context.ssh(["sunucu1", "true"], timeout: 10)
        XCTAssertTrue(second.output.contains("anahtarı değişti"))
        let spawned = await context.manager.masterSpawnCount
        XCTAssertEqual(spawned, 1, "kayıt değişmeden yeniden denenmez")

        // Şifreli kipte de onaylı anahtar uyuşmazsa ssh durur (soru sorulmaz, takılmaz).
        context.service.update(server.id) { $0.mode = .prompt }
        await context.syncEntries()
        let prompt = context.ssh(["-o", "BatchMode=no", "sunucu1", "true"], timeout: 8)
        XCTAssertFalse(prompt.timedOut)
        XCTAssertEqual(prompt.status, 255)
        XCTAssertTrue(prompt.output.contains("Host key verification failed"), prompt.output)

        // Kayıt düzelince açılır.
        context.service.update(server.id) {
            $0.mode = .passwordless
            $0.hostKeys = [sshd.hostKeyLine]
        }
        await context.syncEntries()
        let fixed = context.ssh(["sunucu1", "echo duzeldi"], timeout: 10)
        XCTAssertEqual(fixed.status, 0, fixed.output)
    }

    func testPassphraseKeyUsesAskpassOnceAndLeaksNothing() async throws {
        let sshd = TestSSHD.shared
        let server = try await startPasswordless(key: sshd.protectedKey, passphrase: sshd.passphrase)
        let result = context.ssh(["-v", "sunucu1", "echo tamam"], timeout: 10)
        XCTAssertEqual(result.status, 0, result.output)
        XCTAssertTrue(result.output.contains("tamam"))
        let answers = await context.manager.askpassAnswers
        XCTAssertEqual(answers, 1)

        // Sır sızıntısı: ps argümanları, kendi süreçlerinin argüman ve ortamı, dosyalar, ssh -v çıktısı.
        let secret = sshd.passphrase
        XCTAssertFalse(result.output.contains(secret))
        XCTAssertEqual(LeakScan.processArgumentsContaining(secret), 0)
        let live = await context.manager.liveChildIdentities()
        XCTAssertEqual(live.count, 1, "giriş bitince geçici ajan kapanır; yalnız ana bağlantı kalır")
        for identity in live {
            // Yalnız argv görünür; ortam AskpassTests'te sahte ssh'ın kendi yazdığı dosyayla taranır.
            XCTAssertFalse(LeakScan.processContains(identity.pid, secret))
        }
        let master = await context.manager.masterIdentity(for: server.id)
        XCTAssertEqual(master?.path, "/usr/bin/ssh")
        XCTAssertEqual(LeakScan.filesContaining(secret, under: context.root), 0)
        // Anahtar diske yazılmaz: özel anahtarın gövdesinden bir satır hiçbir dosyada yok.
        let keyLines = String(decoding: sshd.protectedKey, as: UTF8.self).split(separator: "\n")
        XCTAssertEqual(LeakScan.filesContaining(String(keyLines[2]), under: context.root), 0)
    }

    func testWrongPassphraseIsNotRetriedUntilChanged() async throws {
        let sshd = TestSSHD.shared
        let server = try await startPasswordless(key: sshd.protectedKey, passphrase: "yanlis-parola")
        let first = context.ssh(["sunucu1", "true"], timeout: 10)
        XCTAssertEqual(first.status, 255)
        XCTAssertTrue(first.output.contains("kabul edilmedi"), first.output)
        let state = await context.manager.currentState(for: server.id)
        XCTAssertEqual(state, .failed(.wrongCredentials))
        let answers = await context.manager.askpassAnswers
        let refusals = await context.manager.askpassRefusals
        XCTAssertEqual(answers, 1, "parola bir kez verilir")
        XCTAssertGreaterThanOrEqual(refusals, 1, "ssh-add'in ikinci sorusu (aynı numara) reddedilir")

        _ = context.ssh(["sunucu1", "true"], timeout: 10)
        var adds = await context.manager.keyAddCount
        XCTAssertEqual(adds, 1, "aynı sırla yeniden denenmez")

        context.service.setSecrets(server.id) { $0.passphrase = sshd.passphrase }
        let fixed = context.ssh(["sunucu1", "echo duzeldi"], timeout: 10)
        XCTAssertEqual(fixed.status, 0, fixed.output)
        adds = await context.manager.keyAddCount
        XCTAssertEqual(adds, 2)
    }

    func testStopClosesMastersAndRemovesFiles() async throws {
        let server = try await startPasswordless()
        XCTAssertEqual(context.ssh(["sunucu1", "true"], timeout: 10).status, 0)
        let identity = await context.manager.masterIdentity(for: server.id)
        let master = try XCTUnwrap(identity)
        XCTAssertEqual(PrivateFiles.lstatInfo(context.configuration.layout.base.path).map { $0.st_mode & 0o777 }, 0o700)
        XCTAssertEqual(PrivateFiles.lstatInfo(context.configuration.layout.socketPath).map { $0.st_mode & 0o777 }, 0o600)
        await context.manager.stop()
        XCTAssertTrue(allGone([master]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: context.configuration.layout.socketPath))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: context.configuration.layout.runDirectory), [])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: context.configuration.layout.masterDirectory), [])
    }

    func testHostKeyScan() async throws {
        let sshd = TestSSHD.shared
        try await context.manager.start()
        let keys = try await context.manager.scanHostKeys(host: "127.0.0.1", port: sshd.port)
        XCTAssertEqual(keys.map(\.line), [sshd.hostKeyLine])
        XCTAssertEqual(keys.first?.fingerprint, sshd.hostFingerprint)
        do {
            _ = try await context.manager.scanHostKeys(host: "a b", port: 22)
            XCTFail("geçersiz adres")
        } catch {
            XCTAssertEqual(error as? SSHHostKeyScanError, .invalidInput)
        }
        let start = Date()
        do {
            _ = try await context.manager.scanHostKeys(host: "127.0.0.1", port: TestSSHD.freePort())
            XCTFail("kapalı port")
        } catch {
            XCTAssertEqual(error as? SSHHostKeyScanError, .unreachable)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 8)
    }
}
