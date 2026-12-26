import Foundation

/// Durum kartındaki başlık ve (varsa) tek cümlelik açıklama.
public struct CardText: Equatable, Sendable {
    public var title: String
    public var detail: String?

    public init(title: String, detail: String? = nil) {
        self.title = title
        self.detail = detail
    }
}

/// Durum kartının gösterdiği profili ve metnini seçen, arayüzden bağımsız kurallar.
public enum CardPresentation {
    /// Kartta etkin profil; yoksa son kullanılan (listede hâlâ varsa); o da yoksa ilk profil.
    public static func subject(entries: [ProfileEntry], active: UUID?, lastUsed: UUID?) -> ProfileEntry? {
        if let active, let entry = entries.first(where: { $0.id == active }) { return entry }
        if let lastUsed, let entry = entries.first(where: { $0.id == lastUsed }) { return entry }
        return entries.first
    }

    /// `helperInstalled`: yardımcının dosyaları yerinde. Bu durumda "yardımcı kurulu değil" doğru olmaz.
    public static func text(
        status: TunnelStatus, noResponse: Bool, hasProfiles: Bool, hasPassword: Bool, helperInstalled: Bool = false
    ) -> CardText {
        // Yardımcıya ulaşılamıyorsa profil listesi de okunamaz; "profil yok" demek yanlış olur.
        if case .failed(.helperMissing) = status.state {
            return helperInstalled
                ? CardText(title: "Yardımcıya bağlanılamadı", detail: SSHPresentation.helperUnreachableDetail)
                : TunnelFailure.helperMissing.cardText
        }
        guard hasProfiles else {
            return CardText(title: "VPN profili yok", detail: "Bir profil ekleyin; sonra buradaki anahtarla bağlanırsınız.")
        }
        switch status.state {
        case .off:
            if !hasPassword {
                return CardText(title: "Şifre kayıtlı değil", detail: "Bağlanmak için profile şifre ekleyin.")
            }
            return CardText(title: "Bağlı değil")
        case .connecting:
            return CardText(title: "Bağlanıyor…")
        case .on:
            let alongside = status.externalAlongside
                ? "GateGlance dışında bir VPN daha açıldı; iki bağlantı birbirini bozabilir." : nil
            if noResponse {
                let silent = "Tünel açık görünüyor ama denetim adresi yanıt vermiyor. Bağlantı çalışmıyor olabilir."
                return CardText(title: "Bağlı, yanıt yok", detail: alongside.map { silent + " " + $0 } ?? silent)
            }
            return CardText(title: "Bağlı", detail: alongside)
        case .disconnecting:
            if status.closeStuck {
                return CardText(
                    title: "Kapanmıyor",
                    detail: "Bağlantı 10 saniyede kapanmadı. Birkaç saniye daha bekleyebilir ya da zorla kapatabilirsiniz."
                )
            }
            return CardText(title: "Kapanıyor…")
        case .dropped:
            return CardText(title: "Koptu", detail: "Bağlantı koptu. Kendiliğinden yeniden bağlanmaz.")
        case .failed(let failure):
            return failure.cardText
        case .external:
            return CardText(
                title: "Başka VPN açık",
                detail: "GateGlance dışında bir VPN açık. O kapanmadan buradan yeni bağlantı açılamaz."
            )
        }
    }
}

extension TunnelFailure {
    /// Kartta başlık durumu söyler, altında tek cümle yazar.
    public var cardText: CardText {
        switch self {
        case .wrongPassword:
            return CardText(title: "Şifre kabul edilmedi", detail: "Hesap kilitlenmesin diye kendiliğinden yeniden denenmedi.")
        case .certificateChanged(let old, let new):
            if old.isEmpty {
                return CardText(
                    title: "Sertifika doğrulanamadı",
                    detail: new == nil ? "Parmak izi okunamadı." : "Parmak izini kontrol edin."
                )
            }
            return CardText(
                title: "Sertifika değişti",
                detail: new == nil ? "Yeni parmak izi okunamadı." : "Eski ve yeni parmak izini karşılaştırın."
            )
        case .otpRequired:
            return CardText(title: "Doğrulama kodu isteniyor", detail: "Doğrulama kodu desteklenmiyor.")
        case .unreachable:
            return CardText(title: "Sunucuya ulaşılamadı", detail: "Adresi ve ağ bağlantısını kontrol edin.")
        case .alreadyRunning:
            return CardText(title: "VPN zaten çalışıyor", detail: "Çalışan süreç kapandıktan sonra yeniden deneyin.")
        case .helperMissing:
            return CardText(title: "Yardımcı kurulu değil", detail: "Gerçek bağlantı için yardımcının kurulması gerekir.")
        case .other(let text):
            return CardText(title: "Bağlanılamadı", detail: text)
        }
    }
}
