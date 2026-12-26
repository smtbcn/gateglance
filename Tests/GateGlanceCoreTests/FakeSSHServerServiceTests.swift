import XCTest
@testable import GateGlanceCore

/// Onay penceresi taklidi: soruları kaydeder; `hold()` ile `release()` gelene kadar yanıtı bekletir.
final class ApprovalRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var answer: Bool
    private var holding = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var prompts: [String] = []

    init(answer: Bool = true) { self.answer = answer }

    func set(_ value: Bool) { locked { answer = value } }
    func hold() { locked { holding = true } }

    func release() {
        let resumed: [CheckedContinuation<Void, Never>] = locked {
            holding = false
            defer { waiting.removeAll() }
            return waiting
        }
        for continuation in resumed { continuation.resume() }
    }

    var asked: [String] { locked { prompts } }
    var pending: Int { locked { waiting.count } }

    func approve(_ prompt: String) async -> Bool {
        let wait = locked { () -> Bool in
            prompts.append(prompt)
            return holding
        }
        if wait {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let released = locked { () -> Bool in
                    guard holding else { return true }
                    waiting.append(continuation)
                    return false
                }
                if released { continuation.resume() }
            }
        }
        return locked { answer }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

/// Koşul sağlanana kadar kısa aralıkla yoklar.
private func eventually(timeout: TimeInterval = 5, _ condition: () async -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await condition()
}

final class FakeSSHServerServiceTests: XCTestCase {
    private let hostKey = FakeSSHServerService.sampleHostKey
    private var otherHostKey: String {
        let blob: [UInt8] = [0, 0, 0, 11] + Array("ssh-ed25519".utf8) + [0, 0, 0, 32] + (0..<32).map { UInt8(200 - $0) }
        return "ssh-ed25519 " + Data(blob).base64EncodedString()
    }

    /// Testteki ana kaydın kimliği: `base` her çağrıda aynı sunucunun bir hâlini verir.
    private let id = UUID()

    private func base(_ edit: (inout SSHServer) -> Void = { _ in }) -> SSHServer {
        var server = SSHServer(id: id, alias: "sunucu1", host: "sunucu1.example.com", username: "deneme", hostKeys: [])
        edit(&server)
        return server
    }

    private func service(
        _ server: SSHServer, password: String? = "kayitli-sifre-1", privateKey: String? = nil, approvals: ApprovalRecorder = ApprovalRecorder()
    ) throws -> FakeSSHServerService {
        let key = try privateKey.map { _ in Secret(try SSHTestKeys.pair("ed25519").privateKey) }
        return FakeSSHServerService(
            seed: [.init(server: server, password: password.map(Secret.init), privateKey: key)],
            approve: { await approvals.approve($0) }
        )
    }

    private func refusal(_ body: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line) async -> SSHServiceError? {
        do {
            try await body()
            XCTFail("reddedilmeliydi", file: file, line: line)
            return nil
        } catch let error as SSHServiceError {
            return error
        } catch {
            XCTFail("beklenmeyen hata: \(error)", file: file, line: line)
            return nil
        }
    }

    // MARK: Örnekler

    func testSampleRecords() async throws {
        let service = FakeSSHServerService()
        XCTAssertTrue(service.isSimulated)
        let entries = await service.servers()
        XCTAssertEqual(entries.map(\.server.alias), ["sunucu1", "sunucu2"])
        XCTAssertEqual(entries.map(\.server.host), ["sunucu1.example.com", "sunucu2.example.com"])
        XCTAssertEqual(entries[0].server.mode, .prompt)
        XCTAssertFalse(entries[0].canLogIn)
        XCTAssertEqual(entries[1].server.mode, .passwordless)
        XCTAssertTrue(entries[1].hasPassword)
        for entry in entries { XCTAssertEqual(SSHServerValidator.validate(entry.server), [:], entry.server.alias) }

        let secret = try await service.loginSecret(id: entries[1].id)
        XCTAssertNotNil(secret.password)
        let denied = await refusal { _ = try await service.loginSecret(id: entries[0].id) }
        XCTAssertEqual(denied, .accessDenied)
    }

    // MARK: Politika satırları (her alan ayrı)

