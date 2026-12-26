import XCTest
@testable import GateGlanceCore
@testable import GateGlanceHelperCore

/// `HelperService` SSH kuralları: onay yalnız yardımcıda (`AuthorizationGate`), ne zaman: `SSHServerChangePolicy`.
final class SSHHelperServiceTests: XCTestCase {
    var fixture: SSHHelperFixture!
    var gate: RecordingGate { fixture.gate }
    var service: HelperService { fixture.service }
    let password = "kayitli-sifre-5150"
    let form = Data(count: 32)
    let id = UUID()

    override func setUpWithError() throws { fixture = try SSHHelperFixture() }
    override func tearDown() async throws { await fixture?.shutdown() }

    private func base(_ edit: (inout SSHServer) -> Void = { _ in }) -> SSHServer {
        var server = sampleServer(id: id)
        edit(&server)
        return server
    }

    /// Kaydı onaysız kurar (yeni kayıt onay istemez) ve sayaçları sıfırdan başlatır.
    @discardableResult
    private func seed(_ server: SSHServer, password: String? = "kayitli-sifre-5150", privateKey: Bool = false) async throws -> SSHServer {
        let key = try privateKey ? Secret(SSHTestKeys.pair("ed25519").privateKey) : nil
        try await service.saveServer(server, credentials: SSHCredentialChanges(
            password: password.map { SecretChange.set(Secret($0)) } ?? .keep, privateKey: key.map { SecretChange.set($0) } ?? .keep
        ))
        XCTAssertEqual(gate.timesAsked, 0, "yeni kayıt onay istememeli")
        return server
    }

    private func stored() async throws -> SSHServerEntry? { try await service.servers().first { $0.id == id } }

    // MARK: Politika satırları

    /// Sır korunurken hedefi belirleyen her alan ayrı ayrı onay ister. Onaysız ve reddedilen onayda kasa yazılmaz.
    func testEachDestinationFieldWithKeptSecretAsksApproval() async throws {
        let edits: [(String, (inout SSHServer) -> Void)] = [
            ("adres", { $0.host = "baska.example.com" }),
            ("port", { $0.port = 2222 }),
            ("kullanıcı", { $0.username = "baska" }),
            ("sunucu anahtarı (boştan doluya)", { $0.hostKeys = [testHostKey()] }),
        ]
        for (name, edit) in edits {
            await fixture.shutdown()
            fixture = try SSHHelperFixture()
            let original = try await seed(base())
            var changed = original
            edit(&changed)
            let before = fixture.vaultBytes

            let noForm = await sshRefusal { try await self.service.saveServer(changed, credentials: SSHCredentialChanges(), authorization: nil) }
            XCTAssertEqual(noForm, .authorizationRequired, name)
            gate.set(false)
            let denied = await sshRefusal { try await self.service.saveServer(changed, credentials: SSHCredentialChanges(), authorization: self.form) }
            XCTAssertEqual(denied, .authorizationRequired, name)
            XCTAssertEqual(fixture.vaultBytes, before, "\(name): reddedilen istek kasayı yazmamalı")
            XCTAssertEqual(gate.timesAsked, 2, name)

            gate.set(true)
            try await service.saveServer(changed, credentials: SSHCredentialChanges(), authorization: form)
            let after = try await stored()
            XCTAssertEqual(after?.server, changed, name)
            XCTAssertEqual(after?.hasPassword, true, name)
        }
    }

    /// `keepsSecret`: yalnız `.keep` ile bırakılan kayıtlı sır sayılır.
    func testKeptSecretCalculation() async throws {
        try await seed(base(), privateKey: true)
        let moved = base { $0.host = "baska.example.com" }
        // Şifre değişti ama özel anahtar korunuyor: onay ister.
        let partly = await sshRefusal {
            try await self.service.saveServer(moved, credentials: SSHCredentialChanges(password: .set(Secret("yeni-sifre"))))
        }
        XCTAssertEqual(partly, .authorizationRequired)
        XCTAssertEqual(gate.timesAsked, 1)
        // İkisi de değişti ya da kaldırıldı: kayıtlı sır kalmadı, onay sorulmaz.
        try await service.saveServer(moved, credentials: SSHCredentialChanges(password: .set(Secret("yeni-sifre")), privateKey: .remove))
        XCTAssertEqual(gate.timesAsked, 1)
        let after = try await stored()
        XCTAssertEqual(after?.server.host, "baska.example.com")
        XCTAssertEqual(after?.hasPrivateKey, false)
    }

