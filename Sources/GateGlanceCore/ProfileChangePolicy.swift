import Foundation

/// Kayıtlı profilde hangi değişiklikler sistem onayı ister? Saf işlev; yardımcı ve testler aynı kuralı kullanır.
///
/// Kayıtlı şifre korunurken sunucu bilgisi değişirse eski şifre başka bir sunucuya gidebilir; bu yüzden onay
/// ya da yeni şifre gerekir. Yeni şifre girildiyse sunucu alanları serbesttir. Kayıtlı parmak izi değişimi
/// (silmek dahil) şifreden bağımsız olarak onay ister: güvenilen sertifika sessizce değişemez.
public enum ProfileChangePolicy {
    /// Sunucu kimliğini belirleyen alanlar (şifre bunlara bağlıdır).
    public static let serverFields: [ProfileField] = [.host, .port, .username, .realm, .trustedCerts]

    /// İki profil arasında değişen sunucu alanları. Ad ve canlılık adresi sunucu alanı sayılmaz.
    public static func changedServerFields(existing: VPNProfile, new: VPNProfile) -> [ProfileField] {
        var changed: [ProfileField] = []
        if existing.host != new.host { changed.append(.host) }
        if existing.port != new.port { changed.append(.port) }
        if existing.username != new.username { changed.append(.username) }
        if existing.realm != new.realm { changed.append(.realm) }
        if existing.trustedCerts != new.trustedCerts { changed.append(.trustedCerts) }
        return changed
    }

    /// Kayıtlı (boş olmayan) parmak izi kümesi değişiyor mu? Boştan doluya ilk ekleme sayılmaz.
    public static func replacesTrustedCerts(existing: VPNProfile, new: VPNProfile) -> Bool {
        !existing.trustedCerts.isEmpty && existing.trustedCerts != new.trustedCerts
    }

    public static func requiresApproval(existing: VPNProfile?, new: VPNProfile, newPasswordGiven: Bool) -> Bool {
        guard let existing else { return false }
        if replacesTrustedCerts(existing: existing, new: new) { return true }
        if newPasswordGiven { return false }
        return !changedServerFields(existing: existing, new: new).isEmpty
    }

    /// Onay reddedildiğinde arayüzde gösterilen metin.
    public static let deniedMessage = "Adres değişti: şifreyi yeniden girin ya da onaylayın."
}
