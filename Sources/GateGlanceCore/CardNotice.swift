import Foundation

/// Durum kartının altında gösterilen işlem uyarısı. Türü bellidir; düğmeler metne bakmadan türe göre seçilir.
public enum CardNotice: Equatable, Sendable {
    /// Hizmetten dönen bilinen hata.
    case service(VPNServiceError)
    /// Hizmet hatası olmayan düz uyarı.
    case text(String)

    public var message: String {
        switch self {
        case .service(let error): return error.message
        case .text(let value): return value
        }
    }

    /// Yardımcıya ulaşılamadı: kartta "Yeniden dene" gösterilir.
    public var isHelperUnavailable: Bool {
        if case .service(.helperUnavailable) = self { return true }
        return false
    }
}