    func testRegisteredHostKeyChangeAlwaysAsks() async throws {
        try await seed(base { $0.hostKeys = [testHostKey(1)] }, password: nil)
        for keys in [[testHostKey(2)], [], [testHostKey(1), testHostKey(2)]] {
            let error = await sshRefusal {
                try await self.service.saveServer(self.base { $0.hostKeys = keys }, credentials: SSHCredentialChanges(password: .set(Secret("yeni"))))
            }
            XCTAssertEqual(error, .authorizationRequired, "\(keys.count)")
        }
        let after = try await stored()
        XCTAssertEqual(after?.server.hostKeys, [testHostKey(1)])
        XCTAssertEqual(after?.hasPassword, false)
    }

    func testMakingPasswordlessAndOpeningAccessAsk() async throws {
        try await seed(base { $0.hostKeys = [testHostKey()]; $0.accessEnabled = false })
        let mode = await sshRefusal { try await self.service.setMode(id: self.id, mode: .passwordless, authorization: nil) }
        let access = await sshRefusal { try await self.service.setAccess(id: self.id, enabled: true, authorization: nil) }
        XCTAssertEqual([mode, access], [.authorizationRequired, .authorizationRequired])
        XCTAssertEqual(gate.timesAsked, 2)

        try await service.setMode(id: id, mode: .passwordless, authorization: form)
        try await service.setAccess(id: id, enabled: true, authorization: form)
        let after = try await stored()
        XCTAssertEqual(after?.server.mode, .passwordless)
        XCTAssertEqual(after?.server.accessEnabled, true)
        XCTAssertEqual(gate.timesAsked, 4)
    }

    /// Erişimi kapatmak ve Şifreli yapmak onay istemez; kapı reddetse bile çalışır.
    func testClosingAccessAndMakingPromptDoNotAsk() async throws {
        try await seed(base { $0.hostKeys = [testHostKey()]; $0.mode = .passwordless })
        gate.set(false)
        try await service.setAccess(id: id, enabled: false, authorization: nil)
        try await service.setMode(id: id, mode: .prompt, authorization: nil)
        let after = try await stored()
        XCTAssertEqual(after?.server.accessEnabled, false)
        XCTAssertEqual(after?.server.mode, .prompt)
        XCTAssertEqual(gate.timesAsked, 0)
    }

    /// `saveServer` ile kipi değiştirmek de onaydan geçer; yeni sır vermek bunu kaldırmaz.
    func testSaveServerIsNoBackdoorForMode() async throws {
        let original = try await seed(base { $0.hostKeys = [testHostKey()]; $0.accessEnabled = false })
        let before = fixture.vaultBytes
        let passwordless = base { $0.hostKeys = [testHostKey()]; $0.accessEnabled = false; $0.mode = .passwordless }
        let openedAndPasswordless = base { $0.hostKeys = [testHostKey()]; $0.accessEnabled = true; $0.mode = .passwordless }
        for (name, target, changes) in [
            ("Şifresiz", passwordless, SSHCredentialChanges()),
            ("Şifresiz + yeni şifre", passwordless, SSHCredentialChanges(password: .set(Secret("yeni")))),
            ("Şifresiz + erişim", openedAndPasswordless, SSHCredentialChanges()),
        ] {
            let error = await sshRefusal { try await self.service.saveServer(target, credentials: changes, authorization: nil) }
            XCTAssertEqual(error, .authorizationRequired, name)
        }
        XCTAssertEqual(fixture.vaultBytes, before)
        let after = try await stored()
        XCTAssertEqual(after?.server, original)
    }

