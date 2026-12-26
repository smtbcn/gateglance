import Darwin
import Foundation
import XCTest
@testable import GateGlanceCore
@testable import GateGlanceSSH

/// Askpass denetimleri. Gerçek şifre girişi denenmedi: kullanıcı yetkili sshd Mac şifresini doğrulayamaz. Şifre yolu,
/// gerçek ssh gibi askpass'i kendi çocuğu olarak çağıran sahte bir ssh (zsh) ile sınanır. Anahtar parolası askpass'a
/// hiç gitmez (anahtar uygulamada açılır); o yol SSHEndToEndTests'te.
final class AskpassTests: XCTestCase {
    private var context: SSHTestContext!
    private var fakeDirectory: URL!
    private let password = "gg-test-sifre-" + UUID().uuidString.prefix(8)

    override func setUpWithError() throws {
        try TestSSHD.shared.require()
    }

    override func tearDown() async throws {
        await context?.cleanup()
    }

    func testPromptClassification() {
        XCTAssertEqual(AskpassVerifier.classify("ali@10.0.0.1's password: "), .password)
        XCTAssertEqual(AskpassVerifier.classify("(ali@10.0.0.1) Password:"), .password)
        XCTAssertEqual(AskpassVerifier.classify("Enter passphrase for (stdin): "), .passphrase)
        XCTAssertEqual(AskpassVerifier.classify("Enter passphrase for key '/x/id': "), .passphrase)
        for refused in ["Are you sure you want to continue connecting (yes/no/[fingerprint])? ",
                        "Bad passphrase, try again for (stdin): ", "Verification code:", "Allow use of key?", "", "OTP:"] {
            XCTAssertNil(AskpassVerifier.classify(refused), refused)
        }
    }

    /// Ret sözcükleri (allow, confirm...) beklenen kullanıcı adında ya da sunucu adında geçebilir: istemin başında ssh'ın
    /// yazdığı beklenen `kullanıcı@sunucu` aramaya girmez. İstemin geri kalanı ve beklenmeyen kimlik yine aranır.
    func testExpectedUserAndHostAreNotSearchedForRefusedWords() {
        let alias = SSHRunLayout.hostKeyAlias(for: UUID())
        let hosts = [alias, "confirm.example.com"]
        XCTAssertEqual(AskpassVerifier.classify("allowance@\(alias)'s password: ", user: "allowance", hosts: hosts), .password)
        XCTAssertEqual(AskpassVerifier.classify("(allowance@\(alias)) Password:", user: "allowance", hosts: hosts), .password)
        XCTAssertEqual(AskpassVerifier.classify("ali@confirm.example.com's password: ", user: "ali", hosts: hosts), .password)
        XCTAssertEqual(AskpassVerifier.classify("Allow.Confirm@\(alias)'s password: ", user: "allow.confirm", hosts: hosts), .password)
        let refused = [
            "(allowance@\(alias)) Allow access? password:",
            "allow allowance@\(alias)'s password:",
            "confirm@\(alias)'s password: ",
            "allowance@confirm.other.example's password: ",
            "allowance@\(alias)x confirm's password: ",
            "allowance@\(alias)'s confirm password:",
            "allowance@\(alias) (yes/no/[fingerprint])? password:",
            "Are you sure you want to continue connecting (yes/no/[fingerprint])? ",
        ]
        for prompt in refused {
            XCTAssertNil(AskpassVerifier.classify(prompt, user: "allowance", hosts: hosts), prompt)
        }
        XCTAssertNil(AskpassVerifier.classify("allowance@\(alias)'s password: "), "beklenen kimlik verilmezse istemin tamamı aranır")
    }

