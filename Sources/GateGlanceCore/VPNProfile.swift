import Foundation

/// VPN profilinin sırsız alanları. Şifre bu yapıda bulunmaz.
public struct VPNProfile: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID
    public var name: String
    public var host: String
    public var port: Int
    public var username: String
    /// 64 haneli küçük harfli onaltılık parmak izleri.
    public var trustedCerts: [String]
    public var realm: String?
    /// "adres:port" biçiminde isteğe bağlı canlılık denetimi.
    public var probeAddress: String?
    public var isDefault: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        host: String,
        port: Int = 443,
        username: String,
        trustedCerts: [String] = [],
        realm: String? = nil,
        probeAddress: String? = nil,
        isDefault: Bool = false
    ) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.username = username
        self.trustedCerts = trustedCerts
        self.realm = realm
        self.probeAddress = probeAddress
        self.isDefault = isDefault
    }
}

/// Listede gelen kayıt: profil ve şifrenin kayıtlı olup olmadığı (değeri değil).
public struct ProfileEntry: Identifiable, Equatable, Sendable {
    public var profile: VPNProfile
    public var hasPassword: Bool

    public var id: UUID { profile.id }

    public init(profile: VPNProfile, hasPassword: Bool) {
        self.profile = profile
        self.hasPassword = hasPassword
    }
}