    /// Var olan kayıtta erişimi yalnız `setAccess` değiştirir: eski değeri gönderen kayıt erişimi açmaz (onay da sorulmaz),
    /// kapatmaz. Yardımcı kayıtlı değeri korur.
    func testSaveServerKeepsStoredAccess() async throws {
        try await seed(base { $0.hostKeys = [testHostKey()]; $0.accessEnabled = false })
        gate.set(false)
        try await service.saveServer(base { $0.hostKeys = [testHostKey()]; $0.accessEnabled = true; $0.alias = "yeni-ad" }, credentials: SSHCredentialChanges(), authorization: nil)
        var after = try await stored()
        XCTAssertEqual(after?.server.alias, "yeni-ad")
        XCTAssertEqual(after?.server.accessEnabled, false)
        // Sırlar kaldırılsa da erişim alanı kayıttan gelir.
        try await service.saveServer(base { $0.hostKeys = [testHostKey()]; $0.accessEnabled = true }, credentials: SSHCredentialChanges(password: .remove), authorization: nil)
        after = try await stored()
        XCTAssertEqual(after?.server.accessEnabled, false)
        XCTAssertEqual(after?.hasPassword, false)
        XCTAssertEqual(gate.timesAsked, 0)

        gate.set(true)
        try await service.setAccess(id: id, enabled: true, authorization: form)
        try await service.saveServer(base { $0.hostKeys = [testHostKey()]; $0.accessEnabled = false; $0.alias = "ucuncu" }, credentials: SSHCredentialChanges(), authorization: nil)
        after = try await stored()
        XCTAssertEqual(after?.server.alias, "ucuncu")
        XCTAssertEqual(after?.server.accessEnabled, true)
    }

    /// Yeni kayıtta verilen erişim değeri geçerlidir.
    func testNewRecordUsesGivenAccess() async throws {
        try await service.saveServer(base { $0.accessEnabled = false }, credentials: SSHCredentialChanges(password: .set(Secret("s"))), authorization: nil)
        let after = try await stored()
        XCTAssertEqual(after?.server.accessEnabled, false)
        XCTAssertEqual(gate.timesAsked, 0)
    }

    func testChangesOutsidePolicyDoNotAsk() async throws {
        try await seed(base { $0.hostKeys = [testHostKey()] })
        gate.set(false)
        try await service.saveServer(base { $0.hostKeys = [testHostKey()] }, credentials: SSHCredentialChanges())
        try await service.saveServer(base { $0.hostKeys = [testHostKey()]; $0.alias = "yeni-ad"; $0.vpnProfileID = UUID() }, credentials: SSHCredentialChanges())
        try await service.saveServer(base { $0.hostKeys = [testHostKey()]; $0.alias = "yeni-ad" }, credentials: SSHCredentialChanges(password: .set(Secret("yeni"))))
        // Sır kalmadan hedef değişir.
        try await service.saveServer(base { $0.host = "baska.example.com"; $0.hostKeys = [testHostKey()]; $0.alias = "yeni-ad" }, credentials: SSHCredentialChanges(password: .remove))
        XCTAssertEqual(gate.timesAsked, 0)
    }

    // MARK: Kip kuralları

    func testPasswordlessRequiresSecretAndHostKey() async throws {
        try await seed(base(), password: nil)
        let noKey = await sshRefusal { try await self.service.setMode(id: self.id, mode: .passwordless, authorization: self.form) }
        guard case .invalid(let errors)? = noKey else { return XCTFail("\(String(describing: noKey))") }
        XCTAssertEqual(Array(errors.keys), [.hostKeys])

        try await service.saveServer(base { $0.hostKeys = [testHostKey()] }, credentials: SSHCredentialChanges())
        let noSecret = await sshRefusal { try await self.service.setMode(id: self.id, mode: .passwordless, authorization: self.form) }
        XCTAssertEqual(noSecret, .secretMissing)
        XCTAssertEqual(gate.timesAsked, 0, "reddedilecek istek için onay sorulmaz")

        // Sırla birlikte Şifresiz yapılır (onayla).
        try await service.saveServer(
            base { $0.hostKeys = [testHostKey()]; $0.mode = .passwordless },
            credentials: SSHCredentialChanges(password: .set(Secret(password))), authorization: form
        )
        // Şifresiz sunucunun son sırrı kaldırılamaz.
        let remove = await sshRefusal {
            try await self.service.saveServer(self.base { $0.hostKeys = [testHostKey()]; $0.mode = .passwordless }, credentials: SSHCredentialChanges(password: .remove))
        }
        XCTAssertEqual(remove, .secretMissing)
    }

