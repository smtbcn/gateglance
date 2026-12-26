import Foundation

/// Terminalden girişte ne olur?
public enum SSHMode: String, Codable, Sendable, CaseIterable {
    /// Şifreli: terminal her seferinde şifreyi sorar, uygulama sırrı vermez.
    case prompt
    /// Şifresiz: bağlantıyı uygulama açar, terminal o bağlantıyı kullanır.
    case passwordless
}

/// SSH sunucusunun sırsız alanları. Şifre ve özel anahtar bu yapıda bulunmaz.
public struct SSHServer: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID
    /// Terminalde yazılan ad: `ssh sunucu1`. Benzersizdir.
    public var alias: String
    public var host: String
    public var port: Int
    public var username: String
    public var mode: SSHMode
    public var accessEnabled: Bool
    /// Onaylanan sunucu anahtarları, "ssh-ed25519 AAAA..." biçiminde (ad ve yorum olmadan).
    public var hostKeys: [String]
    /// Bu sunucuya girmek için açık olması gereken VPN profili (yalnız bilgi).
    public var vpnProfileID: UUID?

    public init(
        id: UUID = UUID(),
        alias: String,
        host: String,
        port: Int = 22,
        username: String,
        mode: SSHMode = .prompt,
        accessEnabled: Bool = true,
        hostKeys: [String] = [],
        vpnProfileID: UUID? = nil
    ) {
        self.id = id
        self.alias = alias
        self.host = host
        self.port = port
        self.username = username
        self.mode = mode
        self.accessEnabled = accessEnabled
        self.hostKeys = hostKeys
        self.vpnProfileID = vpnProfileID
    }
}

/// Listede gelen kayıt: sunucu ve hangi sırların kayıtlı olduğu (değerleri değil).
public struct SSHServerEntry: Identifiable, Equatable, Codable, Sendable {
    public var server: SSHServer
    public var hasPassword: Bool
    public var hasPrivateKey: Bool
    public var hasPassphrase: Bool

    public var id: UUID { server.id }
    /// Kendiliğinden girişe yetecek sır var mı.
    public var canLogIn: Bool { hasPassword || hasPrivateKey }

    public init(server: SSHServer, hasPassword: Bool, hasPrivateKey: Bool, hasPassphrase: Bool) {
        self.server = server
        self.hasPassword = hasPassword
        self.hasPrivateKey = hasPrivateKey
        self.hasPassphrase = hasPassphrase
    }
}

public enum SecretChange: Sendable {
    case keep
    case set(Secret)
    case remove
}

/// Kayıtta sırların nasıl değişeceği.
public struct SSHCredentialChanges: Sendable {
    public var password: SecretChange
    public var privateKey: SecretChange
    public var passphrase: SecretChange

    public init(password: SecretChange = .keep, privateKey: SecretChange = .keep, passphrase: SecretChange = .keep) {
        self.password = password
        self.privateKey = privateKey
        self.passphrase = passphrase
    }
}

/// Giriş için gereken sırlar. Yalnız Şifresiz ve erişimi açık sunucu için verilir.
public struct SSHLoginSecret: Sendable {
    public var password: Secret?
    public var privateKey: Secret?
    public var passphrase: Secret?

    public init(password: Secret? = nil, privateKey: Secret? = nil, passphrase: Secret? = nil) {
        self.password = password
        self.privateKey = privateKey
        self.passphrase = passphrase
    }
}

public enum SSHField: String, Hashable, Sendable, CaseIterable {
    case alias, host, port, username, password, privateKey, passphrase, hostKeys
}
