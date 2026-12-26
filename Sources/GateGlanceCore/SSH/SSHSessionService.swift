import Foundation

/// Şifresiz sunucunun ana bağlantısının durumu.
public enum SSHSessionState: Equatable, Sendable {
    case closed
    case opening
    case open
    case failed(SSHSessionFailure)
}

public enum SSHSessionFailure: Equatable, Sendable {
    case unreachable
    case wrongCredentials
    case hostKeyChanged
    case hostKeyMissing
    case serverRefused
    case other(String)

    public var message: String {
        switch self {
        case .unreachable: return "Sunucuya ulaşılamadı. VPN açık mı?"
        case .wrongCredentials: return "Kullanıcı adı, şifre ya da anahtar kabul edilmedi."
        case .hostKeyChanged: return "Sunucu anahtarı değişti; bağlantı durduruldu."
        case .hostKeyMissing: return "Sunucu anahtarı henüz onaylanmadı."
        case .serverRefused: return "Sunucu bağlantıyı kapattı."
        case .other(let text): return text
        }
    }
}

/// `ssh-keyscan` sonucu: onay penceresinde gösterilir.
public struct SSHHostKey: Equatable, Sendable, Identifiable {
    /// "ssh-ed25519 AAAA..."
    public var line: String
    /// "SHA256:..."
    public var fingerprint: String
    public var id: String { line }
    public var type: String { String(line.prefix { $0 != " " }) }

    public init(line: String, fingerprint: String) {
        self.line = line
        self.fingerprint = fingerprint
    }
}

/// Ana bağlantıları, `gg-ssh` soketini ve `~/.ssh/config` bağlayıcısını yöneten uygulama tarafı.
public protocol SSHSessionService: Sendable {
    func start() async throws
    func stop() async
    /// Sunucu listesi değişince çağrılır; kapanan, silinen ya da kipi değişen sunucunun açık bağlantısı kesilir.
    func serversChanged(_ entries: [SSHServerEntry]) async
    func close(id: UUID) async
    /// "Bağlantıyı dene": Şifresiz sunucunun ana bağlantısını açtırır (sunucuda komut çalıştırılmaz) ve sonucu döndürür.
    func open(id: UUID) async -> SSHSessionState
    /// Sunucuya bağlanıp anahtarlarını okur; kaydetmez.
    func scanHostKeys(host: String, port: Int) async throws -> [SSHHostKey]
    func stateUpdates() async -> AsyncStream<[UUID: SSHSessionState]>
    /// Sunucuların açık oturum sayısı ve programları (yalnız yerelde ölçülebilenler; ölçülemeyen sunucu listede olmaz).
    /// Bilgi amaçlıdır, hiçbir erişim kararında kullanılmaz.
    func usage() async -> [UUID: ServerUsage]
    /// Sunucuya girildi ve giriş engellendi kayıtları. Ölçüm yoksa akış hiçbir şey üretmez.
    func activityEvents() async -> AsyncStream<ActivityEvent>

    func connectorStatus() async -> SSHConnectorStatus
    func installConnector() async throws
    func removeConnector() async throws
}

extension SSHSessionService {
    public func usage() async -> [UUID: ServerUsage] { [:] }

    public func activityEvents() async -> AsyncStream<ActivityEvent> {
        AsyncStream { $0.finish() }
    }
}

/// `~/.ssh/config` içindeki GateGlance bloğunun durumu.
public enum SSHConnectorStatus: Equatable, Sendable {
    case notInstalled
    case installed
    /// Blok var ama elle değiştirilmiş, eksik ya da uygulama yolu eski.
    case damaged
    /// Blok sağlam ama dosyanın başında değil: ilk okunmadığı için kullanıcının ayarları onu ezebilir.
    case notAtStart
    case unreadable
    /// Bu Mac'teki `ssh` bağlayıcıyı desteklemiyor (OpenSSH 9.9'dan eski ya da sürümü okunamadı). Neden Türkçe.
    case unsupported(String)
}