    func testAliasIsUniqueIgnoringCase() async throws {
        try await seed(base())
        let clash = sampleServer(alias: "SUNUCU1", host: "baska.example.com")
        let error = await sshRefusal { try await self.service.saveServer(clash, credentials: SSHCredentialChanges()) }
        XCTAssertEqual(error, .aliasInUse)
        try await service.saveServer(base { $0.alias = "Sunucu1" }, credentials: SSHCredentialChanges())
        let names = try await service.servers().map(\.server.alias)
        XCTAssertEqual(names, ["Sunucu1"])
    }

    func testInvalidServerIsRejectedWithoutCreatingVault() async throws {
        let hostile = sampleServer(alias: "../x", host: "-oProxyCommand=sh", username: "a\nb", hostKeys: ["ssh-ed25519 bozuk"])
        let error = await sshRefusal {
            try await self.service.saveServer(hostile, credentials: SSHCredentialChanges(password: .set(Secret("a\nb")), privateKey: .set(Secret("x"))))
        }
        guard case .invalid(let errors)? = error else { return XCTFail("\(String(describing: error))") }
        XCTAssertEqual(Set(errors.keys), [.alias, .host, .username, .hostKeys, .password, .privateKey])
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.root.paths.vaultFile.path))
    }

    // MARK: Giriş sırrı

    func testLoginSecretOnlyForPasswordlessOpenServerWithHostKey() async throws {
        let key = try SSHTestKeys.pair("ed25519").privateKey
        try await service.saveServer(
            base { $0.hostKeys = [testHostKey()]; $0.mode = .passwordless },
            credentials: SSHCredentialChanges(password: .set(Secret(password)), privateKey: .set(Secret(key)), passphrase: .set(Secret("parola")))
        )
        let secret = try await service.loginSecret(id: id)
        XCTAssertEqual(secret.password?.revealed(), password)
        XCTAssertEqual(secret.privateKey?.revealed(), key)
        XCTAssertEqual(secret.passphrase?.revealed(), "parola")

        try await service.setAccess(id: id, enabled: false)
        let closed = await sshRefusal { _ = try await self.service.loginSecret(id: self.id) }
        XCTAssertEqual(closed, .accessDenied)
        try await service.setAccess(id: id, enabled: true, authorization: form)
        try await service.setMode(id: id, mode: .prompt)
        let prompt = await sshRefusal { _ = try await self.service.loginSecret(id: self.id) }
        XCTAssertEqual(prompt, .accessDenied)

        // Sunucu anahtarı boş Şifresiz kayıt (kasaya elle yazılmış) da sır almaz.
        try fixture.vault.update { contents, _ in
            contents.servers[0].server.mode = .passwordless
            contents.servers[0].server.hostKeys = []
        }
        let noHostKey = await sshRefusal { _ = try await self.service.loginSecret(id: self.id) }
        XCTAssertEqual(noHostKey, .accessDenied)
        let unknown = await sshRefusal { _ = try await self.service.loginSecret(id: UUID()) }
        XCTAssertEqual(unknown, .notFound)
    }

    // MARK: Onay metni, kurulum eksikliği

    func testApprovalPromptShowsRegisteredAliasAndNewTarget() async throws {
        try await seed(base())
        try await service.saveServer(
            base { $0.alias = "yaniltici"; $0.host = "yeni.example.com"; $0.port = 2201; $0.username = "kok" },
            credentials: SSHCredentialChanges(), authorization: form
        )
        try await service.saveServer(base { $0.alias = "v6"; $0.host = "2001:db8::7" }, credentials: SSHCredentialChanges(), authorization: form)
        XCTAssertEqual(gate.timesAsked, 2)
        let first = gate.questions[0]
        XCTAssertEqual(first.right, HelperServiceNames.sensitiveRight)
        XCTAssertEqual(first.formSize, 32)
        XCTAssertTrue(first.prompt.contains("“sunucu1”"), first.prompt)
        XCTAssertTrue(first.prompt.contains("kok@yeni.example.com:2201"), first.prompt)
        XCTAssertFalse(first.prompt.contains("yaniltici"), first.prompt)
        XCTAssertTrue(gate.questions[1].prompt.contains("“yaniltici”"), "kayıtlı ad artık yeni ad")
        XCTAssertTrue(gate.questions[1].prompt.contains("deneme@[2001:db8::7]:22"), gate.questions[1].prompt)
        XCTAssertFalse(first.prompt.contains(password))
    }

    /// Hak tanımı eksikse onay gerektiren değişiklik yazılmaz.
    func testMissingRightDefinitionRefusesAndWritesNothing() async throws {
        try await seed(base { $0.hostKeys = [testHostKey()] })
        let before = fixture.vaultBytes
        gate.setSetupMissing(true)
        let error = await sshRefusal { try await self.service.setMode(id: self.id, mode: .passwordless, authorization: self.form) }
        XCTAssertEqual(error, .setupIncomplete)
        XCTAssertEqual(fixture.vaultBytes, before)
    }

    // MARK: Onay beklerken

    /// `body` onay kapısında askıdayken `meanwhile` çalışır, sonra onay verilir. `body`nin hatasını döndürür.
    private func whileApprovalPending(_ body: @escaping @Sendable () async throws -> Void, meanwhile: () async throws -> Void) async throws -> SSHServiceError? {
        gate.hold()
        let task = Task { () -> SSHServiceError? in
            do {
                try await body()
                return nil
            } catch {
                return (error as? SSHServiceError) ?? .helperUnavailable
            }
        }
        let gate = self.gate
        let waiting = await eventually(timeout: 5) { gate.pending == 1 }
        XCTAssertTrue(waiting, "istek onay kapısında beklemeliydi")
        try await meanwhile()
        gate.release()
        return await task.value
    }

    /// Onay A → hedef için alındı; beklerken kayıt başka hedefe değişti: onay onu kapsamaz, yazılmaz.
    func testApprovalDoesNotCoverRecordChangedWhileWaiting() async throws {
        try await seed(base())
        let service = self.service
        let approved = base { $0.host = "onaylanan.example.com" }
        let form = self.form
        let error = try await whileApprovalPending({
            try await service.saveServer(approved, credentials: SSHCredentialChanges(), authorization: form)
        }, meanwhile: {
            // Yeni şifreyle hedef değişir: kayıtlı sır kalmadığı için onaysız yazılır.
            try await service.saveServer(self.base { $0.host = "arada.example.com" }, credentials: SSHCredentialChanges(password: .set(Secret("arada"))))
        })
        XCTAssertEqual(error, .authorizationRequired)
        let after = try await stored()
        XCTAssertEqual(after?.server.host, "arada.example.com")
        XCTAssertEqual(gate.timesAsked, 1)
    }

    /// Erişimi açma onayı beklenirken sunucu Şifresiz yapılıp anahtarı değiştirilse (başka bir onaylı istekle) bile
    /// ilk onay yeni kaydı kapsamaz.
    func testAccessApprovalIsBoundToTheRecordItWasAskedFor() async throws {
        try await seed(base { $0.hostKeys = [testHostKey(1)]; $0.accessEnabled = false })
        let service = self.service
        let id = self.id
        let form = self.form
        let error = try await whileApprovalPending({
            try await service.setAccess(id: id, enabled: true, authorization: form)
        }, meanwhile: {
            // Kapı yalnız bir soruyu askıda tutar; bu istek doğrudan onaylanır.
            try await service.saveServer(self.base { $0.hostKeys = [testHostKey(2)]; $0.accessEnabled = false }, credentials: SSHCredentialChanges(), authorization: form)
        })
        XCTAssertEqual(error, .authorizationRequired)
        let after = try await stored()
        XCTAssertEqual(after?.server.accessEnabled, false)
        XCTAssertEqual(after?.server.hostKeys, [testHostKey(2)])
    }

    /// Kayıt beklerken değişmezse onaydan sonra yazılır (askıya alma düzeneği sonucu bozmaz).
    func testUnchangedRecordIsWrittenAfterApproval() async throws {
        try await seed(base())
        let service = self.service
        let approved = base { $0.host = "onaylanan.example.com" }
        let form = self.form
        let error = try await whileApprovalPending({
            try await service.saveServer(approved, credentials: SSHCredentialChanges(), authorization: form)
        }, meanwhile: {})
        XCTAssertNil(error)
        let after = try await stored()
        XCTAssertEqual(after?.server.host, "onaylanan.example.com")
    }

    /// Beklerken kayıt değişti ama yeni hâl artık onay istemiyor (ör. kip zaten Şifresiz yapıldı): yazılır.
    func testChangeThatNoLongerNeedsApprovalIsWritten() async throws {
        try await seed(base { $0.hostKeys = [testHostKey()] })
        let service = self.service
        let id = self.id
        let form = self.form
        let renamed = base { $0.hostKeys = [testHostKey()]; $0.mode = .passwordless; $0.alias = "yeni-ad" }
        let error = try await whileApprovalPending({
            try await service.saveServer(renamed, credentials: SSHCredentialChanges(), authorization: form)
        }, meanwhile: {
            try await service.setMode(id: id, mode: .passwordless, authorization: form)
        })
        XCTAssertNil(error)
        let after = try await stored()
        XCTAssertEqual(after?.server.alias, "yeni-ad")
    }

    /// Onay beklerken silinen sunucu yeniden yaratılmaz.
    func testDeletedWhileWaitingIsNotResurrected() async throws {
        try await seed(base { $0.accessEnabled = false })
        let service = self.service
        let id = self.id
        let form = self.form
        let error = try await whileApprovalPending({
            try await service.setAccess(id: id, enabled: true, authorization: form)
        }, meanwhile: {
            try await service.deleteServer(id: id)
        })
        XCTAssertEqual(error, .notFound)
        let count = try await service.servers().count
        XCTAssertEqual(count, 0)
    }

    /// Düzenleme onayı beklenirken silinen sunucu `saveServer` ile de yeniden yaratılmaz.
    func testDeletedWhileEditApprovalPendingIsNotResurrected() async throws {
        try await seed(base())
        let service = self.service
        let id = self.id
        let form = self.form
        let moved = base { $0.host = "onaylanan.example.com" }
        let error = try await whileApprovalPending({
            try await service.saveServer(moved, credentials: SSHCredentialChanges(), authorization: form)
        }, meanwhile: {
            try await service.deleteServer(id: id)
        })
        XCTAssertEqual(error, .notFound)
        let count = try await service.servers().count
        XCTAssertEqual(count, 0)
    }

    /// Onay beklerken başka bir kayıt aynı kısa adı aldıysa yazılmaz.
    func testAliasTakenWhileWaitingIsRejected() async throws {
        try await seed(base { $0.hostKeys = [testHostKey()] })
        let service = self.service
        let form = self.form
        let target = base { $0.hostKeys = [testHostKey()]; $0.mode = .passwordless; $0.alias = "hedef" }
        let error = try await whileApprovalPending({
            try await service.saveServer(target, credentials: SSHCredentialChanges(), authorization: form)
        }, meanwhile: {
            try await service.saveServer(sampleServer(alias: "HEDEF", host: "baska.example.com"), credentials: SSHCredentialChanges())
        })
        XCTAssertEqual(error, .aliasInUse)
    }
}