    /// Kayıtlı sır korunurken hedefi belirleyen her alan onay ister; onay reddedilirse kayıt değişmez.
    func testEachDestinationFieldWithKeptSecretAsksApproval() async throws {
        let edits: [(String, (inout SSHServer) -> Void)] = [
            ("adres", { $0.host = "baska.example.com" }),
            ("port", { $0.port = 2222 }),
            ("kullanıcı", { $0.username = "baska" }),
            ("sunucu anahtarı (boştan doluya)", { [hostKey] in $0.hostKeys = [hostKey] }),
        ]
        for (name, edit) in edits {
            let original = base()
            let approvals = ApprovalRecorder(answer: false)
            let service = try service(original, approvals: approvals)
            var changed = original
            edit(&changed)

            let error = await refusal { try await service.saveServer(changed, credentials: SSHCredentialChanges()) }
            XCTAssertEqual(error, .authorizationRequired, name)
            XCTAssertEqual(approvals.asked.count, 1, name)
            let unchanged = await service.servers()
            XCTAssertEqual(unchanged.first?.server, original, "\(name): reddedilen kayıt yazılmamalı")

            approvals.set(true)
            try await service.saveServer(changed, credentials: SSHCredentialChanges())
            let saved = await service.servers()
            XCTAssertEqual(saved.first?.server, changed, name)
            XCTAssertTrue(saved.first?.hasPassword ?? false, name)
        }
    }

    /// Kayıtlı sırların hepsi değiştirilir ya da kaldırılırsa hedef değişikliği onay istemez.
    func testDestinationChangeWithoutKeptSecretDoesNotAsk() async throws {
        let cases: [(String, SSHCredentialChanges)] = [
            ("yeni şifre", SSHCredentialChanges(password: .set(Secret("yeni-sifre-2")))),
            ("şifre kaldırıldı", SSHCredentialChanges(password: .remove)),
        ]
        for (name, changes) in cases {
            let approvals = ApprovalRecorder(answer: false)
            let service = try service(base(), approvals: approvals)
            let changed = base { $0.host = "baska.example.com"; $0.port = 2200; $0.username = "baska"; $0.hostKeys = [hostKey] }
            try await service.saveServer(changed, credentials: changes)
            XCTAssertEqual(approvals.asked, [], name)
            let saved = await service.servers()
            XCTAssertEqual(saved.first?.server, changed, name)
        }
        // Sır hiç yoksa da sorulmaz.
        let approvals = ApprovalRecorder(answer: false)
        let empty = try service(base(), password: nil, approvals: approvals)
        try await empty.saveServer(base { $0.host = "baska.example.com" }, credentials: SSHCredentialChanges())
        XCTAssertEqual(approvals.asked, [])
    }

    /// Şifre değişse bile kayıtlı özel anahtar korunuyorsa hedef değişikliği onay ister.
    func testOneKeptSecretIsEnoughToAsk() async throws {
        let approvals = ApprovalRecorder(answer: false)
        let service = try service(base(), password: "kayitli-sifre-1", privateKey: "var", approvals: approvals)
        let error = await refusal {
            try await service.saveServer(base { $0.host = "baska.example.com" }, credentials: SSHCredentialChanges(password: .set(Secret("yeni-sifre"))))
        }
        XCTAssertEqual(error, .authorizationRequired)
        XCTAssertEqual(approvals.asked.count, 1)
    }

    /// Kayıtlı sunucu anahtarını değiştirmek ya da silmek, sırlar yenilense de onay ister.
    func testReplacingRegisteredHostKeyAlwaysAsks() async throws {
        let original = base { $0.hostKeys = [hostKey] }
        for (name, keys) in [("değiştirme", [otherHostKey]), ("silme", []), ("ekleme", [hostKey, otherHostKey])] {
            let approvals = ApprovalRecorder(answer: false)
            let service = try service(original, approvals: approvals)
            var changed = original
            changed.hostKeys = keys
            let error = await refusal {
                try await service.saveServer(changed, credentials: SSHCredentialChanges(password: .set(Secret("yeni-sifre"))))
            }
            XCTAssertEqual(error, .authorizationRequired, name)
            let stored = await service.servers()
            XCTAssertEqual(stored.first?.server.hostKeys, [hostKey], name)
        }
    }