    func testRequestParsingRejectsMalformedInput() {
        XCTAssertEqual(GGRequest.parse(Array("hazirla sunucu1".utf8)), .prepare(alias: "sunucu1"))
        XCTAssertNil(GGRequest.parse(Array("hazirla ../x".utf8)))
        XCTAssertNil(GGRequest.parse(Array("hazirla a b".utf8)))
        XCTAssertNil(GGRequest.parse(Array("askpass 1234 70".utf8)), "kısa numara")
        XCTAssertNil(GGRequest.parse(Array("askpass \(String(repeating: "a", count: 32)) 7".utf8)), "tek haneli onaltılık")
        XCTAssertEqual(GGRequest.parse(Array("askpass \(String(repeating: "a", count: 32)) 5061".utf8)),
                       .askpass(nonce: String(repeating: "a", count: 32), prompt: "Pa"))
        XCTAssertNil(GGRequest.parse(Array("sil her şeyi".utf8)))
    }

    func testCodeIdentityIsClosedWhenUnreadable() {
        XCTAssertFalse(GGSSHCodeIdentity.unavailable.isAvailable)
        XCTAssertFalse(GGSSHCodeIdentity(cdhashes: ["kisa", "zz" + String(repeating: "0", count: 38)]).isAvailable)
        // xctest sürecinin Info.plist'inde gg-ssh özeti yok: askpass kapalı kalır.
        XCTAssertFalse(GGSSHCodeIdentity.fromOwnSignature().isAvailable)
        XCTAssertTrue(TestBinaries.ggSSHIdentity.isAvailable)
    }

    // MARK: Sahte ssh ile şifre yolu

    private func startFake(storedPassword: String, expected: String? = nil) async throws -> SSHServer {
        fakeDirectory = try makeShortTempDirectory("ggfake")
        let fake = try FakeSSH.install(in: fakeDirectory, expectedPassword: expected ?? password)
        context = try SSHTestContext(sshPath: fake, openTimeout: 8)
        let server = context.service.add(context.passwordlessServer(), password: storedPassword)
        try await context.manager.start()
        addTeardownBlock { [fakeDirectory] in try? FileManager.default.removeItem(at: fakeDirectory!) }
        return server
    }

    private var ggEnvironment: [String: String] {
        ["PATH": "/usr/bin:/bin", "GG_SSH_DIR": context.base.path]
    }

    func testPasswordIsDeliveredOnlyToTheSpawnedSSHOnceAndNotToImpostors() async throws {
        let server = try await startFake(storedPassword: password)
        try Data().write(to: fakeDirectory.appendingPathComponent("bekle"))
        try Data().write(to: fakeDirectory.appendingPathComponent("ikinci"))

        // hazirla arka planda: ana bağlantı açılırken sahte ssh "devam" bekler.
        let prepare = Task.detached { [env = ggEnvironment] in runGGSSH(["hazirla", "sunucu1"], environment: env, timeout: 15) }
        var fakeIdentity: SSHProcessIdentity?
        let spawned = await eventually {
            fakeIdentity = await self.context.manager.liveChildIdentities().first { $0.path == "/bin/zsh" }
            return fakeIdentity != nil
        }
        XCTAssertTrue(spawned)
        let fake = try XCTUnwrap(fakeIdentity)

        // Saldırgan benzetimi: aynı hesaptaki süreç numarayı ele geçirip gerçek gg-ssh'i kendisi çalıştırır.
        // Saldırgan numarayı bir yolla öğrenmiş sayılır (macOS 27 başka sürecin ortamını göstermiyor; sahte ssh yazıyor).
        var leaked: String?
        _ = await eventually {
            leaked = FakeSSH.environment(in: self.fakeDirectory)["GG_ASKPASS_NONCE"]
            return leaked != nil
        }
        let nonce = try XCTUnwrap(leaked)
        var stolen = ggEnvironment
        stolen["GG_ASKPASS_NONCE"] = nonce
        let impostor = runGGSSH(["gguser@127.0.0.1's password: "], environment: stolen)
        XCTAssertEqual(impostor.status, 1, "ebeveyni uygulamanın ssh'ı olmayan istek reddedilir")
        XCTAssertEqual(impostor.stdout, "")
        let answersBefore = await context.manager.askpassAnswers
        XCTAssertEqual(answersBefore, 0)

        try Data().write(to: fakeDirectory.appendingPathComponent("devam"))
        let result = await prepare.value
        XCTAssertEqual(result.status, 0, result.stderr)
        let state = await context.manager.currentState(for: server.id)
        XCTAssertEqual(state, .open, "yanlış ebeveynin isteği hakkı yakmadı; asıl ssh şifreyi aldı")
        let second = try String(contentsOf: fakeDirectory.appendingPathComponent("ikinci-sonuc"), encoding: .utf8)
        XCTAssertEqual(second, "bos\n", "aynı numarayla ikinci istek reddedilir")
        let answers = await context.manager.askpassAnswers
        XCTAssertEqual(answers, 1)

        // Sızıntı: sahte ssh'ın argüman ve ortamında, dosyalarda ve ps çıktısında şifre yok.
        let environment = FakeSSH.environment(in: fakeDirectory)
        XCTAssertEqual(environment["SSH_ASKPASS"], TestBinaries.ggSSH)
        XCTAssertEqual(environment["SSH_ASKPASS_REQUIRE"], "force")
        // HOME, LOGNAME, PWD, OLDPWD, SHLVL zsh'ın kendi eklediği değişkenler.
        XCTAssertTrue(Set(environment.keys).isSubset(of: ["PATH", "LANG", "LC_ALL", "SSH_ASKPASS", "SSH_ASKPASS_REQUIRE",
                                                          "GG_ASKPASS_NONCE", "GG_SSH_DIR", "HOME", "LOGNAME", "SHLVL",
                                                          "PWD", "OLDPWD", "_"]),
                      "\(environment.keys.sorted())")
        XCTAssertFalse(environment.values.contains { $0.contains(password) })
        XCTAssertFalse(LeakScan.processContains(fake.pid, password))
        XCTAssertEqual(LeakScan.processArgumentsContaining(password), 0)
        XCTAssertEqual(LeakScan.filesContaining(password, under: context.root), 0)
        XCTAssertEqual(LeakScan.filesContaining(password, under: fakeDirectory), 0)
    }

