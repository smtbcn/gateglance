import Darwin
import Foundation
import XCTest
@testable import GateGlanceCore
@testable import GateGlanceSSH

/// Bağlayıcı satırları dosyada dururken uygulama kapalı, silinmiş ya da donmuşsa `ssh <ad>` bugünkü gibi çalışır;
/// hiçbir durumda bir araç istem bekleyip takılmaz.
final class SSHFallbackTests: XCTestCase {
    private var context: SSHTestContext!
    private var agent: TestAgent?

    override func setUpWithError() throws {
        try TestSSHD.shared.require()
        context = try SSHTestContext()
    }

    override func tearDown() async throws {
        agent?.stop()
        await context?.cleanup()
    }

    /// Kullanıcının kendi bloğu: kendi ajanıyla, kendi anahtarıyla bağlanır.
    private func userBlock(agentSocket: String) -> String {
        """
        Host sunucu1
          HostName 127.0.0.1
          Port \(TestSSHD.shared.port)
          User \(context.currentUser)
          IdentityAgent \(agentSocket)

        """
    }

    private func timed(_ config: String) -> (CommandResult, TimeInterval) {
        let start = Date()
        let result = context.ssh(["sunucu1", "echo tamam"], config: config, timeout: 10)
        return (result, Date().timeIntervalSince(start))
    }

    func testUserHostBlockUnchangedWhenAppClosedRemovedUnregisteredOrFrozen() async throws {
        let agent = try TestAgent(key: TestSSHD.shared.userKey, directory: context.root)
        self.agent = agent
        let extra = userBlock(agentSocket: agent.socket)
        let plain = context.root.appendingPathComponent("bugunku").path
        try context.writeClientConfig(extra: extra, includeBlock: false, to: plain)
        try context.writeClientConfig(extra: extra)
        let removed = context.root.appendingPathComponent("silinmis").path
        try context.writeClientConfig(extra: extra, ggSSHPath: "/tmp/gg-yok-\(UUID().uuidString.prefix(8))/GateGlance.app/Contents/MacOS/gg-ssh",
                                      to: removed)

        let (baseline, _) = timed(plain)
        XCTAssertEqual(baseline.status, 0, baseline.output)
        XCTAssertEqual(baseline.output, "tamam\n")
        let baseTime = (0..<2).map { _ in timed(plain).1 }.min()!

        func check(_ label: String, config: String, maxExtra: TimeInterval) {
            let (result, seconds) = timed(config)
            XCTAssertFalse(result.timedOut, label)
            XCTAssertEqual(result.status, baseline.status, label)
            XCTAssertEqual(result.output, baseline.output, "\(label): çıktı aynı, ek satır yok")
            XCTAssertLessThan(seconds - baseTime, maxExtra, label)
        }

        // Uygulama hiç açılmadı: soket klasörü yok.
        check("uygulama kapalı", config: context.configPath, maxExtra: 1)
        // Paket silindi: gg-ssh yolu yok, `test -x` exec'i sessizce eşleşmez sayar.
        check("paket silinmiş", config: removed, maxExtra: 1)

        // Uygulama açık ama ad kayıtlı değil.
        try await context.manager.start()
        check("ad kayıtlı değil", config: context.configPath, maxExtra: 1)
        let asked = await context.manager.prepareRequests
        XCTAssertEqual(asked, 1)

        // Uygulama durdu, soket dosyası kaldı (çöktü).
        await context.manager.stop()
        UnixSocketTools.deadSocket(at: context.configuration.layout.socketPath)
        check("uygulama çöktü", config: context.configPath, maxExtra: 1)
        unlink(context.configuration.layout.socketPath)

        // Uygulama donmuş: soket dinliyor, yanıt yok. gg-ssh ~2 sn sonra vazgeçer.
        let frozen = UnixSocketTools.listenWithoutAccepting(at: context.configuration.layout.socketPath)
        defer { close(frozen) }
        check("uygulama donmuş", config: context.configPath, maxExtra: 3)
    }

