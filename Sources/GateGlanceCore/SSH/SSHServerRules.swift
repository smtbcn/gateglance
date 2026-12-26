import Foundation

/// Kayıtlı sunucuda hangi sırların durduğu (değerleri değil).
public struct SSHSecretPresence: Equatable, Sendable {
    public var password: Bool
    public var privateKey: Bool
    public var passphrase: Bool

    public init(password: Bool = false, privateKey: Bool = false, passphrase: Bool = false) {
        self.password = password
        self.privateKey = privateKey
        self.passphrase = passphrase
    }

    public static let none = SSHSecretPresence()

    /// Kendiliğinden girişe yetecek sır var mı.
    public var canLogIn: Bool { password || privateKey }
}

/// Kaydetme kuralları: yardımcı (`HelperService`) ve `FakeSSHServerService` aynı denetimleri aynı sırayla yapar.
/// Saf işlevler; kasaya, onay penceresine ya da ağa dokunmaz.
public enum SSHServerRules {
    /// Bu kayıttan sonra da duracak kayıtlı sır var mı: kayıtlı olup `.keep` ile bırakılan sır. Değiştirilen
    /// (`.set`) ya da kaldırılan (`.remove`) sır sayılmaz.
    public static func keepsSecret(stored: SSHSecretPresence, changes: SSHCredentialChanges) -> Bool {
        func kept(_ present: Bool, _ change: SecretChange) -> Bool {
            if case .keep = change { return present }
            return false
        }
        return kept(stored.password, changes.password) || kept(stored.privateKey, changes.privateKey)
            || kept(stored.passphrase, changes.passphrase)
    }

    /// Değişikliklerden sonra hangi sırlar kayıtlı olacak.
    public static func presence(after changes: SSHCredentialChanges, stored: SSHSecretPresence) -> SSHSecretPresence {
        func resolve(_ present: Bool, _ change: SecretChange) -> Bool {
            switch change {
            case .keep: return present
            case .set: return true
            case .remove: return false
            }
        }
        return SSHSecretPresence(
            password: resolve(stored.password, changes.password),
            privateKey: resolve(stored.privateKey, changes.privateKey),
            passphrase: resolve(stored.passphrase, changes.passphrase)
        )
    }

    /// Onay sormadan önceki bütün denetimler. Sıra: alan hataları (tek sözlükte), kısa ad çakışması, eksik sır.
    /// Reddedilecek bir istek için onay sorulmasın diye onaydan önce, beklerken değişmiş olabilecek kayda karşı da
    /// yazmadan hemen önce çağrılır.
    /// - Parameters:
    ///   - stored: kayıtlı sunucu ve sırları; yeni kayıtta nil.
    ///   - others: kasadaki bütün sunucular (bu kayıt dahil olabilir; kimliği aynı olan atlanır).
    public static func check(
        _ server: SSHServer, changes: SSHCredentialChanges,
        stored: (server: SSHServer, secrets: SSHSecretPresence)?, others: [SSHServer]
    ) throws {
        var errors = SSHServerValidator.validate(server)
        errors.merge(SSHServerValidator.validate(changes)) { first, _ in first }
        let after = presence(after: changes, stored: stored?.secrets ?? .none)
        if after.passphrase, !after.privateKey, errors[.passphrase] == nil {
            errors[.passphrase] = "Anahtar parolası yalnız özel anahtarla birlikte kaydedilebilir."
        }
        if server.mode == .passwordless, server.hostKeys.isEmpty, errors[.hostKeys] == nil {
            errors[.hostKeys] = "Şifresiz kip için sunucu anahtarı onaylanmalı."
        }
        guard errors.isEmpty else { throw SSHServiceError.invalid(errors) }

        let alias = server.alias.lowercased()
        if others.contains(where: { $0.id != server.id && $0.alias.lowercased() == alias }) {
            throw SSHServiceError.aliasInUse
        }
        if server.mode == .passwordless, !after.canLogIn { throw SSHServiceError.secretMissing }
    }

    /// `SSHServerChangePolicy` kuralı, `keepsSecret` bu değişikliklerden hesaplanarak.
    public static func requiresApproval(
        _ server: SSHServer, changes: SSHCredentialChanges, stored: (server: SSHServer, secrets: SSHSecretPresence)?
    ) -> Bool {
        guard let stored else { return false }
        return SSHServerChangePolicy.requiresApproval(
            existing: stored.server, new: server, keepsSecret: keepsSecret(stored: stored.secrets, changes: changes)
        )
    }

    /// Onay penceresinin metni: kayıtlı kısa ad (yeni adı istemci belirler, yanıltıcı olabilir), istenen
    /// değişiklikler ve yeni hedef. Değerler önceden doğrulanmıştır; tırnak ya da satır sonu taşımazlar.
    public static func approvalPrompt(existing: SSHServer, new: SSHServer, keepsSecret: Bool) -> String {
        var reasons: [String] = []
        if existing.mode == .prompt, new.mode == .passwordless { reasons.append("Şifresiz yapmak") }
        if !existing.accessEnabled, new.accessEnabled { reasons.append("erişimi açmak") }
        if !existing.hostKeys.isEmpty, existing.hostKeys != new.hostKeys { reasons.append("sunucu anahtarını değiştirmek") }
        if keepsSecret, SSHServerChangePolicy.destinationChanged(existing: existing, new: new) {
            reasons.append("kayıtlı sırrı yeni hedefe bağlamak")
        }
        let what = reasons.isEmpty ? "değiştirmek" : reasons.joined(separator: ", ")
        return "GateGlance, “\(existing.alias)” sunucusunda şunu yapmak istiyor: \(what). Hedef: \(target(new))."
    }

    /// "kullanıcı@adres:port"; IPv6 adres köşeli ayraç içinde.
    public static func target(_ server: SSHServer) -> String {
        let host = server.host.contains(":") ? "[\(server.host)]" : server.host
        return "\(server.username)@\(host):\(server.port)"
    }

    /// Kaydedilecek hâl: var olan kayıtta erişim alanı kayıttan gelir (yalnız `setAccess` değiştirir), yeni kayıtta
    /// verilen değer geçerlidir. Pencere açıkken menüden kapatılan erişim, eski değeri taşıyan kayıtla açılmasın.
    public static func applyingStoredAccess(_ server: SSHServer, stored: SSHServer?) -> SSHServer {
        guard let stored else { return server }
        var merged = server
        merged.accessEnabled = stored.accessEnabled
        return merged
    }

    /// `loginSecret` yalnız Şifresiz, erişimi açık ve sunucu anahtarı onaylı sunucuya yanıt verir.
    public static func allowsLoginSecret(_ server: SSHServer) -> Bool {
        server.mode == .passwordless && server.accessEnabled && !server.hostKeys.isEmpty
    }
}