    /// Kullanıcı adında ret sözcükleri geçse de (ör. "allow.confirm") şifre ssh'ın gerçek istemine verilir.
    func testUsernameContainingRefusedWordsStillGetsPassword() async throws {
        fakeDirectory = try makeShortTempDirectory("ggfake")
        let fake = try FakeSSH.install(in: fakeDirectory, expectedPassword: password)
        addTeardownBlock { [fakeDirectory] in try? FileManager.default.removeItem(at: fakeDirectory!) }
        context = try SSHTestContext(sshPath: fake, openTimeout: 8)
        var record = context.passwordlessServer()
        record.username = "allow.confirm"
        let server = context.service.add(record, password: password)
        try await context.manager.start()

        let result = runGGSSH(["hazirla", "sunucu1"], environment: ggEnvironment)
        XCTAssertEqual(result.status, 0, result.stderr)
        let state = await context.manager.currentState(for: server.id)
        XCTAssertEqual(state, .open)
        let answers = await context.manager.askpassAnswers
        XCTAssertEqual(answers, 1)
    }

    func testWrongPasswordIsNotRetriedUntilSecretChanges() async throws {
        let server = try await startFake(storedPassword: "yanlis-sifre")
        let first = runGGSSH(["hazirla", "sunucu1"], environment: ggEnvironment)
        XCTAssertEqual(first.status, 0, "kayıtlı ad: ayar (kapalı) yazıldı, ssh yedek girişe düşmez")
        let state = await context.manager.currentState(for: server.id)
        XCTAssertEqual(state, .failed(.wrongCredentials))
        let run = try String(contentsOfFile: context.configuration.layout.runFile(alias: "sunucu1"), encoding: .utf8)
        XCTAssertTrue(run.contains("kapali sunucu1 sifre"))
        XCTAssertEqual(FakeSSH.calls(in: fakeDirectory), 1)

        for _ in 0..<3 { _ = runGGSSH(["hazirla", "sunucu1"], environment: ggEnvironment) }
        XCTAssertEqual(FakeSSH.calls(in: fakeDirectory), 1, "yanlış şifre yeniden yollanmaz (hesap kilitlenmesin)")

        // Süre geçmesi yetmez; kayıt değişmeden (aynı kip, aynı bayraklar) yalnız sır değişince yeniden denenir.
        context.service.setSecrets(server.id) { $0.password = self.password }
        let fixed = runGGSSH(["hazirla", "sunucu1"], environment: ggEnvironment)
        XCTAssertEqual(fixed.status, 0)
        XCTAssertEqual(FakeSSH.calls(in: fakeDirectory), 2)
        let reopened = await context.manager.currentState(for: server.id)
        XCTAssertEqual(reopened, .open)
    }