    func testModeRows() async throws {
        let approvals = ApprovalRecorder(answer: false)
        let original = base { $0.hostKeys = [hostKey] }
        let service = try service(original, approvals: approvals)

        let error = await refusal { try await service.setMode(id: original.id, mode: .passwordless) }
        XCTAssertEqual(error, .authorizationRequired)
        var stored = await service.servers()
        XCTAssertEqual(stored.first?.server.mode, .prompt)
        XCTAssertEqual(approvals.asked.count, 1)

        approvals.set(true)
        try await service.setMode(id: original.id, mode: .passwordless)
        stored = await service.servers()
        XCTAssertEqual(stored.first?.server.mode, .passwordless)

        // Şifreli yapmak onay istemez.
        approvals.set(false)
        try await service.setMode(id: original.id, mode: .prompt)
        stored = await service.servers()
        XCTAssertEqual(stored.first?.server.mode, .prompt)
        XCTAssertEqual(approvals.asked.count, 2)
    }

    func testAccessRows() async throws {
        let approvals = ApprovalRecorder(answer: false)
        let original = base()
        let service = try service(original, approvals: approvals)

        // Kapatmak onay istemez.
        try await service.setAccess(id: original.id, enabled: false)
        var stored = await service.servers()
        XCTAssertEqual(stored.first?.server.accessEnabled, false)
        XCTAssertEqual(approvals.asked, [])

        let error = await refusal { try await service.setAccess(id: original.id, enabled: true) }
        XCTAssertEqual(error, .authorizationRequired)
        stored = await service.servers()
        XCTAssertEqual(stored.first?.server.accessEnabled, false)

        approvals.set(true)
        try await service.setAccess(id: original.id, enabled: true)
        stored = await service.servers()
        XCTAssertEqual(stored.first?.server.accessEnabled, true)
        XCTAssertEqual(approvals.asked.count, 2)
    }

    /// `saveServer` ile kip değiştirmek de aynı onaydan geçer; yeni şifre vermek bunu kaldırmaz.
    func testSaveServerCannotBypassModeApproval() async throws {
        let approvals = ApprovalRecorder(answer: false)
        let original = base { $0.hostKeys = [hostKey]; $0.accessEnabled = false }
        let service = try service(original, approvals: approvals)

        let passwordless = base { $0.hostKeys = [hostKey]; $0.accessEnabled = false; $0.mode = .passwordless }
        let modeError = await refusal { try await service.saveServer(passwordless, credentials: SSHCredentialChanges()) }
        XCTAssertEqual(modeError, .authorizationRequired)
        let withSecret = await refusal {
            try await service.saveServer(passwordless, credentials: SSHCredentialChanges(password: .set(Secret("yeni-sifre"))))
        }
        XCTAssertEqual(withSecret, .authorizationRequired)
        let stored = await service.servers()
        XCTAssertEqual(stored.first?.server, original)
        XCTAssertEqual(approvals.asked.count, 2)
    }

    /// Var olan kayıtta erişimi yalnız `setAccess` değiştirir: pencere açıkken menüden kapatılan erişim, eski değeri
    /// gönderen bir kayıtla yeniden açılmaz ve bunun için onay da sorulmaz; açıkken kaydetmek de kapatmaz.
    func testSaveServerKeepsStoredAccess() async throws {
        let approvals = ApprovalRecorder(answer: false)
        let original = base { $0.hostKeys = [hostKey]; $0.accessEnabled = false }
        let service = try service(original, approvals: approvals)

        let staleWindow = base { $0.hostKeys = [hostKey]; $0.accessEnabled = true; $0.alias = "yeni-ad" }
        try await service.saveServer(staleWindow, credentials: SSHCredentialChanges())
        var stored = await service.servers()
        XCTAssertEqual(stored.first?.server.alias, "yeni-ad")
        XCTAssertEqual(stored.first?.server.accessEnabled, false, "kayıt erişimi açmamalı")
        XCTAssertEqual(approvals.asked, [], "değişmeyen erişim için onay sorulmamalı")

        approvals.set(true)
        try await service.setAccess(id: id, enabled: true)
        try await service.saveServer(base { $0.hostKeys = [hostKey]; $0.accessEnabled = false; $0.alias = "ucuncu" }, credentials: SSHCredentialChanges())
        stored = await service.servers()
        XCTAssertEqual(stored.first?.server.alias, "ucuncu")
        XCTAssertEqual(stored.first?.server.accessEnabled, true, "kayıt erişimi kapatmamalı")
    }

