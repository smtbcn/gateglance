import Foundation

public enum TunnelFailure: Equatable, Codable, Sendable {
    case wrongPassword
    /// `old`: profilde kayıtlı parmak izleri; `new`: sunucunun gösterdiği (okunabildiyse).
    case certificateChanged(old: [String], new: String?)
    case otpRequired
    case unreachable
    case alreadyRunning
    case helperMissing
    case other(String)

    /// Kullanıcıya gösterilen kısa Türkçe açıklama.
    public var message: String {
        switch self {
        case .wrongPassword:
            return "Şifre kabul edilmedi. Hesap kilitlenmesin diye kendiliğinden yeniden denenmedi."
        case .certificateChanged(let old, let new):
            // Kayıtlı parmak izi yoksa değişim değil, ilk kez görülen ve doğrulanamayan sertifikadır.
            if old.isEmpty {
                return new == nil
                    ? "Sunucu sertifikası doğrulanamadı, parmak izi okunamadı."
                    : "Sunucu sertifikası doğrulanamadı. Parmak izini kontrol edin."
            }
            return new == nil
                ? "Sunucu sertifikası değişti, yeni parmak izi okunamadı."
                : "Sunucu sertifikası değişti. Parmak izlerini karşılaştırın."
        case .otpRequired:
            return "Sunucu doğrulama kodu istiyor. Doğrulama kodu desteklenmiyor."
        case .unreachable:
            return "Sunucuya ulaşılamadı. Adresi ve ağ bağlantısını kontrol edin."
        case .alreadyRunning:
            return "Bir VPN süreci zaten çalışıyor."
        case .helperMissing:
            return "Yardımcı kurulu değil."
        case .other(let text):
            return text
        }
    }

    /// Erişilebilirlik etiketi ve araç ipucu için çok kısa ad.
    public var shortName: String {
        switch self {
        case .wrongPassword: return "yanlış şifre"
        case .certificateChanged(let old, _): return old.isEmpty ? "sertifika doğrulanamadı" : "sertifika değişti"
        case .otpRequired: return "doğrulama kodu isteniyor"
        case .unreachable: return "sunucuya ulaşılamadı"
        case .alreadyRunning: return "VPN zaten çalışıyor"
        case .helperMissing: return "yardımcı kurulu değil"
        case .other: return "bağlanılamadı"
        }
    }
}

public enum TunnelState: Equatable, Codable, Sendable {
    case off
    case connecting
    case on(since: Date)
    case disconnecting
    case dropped
    case failed(TunnelFailure)
    /// GateGlance dışında açılmış bir VPN.
    case external

    public var isOn: Bool {
        if case .on = self { return true }
        return false
    }

    /// Bu uygulamanın başlattığı süreç yaşıyor mu?
    public var isActive: Bool {
        switch self {
        case .connecting, .on, .disconnecting: return true
        default: return false
        }
    }
}

/// Durum ve bu durumun ilgili olduğu profil.
public struct TunnelStatus: Equatable, Codable, Sendable {
    public var state: TunnelState
    public var profileID: UUID?
    /// Kapatma isteği verildi ama süreç süresi içinde kapanmadı. Yalnız `.disconnecting` iken doğrudur.
    public var closeStuck: Bool
    /// Kendi tünelimiz açıkken GateGlance dışında başka bir openfortivpn da çalışıyor. Yalnız etkin durumda doğrudur.
    public var externalAlongside: Bool

    public init(state: TunnelState = .off, profileID: UUID? = nil, closeStuck: Bool = false, externalAlongside: Bool = false) {
        self.state = state
        self.profileID = profileID
        self.closeStuck = closeStuck
        self.externalAlongside = externalAlongside
    }

    public static let off = TunnelStatus()

    private enum CodingKeys: String, CodingKey {
        case state, profileID, closeStuck, externalAlongside
    }

    /// Eski yardımcının gönderdiği durumda `externalAlongside` yoktur; kapalı sayılır.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        state = try container.decode(TunnelState.self, forKey: .state)
        profileID = try container.decodeIfPresent(UUID.self, forKey: .profileID)
        closeStuck = try container.decode(Bool.self, forKey: .closeStuck)
        externalAlongside = try container.decodeIfPresent(Bool.self, forKey: .externalAlongside) ?? false
    }
}
