import Foundation

public enum SSHServiceError: Error, Equatable, Sendable {
    case invalid([SSHField: String])
    case notFound
    /// Kısa ad başka bir sunucuda kullanılıyor.
    case aliasInUse
    /// Şifresiz kip için şifre ya da özel anahtar kayıtlı değil.
    case secretMissing
    /// Sunucu Şifreli kipte ya da erişimi kapalı: sır verilmez.
    case accessDenied
    case authorizationRequired
    /// Hassas hakkın sistemdeki tanımı eksik ya da farklı: onay sorulmadı.
    case setupIncomplete
    case vaultUnavailable
    case helperUnavailable

    public var message: String {
        switch self {
        case .invalid(let errors): return errors.values.sorted().first ?? "Sunucu bilgileri geçersiz."
        case .notFound: return "Sunucu bulunamadı."
        case .aliasInUse: return "Bu kısa ad başka bir sunucuda kullanılıyor."
        case .secretMissing: return "Şifresiz kip için şifre ya da özel anahtar kaydedin."
        case .accessDenied: return "Bu sunucuya erişim kapalı ya da sunucu Şifreli kipte."
        case .authorizationRequired: return "Bu işlem sistem onayı gerektiriyor ve onaylanamadı."
        case .setupIncomplete: return VPNServiceError.setupIncomplete.message
        case .vaultUnavailable: return "Kasa açılamadı. Kasa dosyasının üzerine yazılmadı."
        case .helperUnavailable: return "Yardımcıya ulaşılamadı."
        }
    }
}

/// Sunucu kayıtlarını tutan hizmet. Gerçek istemci yardımcıyla XPC üzerinden konuşur;
/// yardımcı kurulu değilken bellekte çalışan `FakeSSHServerService` kullanılır.
public protocol SSHServerService: Sendable {
    var isSimulated: Bool { get }

    func servers() async throws -> [SSHServerEntry]
    /// Yeni kayıt ya da güncelleme. Ne zaman sistem onayı istendiğini `SSHServerChangePolicy` belirler.
    func saveServer(_ server: SSHServer, credentials: SSHCredentialChanges) async throws
    func deleteServer(id: UUID) async throws
    /// Şifresiz yapmak onay ister, Şifreli yapmak istemez.
    func setMode(id: UUID, mode: SSHMode) async throws
    /// Açmak onay ister, kapatmak istemez.
    func setAccess(id: UUID, enabled: Bool) async throws
    /// Yalnız Şifresiz ve erişimi açık sunucu için. Uygulama bunu yalnız ana bağlantıyı açarken çağırır.
    func loginSecret(id: UUID) async throws -> SSHLoginSecret
}