    func testHostileNamesDoNotRunCommandsOrReachTheApp() async throws {
        try context.writeClientConfig()
        try await context.manager.start()
        let marker = context.root.appendingPathComponent("isaret").path
        for name in ["../x", "*", "$(touch \(marker))", "a b", "`touch \(marker)`", "x;touch \(marker)", "x'y"] {
            let result = context.ssh([name, "true"], timeout: 10)
            XCTAssertFalse(result.timedOut, name)
            XCTAssertEqual(result.status, 255, name)
            XCTAssertFalse(result.output.contains("GateGlance"), name)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker), "adla komut çalışmadı")
        let asked = await context.manager.prepareRequests
        XCTAssertEqual(asked, 0, "geçersiz ad uygulamaya ulaşmadı")
        let runFiles = try FileManager.default.contentsOfDirectory(atPath: context.configuration.layout.runDirectory)
        XCTAssertEqual(runFiles, [])
    }

    /// Şifreli, erişim kapalı, uygulama yok, ana bağlantı açılamıyor, yanlış parola: ssh (BatchMode), scp, sftp, rsync,
    /// git hiçbirinde istem beklemez. Önce ayarda BatchMode varken, sonra yokken denenir; çağrılar terminalsizdir
    /// (terminalde Şifreli kipin şifre sorması beklenen davranış).
    func testNoToolWaitsForInputInAnyState() async throws {
        let sshd = TestSSHD.shared
        var prompt = context.passwordlessServer(alias: "sifreli")
        prompt.mode = .prompt
        context.service.add(prompt)
        var disabled = context.passwordlessServer(alias: "kapali")
        disabled.accessEnabled = false
        context.service.add(disabled, privateKey: sshd.userKey)
        var unreachable = context.passwordlessServer(alias: "ulasilamaz")
        unreachable.port = TestSSHD.freePort()
        context.service.add(unreachable, privateKey: sshd.userKey)
        let wrong = context.service.add(context.passwordlessServer(alias: "yanlis"), privateKey: sshd.protectedKey, passphrase: "yanlis-parola")
        // Kullanıcının kendi blokları: uygulama yokken bu adlar gerçek sunucuya anahtarsız gider.
        let extra = """
        Host sifreli kapali ulasilamaz yanlis
          HostName 127.0.0.1
          Port \(sshd.port)
          User \(context.currentUser)

        """
        let batchConfig = context.configPath
        let interactiveConfig = context.root.appendingPathComponent("etkilesimli").path
        try context.writeClientConfig(extra: extra)
        try context.writeClientConfig(extra: extra, batchMode: false, to: interactiveConfig)
        try await context.manager.start()

        let source = context.root.appendingPathComponent("kaynak.txt")
        try "veri\n".write(to: source, atomically: true, encoding: .utf8)
        let target = context.root.appendingPathComponent("hedef").path
        let missingApp = context.root.appendingPathComponent("uygulama-yok").path

        func tools(alias: String, config: String, batch: Bool) -> [(String, String, [String], Data?, [String: String])] {
            var list: [(String, String, [String], Data?, [String: String])] = []
            if batch { list.append(("ssh", "/usr/bin/ssh", ["-F", config, "-o", "BatchMode=yes", alias, "true"], nil, [:])) }
            list.append(("scp", "/usr/bin/scp", ["-F", config, source.path, "\(alias):\(target)"], nil, [:]))
            list.append(("sftp", "/usr/bin/sftp", ["-F", config, "-b", "-", alias], Data("ls\n".utf8), [:]))
            list.append(("rsync", "/usr/bin/rsync", ["-e", "ssh -F \(config)", source.path, "\(alias):\(target)"], nil, [:]))
            list.append(("git", "/usr/bin/git", ["ls-remote", "\(alias):\(target).git"], nil,
                         ["GIT_SSH_COMMAND": "ssh -F \(config)", "GIT_CONFIG_NOSYSTEM": "1"]))
            return list
        }

        var calls = 0
        let started = Date()
        for (config, batch) in [(batchConfig, true), (interactiveConfig, false)] {
            for (state, alias, socketDirectory) in [("şifreli", "sifreli", context.base.path), ("erişim kapalı", "kapali", context.base.path),
                                                    ("ana bağlantı açılamıyor", "ulasilamaz", context.base.path),
                                                    ("yanlış parola", "yanlis", context.base.path),
                                                    ("uygulama yok", "sifreli", missingApp)] {
                for (tool, path, arguments, input, toolEnvironment) in tools(alias: alias, config: config, batch: batch) {
                    var environment = context.clientEnvironment
                    environment["GG_SSH_DIR"] = socketDirectory
                    environment.merge(toolEnvironment) { _, new in new }
                    let result = await Shell.runWithoutTerminal(path, arguments, environment: environment, input: input, timeout: 10)
                    let label = "\(state) / \(tool) / BatchMode \(batch ? "var" : "yok")"
                    XCTAssertFalse(result.timedOut, "\(label): istem bekleyip takıldı")
                    XCTAssertNotEqual(result.status, 0, "\(label): \(result.output)")
                    calls += 1
                }
            }
        }
        XCTAssertEqual(calls, 45)
        XCTAssertLessThan(Date().timeIntervalSince(started), 30)
        let answers = await context.manager.askpassAnswers
        XCTAssertEqual(answers, 0, "anahtar parolası askpass'a gitmez")
        // Ulaşılamayan sunucu her çağrıda yeniden denenir; yanlış parola aynı sırla bir daha denenmez.
        let wrongState = await context.manager.currentState(for: wrong.id)
        XCTAssertEqual(wrongState, .failed(.wrongCredentials))
        let loadsBefore = await context.manager.keyLoadCount
        _ = runGGSSH(["hazirla", "yanlis"], environment: ["PATH": "/usr/bin:/bin", "GG_SSH_DIR": context.base.path])
        let loadsAfter = await context.manager.keyLoadCount
        XCTAssertEqual(loadsAfter, loadsBefore, "yanlış parola aynı sırla yeniden denenmez")
    }
}
