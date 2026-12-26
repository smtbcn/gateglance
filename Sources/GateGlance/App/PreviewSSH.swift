import Foundation
import GateGlanceCore

// Deneme kipi ve anlık görüntüler için yerel taklitler. Hiçbir süreç başlatmaz, ağa ve dosyaya dokunmaz, `~/.ssh` okumaz.
// Gerçek hizmetler `AppDelegate.makeSSHServices` içinde takılır.

/// Örnek veri: `sunucu1` (Şifresiz, bağlı) ve `sunucu2` (Şifreli). Adresler örnek alan adlarıdır.
enum PreviewSSHSamples {
    // Geçici olarak üretilmiş açık anahtarlar; özel karşılıkları yoktur.
    static let ed25519 = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICZdTohRRip8NetbGAAZBQFLygoLZTQLsKkWY2LPqqbd"
    static let rsa = "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQDF1ehL0x1NBGI+gsSKGzVfwD2rcXNTijvDppO7bhgW2mcFx+/35kPUGvpkiZqesrQdXgHcL5wAbQP9pqZaw0rGyWjM8vSC48HMHjdeqEQsA5r2WZm1Kq8I7n6wGki/F9ihiiHk/lZBwWHCaET9p9v74gNKzd0AwHAcQya/JdDtqMfMfsqqSKj39knA6K3ePUzQtUdE8uAqP/h80eGgTm4lh+KEytZiCiES0RI/r3hTTM9N2VkAmO/VDWUNP6dztO82GKKANaNTDG3BbYwTLVmHEJTjafX6nA1+mFjqU3Fn2Yx2XjEy9cYFNF1Sc5MyQF4cTPSOjkGKR0eBVQKbN/Q9"
    /// `sunucu2` için kayıtlı olan, sunucunun şimdi göstermediği anahtar: düzenlemede "Anahtarı al" değişimi gösterir.
    static let staleEd25519 = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBhYlG1l0tQeUq3kZf9m3x0o8nV2cH7sPqRjD4tWuAeK"

    static var scannedKeys: [SSHHostKey] {
        [ed25519, rsa].map { SSHHostKey(line: $0, fingerprint: SSHHostKeyFormat.fingerprint($0) ?? "SHA256:?") }
    }

    static func entries() -> [SSHServerEntry] {
        [
            SSHServerEntry(
                server: SSHServer(alias: "sunucu1", host: "sunucu1.example.com", username: "deneme", mode: .passwordless, hostKeys: [ed25519, rsa]),
                hasPassword: true, hasPrivateKey: false, hasPassphrase: false
            ),
            SSHServerEntry(
                server: SSHServer(alias: "sunucu2", host: "sunucu2.example.com", username: "deneme", mode: .prompt, hostKeys: [staleEd25519]),
                hasPassword: false, hasPrivateKey: false, hasPassphrase: false
            ),
        ]
    }
}

/// Bellekte çalışan sunucu kayıtları. Doğrulama kaba bir taklittir; gerçek kurallar yardımcıdadır.
actor PreviewSSHServerService: SSHServerService {
    nonisolated let isSimulated = true

    private var stored: [SSHServerEntry]

    init(seed: [SSHServerEntry] = []) {
        stored = seed
    }

    func servers() async throws -> [SSHServerEntry] { stored }

    func saveServer(_ server: SSHServer, credentials: SSHCredentialChanges) async throws {
        var errors: [SSHField: String] = [:]
        if server.alias.isEmpty { errors[.alias] = "Kısa ad boş olamaz." }
        if server.host.isEmpty { errors[.host] = "Adres boş olamaz." }
        if server.username.isEmpty { errors[.username] = "Kullanıcı adı boş olamaz." }
        guard errors.isEmpty else { throw SSHServiceError.invalid(errors) }
        if stored.contains(where: { $0.server.alias == server.alias && $0.id != server.id }) { throw SSHServiceError.aliasInUse }

        let index = stored.firstIndex { $0.id == server.id }
        var entry = index.map { stored[$0] } ?? SSHServerEntry(server: server, hasPassword: false, hasPrivateKey: false, hasPassphrase: false)
        entry.server = server
        entry.hasPassword = Self.apply(credentials.password, to: entry.hasPassword)
        entry.hasPrivateKey = Self.apply(credentials.privateKey, to: entry.hasPrivateKey)
        entry.hasPassphrase = Self.apply(credentials.passphrase, to: entry.hasPassphrase)
        if server.mode == .passwordless, !entry.canLogIn { throw SSHServiceError.secretMissing }
        if let index { stored[index] = entry } else { stored.append(entry) }
    }

    private static func apply(_ change: SecretChange, to current: Bool) -> Bool {
        switch change {
        case .keep: return current
        case .set: return true
        case .remove: return false
        }
    }

    func deleteServer(id: UUID) async throws {
        guard stored.contains(where: { $0.id == id }) else { throw SSHServiceError.notFound }
        stored.removeAll { $0.id == id }
    }

    func setMode(id: UUID, mode: SSHMode) async throws {
        guard let index = stored.firstIndex(where: { $0.id == id }) else { throw SSHServiceError.notFound }
        if mode == .passwordless, !stored[index].canLogIn { throw SSHServiceError.secretMissing }
        stored[index].server.mode = mode
    }

    func setAccess(id: UUID, enabled: Bool) async throws {
        guard let index = stored.firstIndex(where: { $0.id == id }) else { throw SSHServiceError.notFound }
        stored[index].server.accessEnabled = enabled
    }

    /// Sır vermez: gerçek hizmet dışında kimse sırrı görmez.
    func loginSecret(id: UUID) async throws -> SSHLoginSecret { throw SSHServiceError.accessDenied }
}

