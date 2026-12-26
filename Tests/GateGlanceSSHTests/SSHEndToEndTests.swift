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

    /// Ajan klasörleri (`a-*`) giriş bitince kalmaz.
    private func agentDirectories() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: context.configuration.layout.base.path)) ?? []
        return names.filter { $0.hasPrefix("a-") }
    }

    func testRealLoginWithEveryKeyTypeUsesOnlyTheMasterSSH() async throws {
        let sshd = TestSSHD.shared
        let keys: [(alias: String, key: Data, passphrase: String?)] = [
            ("sunucu1", sshd.userKey, nil), ("sunucu2", sshd.ecdsaKey, nil), ("sunucu3", sshd.rsaKey, nil),
            ("sunucu4", sshd.protectedKey, sshd.passphrase),
        ]
        for entry in keys {
            context.service.add(context.passwordlessServer(alias: entry.alias), privateKey: entry.key, passphrase: entry.passphrase)
        }
        try context.writeClientConfig()
        try await context.manager.start()
        for entry in keys {
            let result = context.ssh(["-o", "BatchMode=yes", entry.alias, "echo tamam-\(entry.alias)"], timeout: 10)
            XCTAssertEqual(result.status, 0, "\(entry.alias): \(result.output)")
            XCTAssertTrue(result.output.contains("tamam-\(entry.alias)"), entry.alias)
        }
        let spawned = await context.manager.masterSpawnCount
        let loads = await context.manager.keyLoadCount
        let answers = await context.manager.askpassAnswers
        XCTAssertEqual(spawned, 4)
        XCTAssertEqual(loads, 4)
        XCTAssertEqual(answers, 0, "anahtar parolası askpass ile ssh'a verilmez; anahtar uygulamada açılır")
        let live = await context.manager.liveChildIdentities()
        XCTAssertEqual(live.map(\.path), Array(repeating: "/usr/bin/ssh", count: 4), "ssh-agent ya da ssh-add başlatılmaz")
        XCTAssertEqual(agentDirectories(), [], "giriş bitince ajan soketi kapanır")
    }

    func testPassphraseKeyOpensInAppAndLeaksNothing() async throws {
        let sshd = TestSSHD.shared
        let server = try await startPasswordless(key: sshd.protectedKey, passphrase: sshd.passphrase)
        let result = context.ssh(["-v", "sunucu1", "echo tamam"], timeout: 10)
        XCTAssertEqual(result.status, 0, result.output)
        XCTAssertTrue(result.output.contains("tamam"))
        let answers = await context.manager.askpassAnswers
        XCTAssertEqual(answers, 0)

        // Sır sızıntısı: ps argümanları, kendi süreçlerinin argümanı, dosyalar, ssh -v çıktısı.
        let secret = sshd.passphrase
        XCTAssertFalse(result.output.contains(secret))
        XCTAssertEqual(LeakScan.processArgumentsContaining(secret), 0)
        let live = await context.manager.liveChildIdentities()
        XCTAssertEqual(live.count, 1, "yalnız ana bağlantı kalır")
        for identity in live {
            XCTAssertFalse(LeakScan.processContains(identity.pid, secret))
        }
        let master = await context.manager.masterIdentity(for: server.id)
        XCTAssertEqual(master?.path, "/usr/bin/ssh")
        XCTAssertEqual(LeakScan.filesContaining(secret, under: context.root), 0)
        // Anahtar diske yazılmaz: parolalı dosyanın gövdesi de, açılmış gizli tohum da hiçbir dosyada yok.
        let keyLines = String(decoding: sshd.protectedKey, as: UTF8.self).split(separator: "\n")
        XCTAssertEqual(LeakScan.filesContaining(String(keyLines[2]), under: context.root), 0)
        let seed = try XCTUnwrap(TestKeys.ed25519Seed(sshd.userKey))
        XCTAssertEqual(LeakScan.filesContaining(seed, under: context.root), 0)
        XCTAssertEqual(agentDirectories(), [])
    }

    func testWrongPassphraseIsNotRetriedUntilChanged() async throws {
        let sshd = TestSSHD.shared
        let server = try await startPasswordless(key: sshd.protectedKey, passphrase: "yanlis-parola")
        let first = context.ssh(["sunucu1", "true"], timeout: 10)
        XCTAssertEqual(first.status, 255)
        XCTAssertTrue(first.output.contains("kabul edilmedi"), first.output)
        let state = await context.manager.currentState(for: server.id)
        XCTAssertEqual(state, .failed(.wrongCredentials))
        var spawned = await context.manager.masterSpawnCount
        XCTAssertEqual(spawned, 0, "yanlış parolada anahtar açılmaz, sunucuya gidilmez")

        _ = context.ssh(["sunucu1", "true"], timeout: 10)
        var loads = await context.manager.keyLoadCount
        XCTAssertEqual(loads, 1, "aynı sırla yeniden denenmez")

        context.service.setSecrets(server.id) { $0.passphrase = sshd.passphrase }
        let fixed = context.ssh(["sunucu1", "echo duzeldi"], timeout: 10)
        XCTAssertEqual(fixed.status, 0, fixed.output)
        loads = await context.manager.keyLoadCount
        spawned = await context.manager.masterSpawnCount
        XCTAssertEqual(loads, 2)
        XCTAssertEqual(spawned, 1)
        let answers = await context.manager.askpassAnswers
        XCTAssertEqual(answers, 0)
    }

    func testUnusableKeyIsExplainedAndNotBlocked() async throws {
        var server = context.passwordlessServer()
        server = context.service.add(server, privateKey: Data("-----BEGIN DSA PRIVATE KEY-----\nMAMCAQA=\n-----END DSA PRIVATE KEY-----\n".utf8))
        try context.writeClientConfig()
        try await context.manager.start()
        let first = context.ssh(["sunucu1", "true"], timeout: 10)
        XCTAssertEqual(first.status, 255)
        XCTAssertTrue(first.output.contains("özel anahtar okunamadı ya da biçimi desteklenmiyor"), first.output)
        let state = await context.manager.currentState(for: server.id)
        guard case .failed(.other(let message)) = state else { return XCTFail("\(state)") }
        XCTAssertTrue(message.contains("DSA"), message)
        let spawned = await context.manager.masterSpawnCount
        XCTAssertEqual(spawned, 0)

        // Engel konmaz: anahtar düzelince aynı kayıt açılır.
        context.service.setSecrets(server.id) { $0.privateKey = TestSSHD.shared.userKey }
        let fixed = context.ssh(["sunucu1", "echo duzeldi"], timeout: 10)
        XCTAssertEqual(fixed.status, 0, fixed.output)
    }

    /// Aynı kullanıcıdan bir süreç ajan soketini kendi dinleyicisiyle değiştirse de anahtar ona gitmez: uygulama soketi
    /// yalnız sunar, hiçbir şey yollamaz. ssh sahte uca bağlanır, imza alamaz, giriş başarısız olur.
    func testReplacedAgentSocketReceivesNoKeyMaterial() async throws {
        let sshd = TestSSHD.shared
        let publicBlob = Data(try SSHPrivateKey.loadResult(Secret(data: sshd.userKey), passphrase: nil).get().publicBlob)
        let fake = LockedBox<FakeAgentListener?>(nil)
        await context.manager.setAgentReadyHook { path in
            fake.update { $0 = FakeAgentListener(path: path, publicBlob: publicBlob) }
        }
        let server = try await startPasswordless()
        let result = context.ssh(["-o", "BatchMode=yes", "sunucu1", "echo girdi"], timeout: 10)
        XCTAssertEqual(result.status, 255, result.output)
        XCTAssertFalse(result.output.contains("girdi"))
        let state = await context.manager.currentState(for: server.id)
        XCTAssertNotEqual(state, .open)

        let listener = try XCTUnwrap(fake.value)
        listener.stop()
        let types = listener.messageTypes
        XCTAssertTrue(types.contains(SSHKeyAgent.requestIdentities), "ssh sahte sokete gerçekten bağlandı: \(types)")
        XCTAssertTrue(types.contains(SSHKeyAgent.signRequest), "ssh imza istedi, alamadı: \(types)")
        XCTAssertFalse(types.contains(17) || types.contains(25), "anahtar ekleme iletisi gelmez")
        let received = Data(listener.receivedBytes)
        let seed = try XCTUnwrap(TestKeys.ed25519Seed(sshd.userKey))
        XCTAssertNil(received.range(of: seed), "gizli tohum sahte uca gitmez")
        let bodyLine = String(decoding: sshd.userKey, as: UTF8.self).split(separator: "\n")[2]
        XCTAssertNil(received.range(of: Data(bodyLine.utf8)))
        XCTAssertEqual(agentDirectories(), [])
    }

    /// Soket yolunu bilen başka süreçler (ssh-add -l, test sürecinin ham isteği) ana ssh'tan önce kuyruğa girse de yanıt
    /// alamaz; giriş yine başarılı olur.
    func testOtherProcessesGetNothingFromAgentWhileLoginSucceeds() async throws {
        let sshd = TestSSHD.shared
        let publicBlob = Data(try SSHPrivateKey.loadResult(Secret(data: sshd.userKey), passphrase: nil).get().publicBlob)
        let probes = LockedBox<[ChildProcess]>([])
        let raw = LockedBox<[Task<(reply: [UInt8], closedByPeer: Bool, seconds: TimeInterval), Never>]>([])
        let socketPath = LockedBox<String?>(nil)
        let home = context.root.path
        await context.manager.setAgentReadyHook { path in
            socketPath.update { $0 = path }
            let environment = ["SSH_AUTH_SOCK": path, "PATH": "/usr/bin:/bin", "HOME": home]
            if let list = try? ChildProcess.spawn(path: "/usr/bin/ssh-add", arguments: ["-l"], environment: environment).process {
                probes.update { $0.append(list) }
            }
            let sign = [SSHKeyAgent.signRequest] + Array(TestKeys.wireString(publicBlob)) + Array(TestKeys.wireString("veri")) + [0, 0, 0, 0]
            let frame = withUnsafeBytes(of: UInt32(sign.count).bigEndian, Array.init) + sign
            let identities: [UInt8] = [0, 0, 0, 1, SSHKeyAgent.requestIdentities]
            for request in [identities, frame] {
                raw.update { $0.append(Task.detached { RawAgentClient.exchange(path, send: request, timeout: 5) }) }
            }
            try? await Task.sleep(for: .milliseconds(150))  // bağlantılar kuyruğa girsin
        }
        let server = try await startPasswordless()
        let result = context.ssh(["-o", "BatchMode=yes", "sunucu1", "echo tamam"], timeout: 10)
        XCTAssertEqual(result.status, 0, result.output)
        let state = await context.manager.currentState(for: server.id)
        XCTAssertEqual(state, .open)

        let probe = try XCTUnwrap(probes.value.first)
        let exited = await probe.waitForExit(timeout: 5)
        XCTAssertTrue(exited)
        let listed = await probe.output()
        XCTAssertNotEqual(probe.exitCode, 0, listed)
        XCTAssertFalse(listed.contains(TestKeys.fingerprint(publicBlob)), listed)
        for task in raw.value {
            let answer = await task.value
            XCTAssertTrue(answer.reply.isEmpty)
            XCTAssertTrue(answer.closedByPeer)
        }
        // Giriş bitince soket yok: sonradan gelen hiçbir şeye bağlanamaz.
        let path = try XCTUnwrap(socketPath.value)
        XCTAssertNil(PrivateFiles.lstatInfo(path))
        let late = await Shell.runWithoutTerminal("/usr/bin/ssh-add", ["-l"], environment: ["SSH_AUTH_SOCK": path, "PATH": "/usr/bin:/bin", "HOME": home],
                                                  timeout: 5)
        XCTAssertNotEqual(late.status, 0)
        XCTAssertEqual(agentDirectories(), [])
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