    func testAskpassIsClosedWithoutExpectedCodeIdentity() async throws {
        fakeDirectory = try makeShortTempDirectory("ggfake")
        let fake = try FakeSSH.install(in: fakeDirectory, expectedPassword: password)
        addTeardownBlock { [fakeDirectory] in try? FileManager.default.removeItem(at: fakeDirectory!) }
        context = try SSHTestContext(codeIdentity: .unavailable, sshPath: fake, openTimeout: 8)
        let server = context.service.add(context.passwordlessServer(), password: password)
        try await context.manager.start()
        XCTAssertEqual(runGGSSH(["hazirla", "sunucu1"], environment: ggEnvironment).status, 0)
        let state = await context.manager.currentState(for: server.id)
        guard case .failed(.other) = state else { return XCTFail("beklenmeyen durum: \(state)") }
        let answers = await context.manager.askpassAnswers
        XCTAssertEqual(answers, 0)
        let run = try String(contentsOfFile: context.configuration.layout.runFile(alias: "sunucu1"), encoding: .utf8)
        XCTAssertTrue(run.contains("kapali sunucu1 aktarim"))
        XCTAssertEqual(FakeSSH.calls(in: fakeDirectory), 1)
        _ = runGGSSH(["hazirla", "sunucu1"], environment: ggEnvironment)
        XCTAssertEqual(FakeSSH.calls(in: fakeDirectory), 2, "şifre hiç verilmedi: engel yok, kilitlenme riski yok")
    }

    // MARK: Farklı özetli gg-ssh

    func testImpostorBinaryWithDifferentCDHashGetsNothing() async throws {
        let directory = try makeShortTempDirectory("ggimp")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let impostor = directory.appendingPathComponent("gg-ssh").path
        try FileManager.default.copyItem(atPath: TestBinaries.ggSSH, toPath: impostor)
        let sign = Shell.run("/usr/bin/codesign", ["--force", "--sign", "-", "--identifier", "com.example.sahte", impostor])
        XCTAssertEqual(sign.status, 0, sign.output)
        XCTAssertNotEqual(GGSSHCodeIdentity.cdhash(ofFileAt: impostor), GGSSHCodeIdentity.cdhash(ofFileAt: TestBinaries.ggSSH))

        // Askpass olarak sahte ikili, beklenen özet gerçek gg-ssh'inki. Sahte ssh askpass'i kendi çocuğu olarak çağırır.
        fakeDirectory = try makeShortTempDirectory("ggfake")
        let fake = try FakeSSH.install(in: fakeDirectory, expectedPassword: password)
        addTeardownBlock { [fakeDirectory] in try? FileManager.default.removeItem(at: fakeDirectory!) }
        context = try SSHTestContext(ggSSHPath: impostor, sshPath: fake, openTimeout: 8)
        let server = context.service.add(context.passwordlessServer(), password: password)
        try await context.manager.start()
        XCTAssertEqual(runGGSSH(["hazirla", "sunucu1"], environment: ggEnvironment).status, 0)
        let answers = await context.manager.askpassAnswers
        XCTAssertEqual(answers, 0, "şifre sahte ikiliye verilmedi")
        let state = await context.manager.currentState(for: server.id)
        guard case .failed(.other(let message)) = state else { return XCTFail("beklenmeyen durum: \(state)") }
        XCTAssertTrue(message.contains("aktarılamadı"), message)
        let run = try String(contentsOfFile: context.configuration.layout.runFile(alias: "sunucu1"), encoding: .utf8)
        XCTAssertTrue(run.contains("kapali sunucu1 aktarim"))
        XCTAssertEqual(LeakScan.filesContaining(password, under: fakeDirectory), 0)
    }
}
