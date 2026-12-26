import Foundation

public enum VPNServiceError: Error, Equatable, Sendable {
    case invalid([ProfileField: String])
    case notFound
    case passwordMissing
    case externalActive
    case alreadyActive
    case profileInUse
    /// Hassas işlem için sistem onayı yok ya da doğrulanamadı.
    case authorizationRequired
    /// Kasa açılamadı (anahtar, bozuk dosya, izin). Kasanın üzerine hiçbir şey yazılmaz.
    case vaultUnavailable
    case helperUnavailable
    /// Zorla kapatma yalnız kapanmayan tünel için.
    case notStuck
    /// Çalışan süreçlerin listesi alınamadı: başka VPN açık olup olmadığı bilinmiyor, bağlantı açılmadı.
    case processListUnavailable
    /// Hassas hakkın sistemdeki tanımı yok ya da beklenenden farklı: onay sorulmadan reddedildi.
    case setupIncomplete

    public var message: String {
        switch self {
        case .invalid(let errors):
            return errors.values.sorted().first ?? "Profil bilgileri geçersiz."
        case .notFound: return "Profil bulunamadı."
        case .passwordMissing: return "Bu profilin şifresi kayıtlı değil."
        case .externalActive: return "Başka bir VPN açık. Önce onu kapatın."
        case .alreadyActive: return "Bir VPN bağlantısı zaten açık ya da açılıyor."
        case .profileInUse: return "Bağlantısı açık olan profil silinemez."
        case .authorizationRequired: return "Bu işlem sistem onayı gerektiriyor ve onaylanamadı."
        case .vaultUnavailable: return "Kasa açılamadı. Kasa dosyasının üzerine yazılmadı."
        case .helperUnavailable: return "Yardımcıya ulaşılamadı."
        case .notStuck: return "Zorla kapatma yalnız kapanmayan bağlantı için kullanılır."
        case .processListUnavailable: return "Başka bir VPN açık mı denetlenemedi. Bağlantı açılmadı, yeniden deneyin."
        case .setupIncomplete: return "Kurulum eksik: sistem onayı tanımlı değil. Yardımcıyı yeniden kurun."
        }
    }
}

/// VPN işlerini yürüten hizmet. Gerçek istemci yardımcıyla XPC üzerinden konuşur (`XPCVPNService`);
/// yardımcı kurulu değilken `FakeVPNService` kullanılır.
public protocol VPNService: Sendable {
    /// Gerçek bağlantı kurmayan sahte hizmet mi (arayüz "Deneme kipi" gösterir).
    var isSimulated: Bool { get }

    func profiles() async throws -> [ProfileEntry]
    /// `newPassword` boşsa kayıtlı şifre korunur; yeni profilde şifre zorunludur.
    func save(_ profile: VPNProfile, newPassword: Secret?) async throws
    func delete(id: UUID) async throws
    func connect(id: UUID) async throws
    func disconnect() async
    /// Yalnız `closeStuck` iken: süreci SIGKILL ile sonlandırır (rotalar geri alınmaz).
    func forceClose() async throws
    /// Uyanma ve ağ değişiminde: süreç ve dışarıdan açık VPN yeniden denetlenir.
    func refresh() async
    /// Yardımcıyla bağlantıyı baştan kurar ve durumu yeniler; yardımcı yanıt verdiyse true. Hiçbir VPN bağlantısı açmaz.
    /// Durum akışı aynı kalır, yeni durum ona gelir.
    func reconnect() async -> Bool
    /// Yardımcı bilgisi (kasa anahtarı türü). Sahte hizmette nil.
    func helperInfo() async -> HelperInfo?
    /// İlk değer güncel durumdur; sonra değişiklikler gelir.
    func statusUpdates() async -> AsyncStream<TunnelStatus>
}

extension VPNService {
    public func forceClose() async throws {}
    public func refresh() async {}
    public func reconnect() async -> Bool { true }
    public func helperInfo() async -> HelperInfo? { nil }
}