/// Bağlantı kurmayan oturum katmanı: Şifresiz ve erişimi açık sunucuları "bağlı" gösterir, bağlayıcıyı bellekte tutar.
actor PreviewSSHSessionService: SSHSessionService {
    private var connector: SSHConnectorStatus
    private var states: [UUID: SSHSessionState] = [:]
    private var continuations: [UUID: AsyncStream<[UUID: SSHSessionState]>.Continuation] = [:]
    private let keys: [SSHHostKey]
    private let delay: Duration
    /// Durum sorgusunun yanıt süresi. Çok uzun verilirse durum "denetleniyor" kalır (anlık görüntü için).
    private let statusDelay: Duration?

    init(
        connector: SSHConnectorStatus = .notInstalled, keys: [SSHHostKey] = PreviewSSHSamples.scannedKeys,
        delay: Duration = .milliseconds(400), statusDelay: Duration? = nil
    ) {
        self.connector = connector
        self.keys = keys
        self.delay = delay
        self.statusDelay = statusDelay
    }

    func start() async throws {}

    func stop() async {
        for continuation in continuations.values { continuation.finish() }
        continuations = [:]
    }

    func serversChanged(_ entries: [SSHServerEntry]) async {
        var next: [UUID: SSHSessionState] = [:]
        for entry in entries where entry.server.mode == .passwordless && entry.server.accessEnabled && entry.canLogIn && !entry.server.hostKeys.isEmpty {
            next[entry.id] = .open
        }
        guard next != states else { return }
        states = next
        for continuation in continuations.values { continuation.yield(next) }
    }

    func close(id: UUID) async {
        guard states[id] != nil else { return }
        states[id] = .closed
        for continuation in continuations.values { continuation.yield(states) }
    }

    func scanHostKeys(host: String, port: Int) async throws -> [SSHHostKey] {
        try await Task.sleep(for: delay)
        return keys
    }

    func stateUpdates() async -> AsyncStream<[UUID: SSHSessionState]> {
        let (stream, continuation) = AsyncStream.makeStream(of: [UUID: SSHSessionState].self)
        let token = UUID()
        continuations[token] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeContinuation(token) }
        }
        continuation.yield(states)
        return stream
    }

    private func removeContinuation(_ token: UUID) {
        continuations[token] = nil
    }

    func connectorStatus() async -> SSHConnectorStatus {
        if let statusDelay { try? await Task.sleep(for: statusDelay) }
        return connector
    }

    func installConnector() async throws {
        try await Task.sleep(for: delay)
        connector = .installed
    }

    func removeConnector() async throws {
        try await Task.sleep(for: delay)
        connector = .notInstalled
    }
}

/// Sürüm tanıtmanın sahtesi: bekler, sonra başarılı olur ya da verilen hatayı fırlatır.
struct PreviewHelperRegistrar: HelperRegistering {
    var failure: VPNServiceError?

    func register() async throws {
        try await Task.sleep(for: .milliseconds(500))
        if let failure { throw failure }
    }
}
