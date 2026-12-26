import Foundation

/// `saveServer` çağrısında hangi sırların değiştiği. Sır değerleri bu JSON'a girmez; `.set` olanlar ayrı ham
/// bayt parametresiyle gider.
public struct WireCredentialChanges: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable {
        case keep, set, remove
    }

    public var password: Action
    public var privateKey: Action
    public var passphrase: Action

    public init(password: Action = .keep, privateKey: Action = .keep, passphrase: Action = .keep) {
        self.password = password
        self.privateKey = privateKey
        self.passphrase = passphrase
    }

    public init(_ changes: SSHCredentialChanges) {
        self.init(password: Self.action(changes.password), privateKey: Self.action(changes.privateKey), passphrase: Self.action(changes.passphrase))
    }

    private static func action(_ change: SecretChange) -> Action {
        switch change {
        case .keep: return .keep
        case .set: return .set
        case .remove: return .remove
        }
    }

    /// Ham baytlarla birleştirir. `.set` için bayt şart, `.keep` ve `.remove` için bayt olamaz.
    public func changes(password: Secret?, privateKey: Secret?, passphrase: Secret?) throws -> SSHCredentialChanges {
        var errors: [SSHField: String] = [:]
        func resolve(_ action: Action, _ secret: Secret?, _ field: SSHField) -> SecretChange {
            switch (action, secret) {
            case (.keep, nil): return .keep
            case (.remove, nil): return .remove
            case (.set, let secret?): return .set(secret)
            default:
                errors[field] = "Sır değişikliği tutarsız."
                return .keep
            }
        }
        let result = SSHCredentialChanges(
            password: resolve(self.password, password, .password),
            privateKey: resolve(self.privateKey, privateKey, .privateKey),
            passphrase: resolve(self.passphrase, passphrase, .passphrase)
        )
        guard errors.isEmpty else { throw SSHServiceError.invalid(errors) }
        return result
    }
}

extension WireError {
    public init(ssh error: SSHServiceError) {
        switch error {
        case .invalid(let errors):
            self.init(code: "invalid", message: error.message,
                      fields: Dictionary(uniqueKeysWithValues: errors.map { ($0.key.rawValue, $0.value) }))
        case .notFound: self.init(code: "notFound", message: error.message)
        case .aliasInUse: self.init(code: "aliasInUse", message: error.message)
        case .secretMissing: self.init(code: "secretMissing", message: error.message)
        case .accessDenied: self.init(code: "accessDenied", message: error.message)
        case .authorizationRequired: self.init(code: "authorizationRequired", message: error.message)
        case .setupIncomplete: self.init(code: "setupIncomplete", message: error.message)
        case .vaultUnavailable: self.init(code: "vaultUnavailable", message: error.message)
        case .helperUnavailable: self.init(code: "helperUnavailable", message: error.message)
        }
    }

    public var sshServiceError: SSHServiceError {
        switch code {
        case "invalid":
            var errors: [SSHField: String] = [:]
            for (key, value) in fields ?? [:] {
                if let field = SSHField(rawValue: key) { errors[field] = value }
            }
            return .invalid(errors)
        case "notFound": return .notFound
        case "aliasInUse": return .aliasInUse
        case "secretMissing": return .secretMissing
        case "accessDenied": return .accessDenied
        case "authorizationRequired": return .authorizationRequired
        case "setupIncomplete": return .setupIncomplete
        case "vaultUnavailable": return .vaultUnavailable
        default: return .helperUnavailable
        }
    }
}

extension Reply {
    /// Sunucu çağrılarının zarfı: `SSHServiceError` olduğu gibi, başka her hata `helperUnavailable` olarak gider.
    public static func encodedSSH(_ run: () async throws -> Value) async -> Data {
        let reply: Reply<Value>
        do {
            reply = Reply(value: try await run())
        } catch let error as SSHServiceError {
            reply = Reply(error: WireError(ssh: error))
        } catch {
            reply = Reply(error: WireError(ssh: .helperUnavailable))
        }
        return (try? JSONEncoder().encode(reply)) ?? Data()
    }

    public static func decodeSSH(_ data: Data) throws -> Value {
        guard let reply = try? JSONDecoder().decode(Reply<Value>.self, from: data) else {
            throw SSHServiceError.helperUnavailable
        }
        if let error = reply.error { throw error.sshServiceError }
        guard let value = reply.value else { throw SSHServiceError.helperUnavailable }
        return value
    }
}
