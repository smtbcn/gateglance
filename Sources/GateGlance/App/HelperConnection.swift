import Foundation
import GateGlanceCore
import Security

/// Yardımcıya bağlanmak için uygulama tarafı: karşı tarafın imza şartı ve sistem onayı.
enum HelperConnection {
    /// Bu uygulamanın kendi ekip kimliği; ad-hoc imzada nil.
    static func ownTeamIdentifier() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let dictionary = information as? [String: Any] else { return nil }
        return dictionary[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// Yardımcının imzası: sabit kimlik, varsa bu uygulamanın ekibi.
    static func helperRequirement() -> String? {
        SigningRequirement.requirement(identifier: HelperInstallation.helperIdentifier, teamID: ownTeamIdentifier(), cdhash: nil)
    }

    /// Hassas işlemlerde yardımcıya gidecek boş yetki başvurusu. Onay burada alınmaz: pencereyi yardımcının
    /// isteğiyle sistem gösterir ve sonucu yardımcı doğrular.
    static func authorizationForm() async -> Data? {
        await Task.detached(priority: .userInitiated) { () -> Data? in
            // Dış biçim, onu üreten başvuru yaşadığı sürece geçerlidir; başvuru uygulama boyunca tutulur.
            guard let reference = sharedReference else { return nil }
            var form = AuthorizationExternalForm()
            guard AuthorizationMakeExternalForm(reference, &form) == errAuthorizationSuccess else { return nil }
            return withUnsafeBytes(of: &form) { Data($0) }
        }.value
    }

    private static let sharedReference: AuthorizationRef? = {
        var reference: AuthorizationRef?
        guard AuthorizationCreate(nil, nil, [], &reference) == errAuthorizationSuccess else { return nil }
        return reference
    }()
}