    /// Yeni kayıtta verilen erişim değeri geçerlidir (açmak için önceki bir kapalı hâl yok, onay gerekmez).
    func testNewRecordUsesGivenAccess() async throws {
        let approvals = ApprovalRecorder(answer: false)
        let service = FakeSSHServerService(seed: [], approve: { await approvals.approve($0) })
        var closed = base { $0.accessEnabled = false }
        closed.id = UUID()
        closed.alias = "kapali"
        var open = base()
        open.id = UUID()
        open.alias = "acik"
        try await service.saveServer(closed, credentials: SSHCredentialChanges(password: .set(Secret("s"))))
        try await service.saveServer(open, credentials: SSHCredentialChanges(password: .set(Secret("s"))))
        let stored = await service.servers()
        XCTAssertEqual(stored.first { $0.server.alias == "kapali" }?.server.accessEnabled, false)
        XCTAssertEqual(stored.first { $0.server.alias == "acik" }?.server.accessEnabled, true)
        XCTAssertEqual(approvals.asked, [])
    }

    func testChangesOutsidePolicyDoNotAsk() async throws {
        let approvals = ApprovalRecorder(answer: false)
        let original = base { $0.hostKeys = [hostKey] }
        let service = try service(original, approvals: approvals)
        try await service.saveServer(original, credentials: SSHCredentialChanges())
        var renamed = original
        renamed.alias = "yeni-ad"
        renamed.vpnProfileID = UUID()
        try await service.saveServer(renamed, credentials: SSHCredentialChanges(password: .set(Secret("yeni-sifre"))))
        // Yeni kayıt da (Şifresiz ve erişimi açık olsa bile) onay istemez: sırrı veren zaten çağıran.
        let fresh = SSHServer(alias: "yeni", host: "yeni.example.com", username: "deneme", mode: .passwordless, hostKeys: [hostKey])
        try await service.saveServer(fresh, credentials: SSHCredentialChanges(password: .set(Secret("sifre"))))
        XCTAssertEqual(approvals.asked, [])
        let count = await service.servers().count
        XCTAssertEqual(count, 2)
    }

    // MARK: Kip kuralları

    func testPasswordlessNeedsSecret() async throws {
        let approvals = ApprovalRecorder()
        let original = base { $0.hostKeys = [hostKey] }
        let service = try service(original, password: nil, approvals: approvals)
        let error = await refusal { try await service.setMode(id: original.id, mode: .passwordless) }
        XCTAssertEqual(error, .secretMissing)
        XCTAssertEqual(approvals.asked, [], "reddedilecek istek için onay sorulmaz")

        // Şifresiz sunucunun tek sırrını kaldırmak da reddedilir.
        let passwordless = base { $0.hostKeys = [hostKey]; $0.mode = .passwordless }
        let other = try self.service(passwordless, approvals: approvals)
        let removeError = await refusal { try await other.saveServer(passwordless, credentials: SSHCredentialChanges(password: .remove)) }
        XCTAssertEqual(removeError, .secretMissing)
        let stillThere = await other.servers()
        XCTAssertTrue(stillThere.first?.hasPassword ?? false)
    }

    func testPasswordlessNeedsHostKey() async throws {
        let approvals = ApprovalRecorder()
        let original = base()
        let service = try service(original, approvals: approvals)
        let error = await refusal { try await service.setMode(id: original.id, mode: .passwordless) }
        guard case .invalid(let errors)? = error else { return XCTFail("\(String(describing: error))") }
        XCTAssertEqual(Array(errors.keys), [.hostKeys])
        XCTAssertEqual(approvals.asked, [])
    }

