import Foundation

/// Kullanıcının anahtara bastığı ama hizmetin henüz yanıtlamadığı istek. Gerçek yardımcı bağlanma isteğine
/// yüzlerce milisaniyede yanıt verir; bu sürede kart "Bağlı değil"de kalırsa tıklama işe yaramamış gibi görünür.
/// Arayüz isteği hemen gösterir (iyimser durum), gerçek durum gelince ya da istek reddedilince bırakır.
public enum OptimisticIntent: Equatable, Sendable {
    case connect(UUID)
    case disconnect

    /// Bu süreden sonra hizmetten hiçbir şey gelmediyse iyimser durum bırakılır (gerçek duruma dönülür).
    public static let timeout: Duration = .seconds(15)

    /// Kartın ve menü simgesinin göstereceği durum. İstek gerçek durumla anlamsızsa gerçek durum gösterilir.
    public func display(over status: TunnelStatus) -> TunnelStatus {
        switch self {
        case .connect(let id):
            switch status.state {
            case .off, .dropped, .failed:
                return TunnelStatus(state: .connecting, profileID: id)
            case .connecting, .on, .disconnecting, .external:
                return status
            }
        case .disconnect:
            switch status.state {
            case .connecting, .on:
                return TunnelStatus(state: .disconnecting, profileID: status.profileID)
            case .off, .disconnecting, .dropped, .failed, .external:
                return status
            }
        }
    }

    /// Hizmetten gelen yeni durum isteği karşıladı ya da geçersiz kıldı mı (iyimser durum artık gerekmez)?
    public func isSettled(by next: TunnelStatus, previous: TunnelStatus) -> Bool {
        guard next != previous else { return false }
        switch self {
        case .connect(let id):
            switch next.state {
            // Bağlanma başladı, bitti ya da başarısız oldu: gerçek durum artık her şeyi söylüyor.
            case .connecting, .on, .failed, .disconnecting: return next.profileID == id || next.profileID == nil
            // Başka bir VPN göründü: istek geçersiz.
            case .external: return true
            // Önceki bağlantının kapanışı (geçiş) iyimser durumu bozmaz.
            case .off, .dropped: return false
            }
        case .disconnect:
            switch next.state {
            case .disconnecting, .off, .dropped, .failed, .external: return true
            case .connecting, .on: return false
            }
        }
    }
}
