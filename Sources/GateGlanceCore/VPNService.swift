import Foundation

public enum VPNServiceError: Error, Equatable, Sendable {
    case invalid([ProfileField: String])
    case notFound
    case passwordMissing
    case externalActive
    case alreadyActive
    case profileInUse

    public var message: String {
        switch self {
        case .invalid(let errors):
            return errors.values.sorted().first ?? "Profil bilgileri geçersiz."
        case .notFound: return "Profil bulunamadı."
        case .passwordMissing: return "Bu profilin şifresi kayıtlı değil."
        case .externalActive: return "Başka bir VPN açık. Önce onu kapatın."
        case .alreadyActive: return "Bir VPN bağlantısı zaten açık ya da açılıyor."
        case .profileInUse: return "Bağlantısı açık olan profil silinemez."
        }
    }
}

/// VPN işlerini yürüten hizmet. Gerçek istemci (yardımcıyla konuşan) ayrı bir aşamada gelecek;
/// bu arada `FakeVPNService` kullanılır.
public protocol VPNService: Sendable {
    /// Gerçek bağlantı kurmayan sahte hizmet mi (arayüz "Deneme kipi" gösterir).
    var isSimulated: Bool { get }

    func profiles() async -> [ProfileEntry]
    /// `newPassword` boşsa kayıtlı şifre korunur; yeni profilde şifre zorunludur.
    func save(_ profile: VPNProfile, newPassword: Secret?) async throws
    func delete(id: UUID) async throws
    func setDefault(id: UUID) async throws
    func connect(id: UUID) async throws
    func disconnect() async
    /// İlk değer güncel durumdur; sonra değişiklikler gelir.
    func statusUpdates() async -> AsyncStream<TunnelStatus>
}
