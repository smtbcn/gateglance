import Foundation

/// XPC yanıtlarındaki hata. Şifre, yol ya da sistem hatası ayrıntısı taşımaz.
/// Kasa veri anahtarının nerede durduğu (ilk oluşturmada seçilir, sonradan sessizce değişmez).
public enum VaultKeyKind: String, Codable, Sendable {
    case secureEnclave
    case file
    /// Kasa ya da anahtar dosyası henüz yok (ilk profil kaydında oluşur).
    case notCreated

    public var label: String {
        switch self {
        case .secureEnclave: return "Secure Enclave"
        case .file: return "Dosya (yalnız root okuyabilir)"
        case .notCreated: return "Henüz oluşturulmadı"
        }
    }
}

/// Yardımcının uygulamaya verdiği bilgi yanıtı. Gizli değer taşımaz.
public struct HelperInfo: Codable, Equatable, Sendable {
    public var vaultKey: VaultKeyKind

    public init(vaultKey: VaultKeyKind) {
        self.vaultKey = vaultKey
    }
}

public struct WireError: Codable, Equatable, Sendable {
    public var code: String
    public var message: String
    /// `invalid` için alan adı → ileti.
    public var fields: [String: String]?

    public init(code: String, message: String, fields: [String: String]? = nil) {
        self.code = code
        self.message = message
        self.fields = fields
    }

    public init(_ error: VPNServiceError) {
        switch error {
        case .invalid(let errors):
            self.init(code: "invalid", message: error.message,
                      fields: Dictionary(uniqueKeysWithValues: errors.map { ($0.key.rawValue, $0.value) }))
        case .notFound: self.init(code: "notFound", message: error.message)
        case .passwordMissing: self.init(code: "passwordMissing", message: error.message)
        case .externalActive: self.init(code: "externalActive", message: error.message)
        case .alreadyActive: self.init(code: "alreadyActive", message: error.message)
        case .profileInUse: self.init(code: "profileInUse", message: error.message)
        case .authorizationRequired: self.init(code: "authorizationRequired", message: error.message)
        case .vaultUnavailable: self.init(code: "vaultUnavailable", message: error.message)
        case .helperUnavailable: self.init(code: "helperUnavailable", message: error.message)
        case .notStuck: self.init(code: "notStuck", message: error.message)
        case .processListUnavailable: self.init(code: "processListUnavailable", message: error.message)
        case .setupIncomplete: self.init(code: "setupIncomplete", message: error.message)
        }
    }

    public var serviceError: VPNServiceError {
        switch code {
        case "invalid":
            var errors: [ProfileField: String] = [:]
            for (key, value) in fields ?? [:] {
                if let field = ProfileField(rawValue: key) { errors[field] = value }
            }
            return .invalid(errors)
        case "notFound": return .notFound
        case "passwordMissing": return .passwordMissing
        case "externalActive": return .externalActive
        case "alreadyActive": return .alreadyActive
        case "profileInUse": return .profileInUse
        case "authorizationRequired": return .authorizationRequired
        case "vaultUnavailable": return .vaultUnavailable
        case "notStuck": return .notStuck
        case "processListUnavailable": return .processListUnavailable
        case "setupIncomplete": return .setupIncomplete
        default: return .helperUnavailable
        }
    }
}

public struct Empty: Codable, Equatable, Sendable {
    public init() {}
}

/// Yanıt zarfı: ya değer ya hata.
public struct Reply<Value: Codable & Sendable>: Codable, Sendable {
    public var value: Value?
    public var error: WireError?

    public init(value: Value) {
        self.value = value
    }

    public init(error: WireError) {
        self.error = error
    }

    public static func encoded(_ run: () async throws -> Value) async -> Data {
        let reply: Reply<Value>
        do {
            reply = Reply(value: try await run())
        } catch let error as VPNServiceError {
            reply = Reply(error: WireError(error))
        } catch {
            reply = Reply(error: WireError(.helperUnavailable))
        }
        return (try? JSONEncoder().encode(reply)) ?? Data()
    }

    public static func decode(_ data: Data) throws -> Value {
        guard let reply = try? JSONDecoder().decode(Reply<Value>.self, from: data) else {
            throw VPNServiceError.helperUnavailable
        }
        if let error = reply.error { throw error.serviceError }
        guard let value = reply.value else { throw VPNServiceError.helperUnavailable }
        return value
    }
}

/// Listede yanıt olarak giden kayıt: şifre alanı yok, yalnız kayıtlı olup olmadığı.
public struct WireProfileEntry: Codable, Equatable, Sendable {
    public var profile: VPNProfile
    public var hasPassword: Bool

    public init(_ entry: ProfileEntry) {
        profile = entry.profile
        hasPassword = entry.hasPassword
    }

    public var entry: ProfileEntry { ProfileEntry(profile: profile, hasPassword: hasPassword) }
}