    func testAliasIsUniqueIgnoringCase() async throws {
        let service = FakeSSHServerService(seed: [.init(server: base())])
        let clash = SSHServer(alias: "SUNUCU1", host: "baska.example.com", username: "deneme")
        let error = await refusal { try await service.saveServer(clash, credentials: SSHCredentialChanges()) }
        XCTAssertEqual(error, .aliasInUse)
        // Kendi adının harf değişikliği çakışma sayılmaz.
        var own = base()
        own.alias = "Sunucu1"
        let original = await service.servers()[0].server
        own.id = original.id
        try await service.saveServer(own, credentials: SSHCredentialChanges())
        let names = await service.servers().map(\.server.alias)
        XCTAssertEqual(names, ["Sunucu1"])
    }

    func testPassphraseNeedsPrivateKey() async throws {
        let service = try service(base(), approvals: ApprovalRecorder())
        let error = await refusal {
            try await service.saveServer(self.base(), credentials: SSHCredentialChanges(passphrase: .set(Secret("parola"))))
        }
        guard case .invalid(let errors)? = error else { return XCTFail("\(String(describing: error))") }
        XCTAssertNotNil(errors[.passphrase])
    }

    func testInvalidInputIsRejectedBeforeApproval() async throws {
        let approvals = ApprovalRecorder()
        let service = try service(base(), approvals: approvals)
        let hostile = base { $0.host = "-oProxyCommand=x"; $0.username = "a b" }
        let error = await refusal {
            try await service.saveServer(hostile, credentials: SSHCredentialChanges(password: .set(Secret("a\nb"))))
        }
        guard case .invalid(let errors)? = error else { return XCTFail("\(String(describing: error))") }
        XCTAssertEqual(Set(errors.keys), [.host, .username, .password])
        XCTAssertEqual(approvals.asked, [])
    }

    func testUnknownIDs() async throws {
        let service = FakeSSHServerService(seed: [])
        let id = UUID()
        let delete = await refusal { try await service.deleteServer(id: id) }
        let mode = await refusal { try await service.setMode(id: id, mode: .prompt) }
        let access = await refusal { try await service.setAccess(id: id, enabled: false) }
        let login = await refusal { _ = try await service.loginSecret(id: id) }
        XCTAssertEqual([delete, mode, access, login], [.notFound, .notFound, .notFound, .notFound])
    }

    // MARK: Giriş sırrı

    func testLoginSecretRules() async throws {
        let ready = base { $0.hostKeys = [hostKey]; $0.mode = .passwordless }
        var accessOff = ready
        accessOff.id = UUID()
        accessOff.alias = "kapali"
        accessOff.accessEnabled = false
        var prompt = ready
        prompt.id = UUID()
        prompt.alias = "sifreli"
        prompt.mode = .prompt
        var noHostKey = ready
        noHostKey.id = UUID()
        noHostKey.alias = "anahtarsiz"
        noHostKey.hostKeys = []
        let service = FakeSSHServerService(seed: [
            .init(server: ready, password: Secret("dogru-sifre")),
            .init(server: accessOff, password: Secret("x")),
            .init(server: prompt, password: Secret("x")),
            .init(server: noHostKey, password: Secret("x")),
        ])
        let secret = try await service.loginSecret(id: ready.id)
        XCTAssertEqual(secret.password?.revealed(), "dogru-sifre")
        XCTAssertNil(secret.privateKey)
        for server in [accessOff, prompt, noHostKey] {
            let error = await refusal { _ = try await service.loginSecret(id: server.id) }
            XCTAssertEqual(error, .accessDenied, server.alias)
        }
    }

    // MARK: Onay metni ve yarış

    func testApprovalPromptShowsRegisteredAliasAndNewTarget() async throws {
        let approvals = ApprovalRecorder()
        let original = base()
        let service = try service(original, approvals: approvals)
        var changed = original
        changed.alias = "yaniltici-ad"
        changed.host = "yeni.example.com"
        changed.port = 2222
        changed.username = "kok"
        try await service.saveServer(changed, credentials: SSHCredentialChanges())
        let prompt = try XCTUnwrap(approvals.asked.first)
        XCTAssertTrue(prompt.contains("“sunucu1”"), prompt)
        XCTAssertTrue(prompt.contains("kok@yeni.example.com:2222"), prompt)
        XCTAssertFalse(prompt.contains("yaniltici-ad"), prompt)
        let own = await service.approvalPrompts()
        XCTAssertEqual(own, approvals.asked)
    }

