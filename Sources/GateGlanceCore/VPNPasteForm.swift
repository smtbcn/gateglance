import Foundation

/// Yapıştırılan metinden VPN profil formunun doldurulması. Sertifika izleri yalnız forma yazılır; kayıtta yine
/// `ProfileValidator` ve `ProfileChangePolicy` (güven ve onay kuralları) geçerlidir.
public struct VPNPasteForm: Equatable, Sendable {
    public var draft = ProfileDraft()
    public var password = ""
    /// Tahmin edilen alanlar: "Kontrol edin".
    public var uncertain: Set<ProfileField> = []
    /// Metinde bulunamayan, yalnız sorulacak alanlar.
    public var missing: [ProfileField] = []

    public init() {}

    public init(from pasted: PastedVPN) {
        func take(_ value: PastedValue<String>?, _ field: ProfileField, _ keyPath: WritableKeyPath<ProfileDraft, String>) {
            guard let value, !value.value.isEmpty else { return }
            draft[keyPath: keyPath] = value.value
            if !value.isCertain { uncertain.insert(field) }
        }
        take(pasted.host, .host, \.host)
        take(pasted.username, .username, \.username)
        take(pasted.realm, .realm, \.realm)
        take(pasted.name, .name, \.name)
        if let value = pasted.password, !value.value.isEmpty {
            password = value.value
            if !value.isCertain { uncertain.insert(.password) }
        }
        if let port = pasted.port {
            draft.port = String(port.value)
            if !port.isCertain { uncertain.insert(.port) }
        }
        draft.trustedCerts = pasted.trustedCertificates.joined(separator: "\n")
        if draft.name.isEmpty, !draft.host.isEmpty { draft.name = String(draft.host.split(separator: ".").first ?? Substring(draft.host)) }
        if draft.host.isEmpty { missing.append(.host) }
        if draft.username.isEmpty { missing.append(.username) }
        if password.isEmpty { missing.append(.password) }
    }
}
