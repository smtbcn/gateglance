import Foundation

/// Bellekte çalışan sahte sunucu hizmeti: yardımcı kurulu değilken ve testlerde kullanılır. Diske yazmaz, ağa
/// dokunmaz. Doğrulama ve onay kuralları yardımcıyla aynıdır (`SSHServerRules`); onay penceresinin sonucu
/// `approve` ile verilir (varsayılan kabul).
public actor FakeSSHServerService: SSHServerService {
    /// Onay penceresi taklidi: pencere metnini alır, kullanıcının kararını döndürür.
    public typealias Approver = @Sendable (_ prompt: String) async -> Bool

    /// Başlangıç kaydı. Doğrulamadan geçmez; testler kurala aykırı kayıtları da bununla kurabilir.
    public struct Seed: Sendable {
        public var server: SSHServer
        public var password: Secret?
        public var privateKey: Secret?
        public var passphrase: Secret?

        public init(server: SSHServer, password: Secret? = nil, privateKey: Secret? = nil, passphrase: Secret? = nil) {
            self.server = server
            self.password = password
            self.privateKey = privateKey
            self.passphrase = passphrase
        }
    }

    public nonisolated let isSimulated = true

    private struct Record {
        var server: SSHServer
        var password: Secret?
        var privateKey: Secret?
        var passphrase: Secret?
        /// Her yazmada artar: onay beklerken kaydın değişip değişmediği buna bakılarak anlaşılır.
        var revision: Int

        var presence: SSHSecretPresence {
            SSHSecretPresence(password: password != nil, privateKey: privateKey != nil, passphrase: passphrase != nil)
        }

        var entry: SSHServerEntry {
            SSHServerEntry(server: server, hasPassword: password != nil, hasPrivateKey: privateKey != nil, hasPassphrase: passphrase != nil)
        }
    }

    private var records: [Record]
    private var revision = 0
    private let approve: Approver
    private var asked: [String] = []

    public init(seed: [Seed] = FakeSSHServerService.samples, approve: @escaping Approver = { _ in true }) {
        self.approve = approve
        records = seed.enumerated().map { index, item in
            Record(server: item.server, password: item.password, privateKey: item.privateKey, passphrase: item.passphrase, revision: index)
        }
        revision = seed.count
    }

    // MARK: Örnek kayıtlar

    /// `sunucu1` Şifreli, `sunucu2` Şifresiz (örnek şifre ve sunucu anahtarıyla). Kimlikler sabittir.
    public static var samples: [Seed] {
        [
            Seed(server: SSHServer(
                id: UUID(uuidString: "5E2A0001-0000-4000-8000-000000000001")!, alias: "sunucu1",
                host: "sunucu1.example.com", username: "deneme", mode: .prompt
            )),
            Seed(server: SSHServer(
                id: UUID(uuidString: "5E2A0001-0000-4000-8000-000000000002")!, alias: "sunucu2",
                host: "sunucu2.example.com", username: "deneme", mode: .passwordless, hostKeys: [sampleHostKey]
            ), password: Secret("ornek-sifre")),
        ]
    }

    /// Yapıca geçerli ama hiçbir sunucuya ait olmayan ed25519 sunucu anahtarı satırı.
    public static var sampleHostKey: String {
        func field(_ bytes: [UInt8]) -> [UInt8] {
            let count = UInt32(bytes.count)
            return [UInt8(count >> 24), UInt8((count >> 16) & 0xFF), UInt8((count >> 8) & 0xFF), UInt8(count & 0xFF)] + bytes
        }
        let blob = field(Array("ssh-ed25519".utf8)) + field((1...32).map { UInt8($0) })
        return "ssh-ed25519 " + Data(blob).base64EncodedString()
    }

    // MARK: Test yardımcıları

    /// Şimdiye kadar sorulan onay metinleri.
    public func approvalPrompts() -> [String] { asked }

    // MARK: SSHServerService

    public func servers() -> [SSHServerEntry] {
        records.map(\.entry)
    }

    public func saveServer(_ server: SSHServer, credentials: SSHCredentialChanges) async throws {
        // Erişimi yalnız `setAccess` değiştirir; var olan kayıtta kayıtlı değer korunur.
        try await write(id: server.id, changes: credentials) { current in
            SSHServerRules.applyingStoredAccess(server, stored: current)
        }
    }

    public func deleteServer(id: UUID) throws {
        guard let index = records.firstIndex(where: { $0.server.id == id }) else { throw SSHServiceError.notFound }
        records.remove(at: index)
    }

    public func setMode(id: UUID, mode: SSHMode) async throws {
        try await write(id: id, changes: SSHCredentialChanges()) { current in
            guard var updated = current else { return nil }
            updated.mode = mode
            return updated
        }
    }

    public func setAccess(id: UUID, enabled: Bool) async throws {
        try await write(id: id, changes: SSHCredentialChanges()) { current in
            guard var updated = current else { return nil }
            updated.accessEnabled = enabled
            return updated
        }
    }

    public func loginSecret(id: UUID) throws -> SSHLoginSecret {
        guard let record = records.first(where: { $0.server.id == id }) else { throw SSHServiceError.notFound }
        guard SSHServerRules.allowsLoginSecret(record.server) else { throw SSHServiceError.accessDenied }
        let errors = SSHServerValidator.validate(record.server)
        guard errors.isEmpty else { throw SSHServiceError.invalid(errors) }
        guard record.presence.canLogIn else { throw SSHServiceError.secretMissing }
        return SSHLoginSecret(password: record.password, privateKey: record.privateKey, passphrase: record.passphrase)
    }

    // MARK: İç

    /// `build` kayıtlı sunucudan yeni hâli üretir (yeni kayıtta nil alır; nil dönerse
    /// kayıt bulunamadı sayılır). Onay beklenirken kayıt değişirse
    /// yeni hâl güncel kayıttan yeniden üretilir ve denetimler yinelenir; onay gerekiyorsa yalnız onay sorulan
    /// sürüm için geçerlidir.
    private func write(
        id: UUID, changes: SSHCredentialChanges, build: (SSHServer?) -> SSHServer?
    ) async throws {
        let before = records.first { $0.server.id == id }
        guard let target = build(before?.server) else { throw SSHServiceError.notFound }
        try SSHServerRules.check(target, changes: changes, stored: before.map { ($0.server, $0.presence) }, others: records.map(\.server))

        var approvedRevision: Int?
        if let before, SSHServerRules.requiresApproval(target, changes: changes, stored: (before.server, before.presence)) {
            let keeps = SSHServerRules.keepsSecret(stored: before.presence, changes: changes)
            let prompt = SSHServerRules.approvalPrompt(existing: before.server, new: target, keepsSecret: keeps)
            asked.append(prompt)
            guard await approve(prompt) else { throw SSHServiceError.authorizationRequired }
            approvedRevision = before.revision
        }

        let index = records.firstIndex { $0.server.id == id }
        let current = index.map { records[$0] }
        if before != nil, current == nil { throw SSHServiceError.notFound }
        guard let final = build(current?.server) else { throw SSHServiceError.notFound }
        try SSHServerRules.check(final, changes: changes, stored: current.map { ($0.server, $0.presence) }, others: records.map(\.server))
        if let current, SSHServerRules.requiresApproval(final, changes: changes, stored: (current.server, current.presence)) {
            guard approvedRevision == current.revision else { throw SSHServiceError.authorizationRequired }
        }

        func apply(_ change: SecretChange, _ old: Secret?) -> Secret? {
            switch change {
            case .keep: return old
            case .set(let secret): return secret
            case .remove: return nil
            }
        }
        revision += 1
        let record = Record(
            server: final,
            password: apply(changes.password, current?.password),
            privateKey: apply(changes.privateKey, current?.privateKey),
            passphrase: apply(changes.passphrase, current?.passphrase),
            revision: revision
        )
        if let index { records[index] = record } else { records.append(record) }
    }
}