    /// Onay beklenirken kayıt başka bir çağrıyla değişirse onay o değişikliği kapsamaz: yazılmaz.
    func testRecordChangedWhileApprovalPendingIsRejected() async throws {
        let approvals = ApprovalRecorder()
        let original = base()
        let service = try service(original, approvals: approvals)
        approvals.hold()
        let target = base { $0.host = "onaylanan.example.com" }
        let pending = Task { () -> SSHServiceError? in
            do {
                try await service.saveServer(target, credentials: SSHCredentialChanges())
                return nil
            } catch {
                return error as? SSHServiceError
            }
        }
        let waiting = await eventually { approvals.pending == 1 }
        XCTAssertTrue(waiting)
        // Beklerken hedef başka bir yere değişir (yeni şifreyle, onaysız).
        let meanwhile = base { $0.host = "arada.example.com" }
        try await service.saveServer(meanwhile, credentials: SSHCredentialChanges(password: .set(Secret("arada-sifre"))))
        approvals.release()
        let result = await pending.value
        XCTAssertEqual(result, .authorizationRequired)
        let stored = await service.servers()
        XCTAssertEqual(stored.first?.server.host, "arada.example.com")
    }

    /// Kayıt beklerken değişmezse onaydan sonra yazılır (bekletme düzeneği sonucu bozmaz).
    func testUnchangedRecordIsWrittenAfterApproval() async throws {
        let approvals = ApprovalRecorder()
        let original = base()
        let service = try service(original, approvals: approvals)
        approvals.hold()
        let target = base { $0.host = "onaylanan.example.com" }
        let pending = Task { try await service.saveServer(target, credentials: SSHCredentialChanges()) }
        let waiting = await eventually { approvals.pending == 1 }
        XCTAssertTrue(waiting)
        approvals.release()
        try await pending.value
        let stored = await service.servers()
        XCTAssertEqual(stored.first?.server.host, "onaylanan.example.com")
    }

    /// Erişimi açma onayı beklenirken sunucu silinirse yeniden yaratılmaz.
    func testDeletedWhileApprovalPendingIsNotResurrected() async throws {
        let approvals = ApprovalRecorder()
        let original = base { $0.accessEnabled = false }
        let service = try service(original, approvals: approvals)
        approvals.hold()
        let pending = Task { () -> SSHServiceError? in
            do {
                try await service.setAccess(id: original.id, enabled: true)
                return nil
            } catch {
                return error as? SSHServiceError
            }
        }
        let waiting = await eventually { approvals.pending == 1 }
        XCTAssertTrue(waiting)
        try await service.deleteServer(id: original.id)
        approvals.release()
        let result = await pending.value
        XCTAssertEqual(result, .notFound)
        let count = await service.servers().count
        XCTAssertEqual(count, 0)
    }

    // MARK: Sırlar görünmez

    func testSecretsDoNotAppearInDescriptionsOrJSON() throws {
        let password = "gorunmemeli-sifre-9921"
        let changes = SSHCredentialChanges(password: .set(Secret(password)), privateKey: .set(Secret(password)), passphrase: .set(Secret(password)))
        let login = SSHLoginSecret(password: Secret(password), privateKey: Secret(password), passphrase: Secret(password))
        var dumped = ""
        dump(changes, to: &dumped)
        dump(login, to: &dumped)
        let texts = [
            String(describing: changes), String(reflecting: changes), String(describing: login), String(reflecting: login),
            String(describing: SecretChange.set(Secret(password))), "\(changes)", dumped,
        ]
        for text in texts { XCTAssertFalse(text.contains(password), text) }

        let wire = try JSONEncoder().encode(WireCredentialChanges(changes))
        XCTAssertFalse(String(decoding: wire, as: UTF8.self).contains(password))
        XCTAssertEqual(try JSONDecoder().decode(WireCredentialChanges.self, from: wire), WireCredentialChanges(password: .set, privateKey: .set, passphrase: .set))
    }
}
