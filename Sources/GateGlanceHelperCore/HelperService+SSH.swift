import Foundation
import GateGlanceCore

/// SSH sunucu kayıtları. Onay yalnız burada, `AuthorizationGate` ile doğrulanır; ne zaman gerektiğini
/// `SSHServerChangePolicy` belirler. Kip ve erişim değişiklikleri de aynı yazma yolundan geçer: onaysız yol yoktur.
extension HelperService: SSHServerService {
    public func servers() throws -> [SSHServerEntry] {
        do {
            return try vault.storedServers().map(\.entry)
        } catch {
            throw SSHServiceError.vaultUnavailable
        }
    }

    public func saveServer(_ server: SSHServer, credentials: SSHCredentialChanges) async throws {
        try await saveServer(server, credentials: credentials, authorization: nil)
    }

    /// `authorization`: uygulamanın verdiği onay dış biçimi; yalnız onay gereken değişiklikte kullanılır.
    public func saveServer(_ server: SSHServer, credentials: SSHCredentialChanges, authorization: Data?) async throws {
        // Erişimi yalnız `setAccess` değiştirir; var olan kayıtta kayıtlı değer korunur (beklerken değişse de güncel kayıttan).
        try await writeServer(id: server.id, changes: credentials, authorization: authorization) { current in
            SSHServerRules.applyingStoredAccess(server, stored: current)
        }
    }

    public func deleteServer(id: UUID) throws {
        try mapVaultErrors {
            try vault.update { contents, _ in
                guard let index = contents.servers.firstIndex(where: { $0.server.id == id }) else { throw SSHServiceError.notFound }
                contents.servers.remove(at: index)
            }
        }
    }

    public func setMode(id: UUID, mode: SSHMode) async throws {
        try await setMode(id: id, mode: mode, authorization: nil)
    }

    public func setMode(id: UUID, mode: SSHMode, authorization: Data?) async throws {
        try await writeServer(id: id, changes: SSHCredentialChanges(), authorization: authorization) { current in
            guard var updated = current else { return nil }
            updated.mode = mode
            return updated
        }
    }

    public func setAccess(id: UUID, enabled: Bool) async throws {
        try await setAccess(id: id, enabled: enabled, authorization: nil)
    }

    public func setAccess(id: UUID, enabled: Bool, authorization: Data?) async throws {
        try await writeServer(id: id, changes: SSHCredentialChanges(), authorization: authorization) { current in
            guard var updated = current else { return nil }
            updated.accessEnabled = enabled
            return updated
        }
    }

    /// Yalnız Şifresiz, erişimi açık ve sunucu anahtarı onaylı sunucu için; başka her durumda `accessDenied`.
    public func loginSecret(id: UUID) throws -> SSHLoginSecret {
        try mapVaultErrors {
            let (contents, crypto) = try vault.read()
            guard let stored = contents.servers.first(where: { $0.server.id == id }) else { throw SSHServiceError.notFound }
            guard SSHServerRules.allowsLoginSecret(stored.server) else { throw SSHServiceError.accessDenied }
            let errors = SSHServerValidator.validate(stored.server)
            guard errors.isEmpty else { throw SSHServiceError.invalid(errors) }
            guard stored.presence.canLogIn else { throw SSHServiceError.secretMissing }
            guard let crypto else { throw SSHServiceError.vaultUnavailable }
            return SSHLoginSecret(
                password: try stored.sealedPassword.map { try crypto.open($0, field: .sshPassword, id: id) },
                privateKey: try stored.sealedPrivateKey.map { try crypto.open($0, field: .sshPrivateKey, id: id) },
                passphrase: try stored.sealedPassphrase.map { try crypto.open($0, field: .sshPassphrase, id: id) }
            )
        }
    }

    // MARK: İç

    /// Bütün sunucu yazmaları buradan geçer. `build` kayıtlı sunucudan yeni hâli üretir (yeni kayıtta nil alır;
    /// nil dönerse kayıt bulunamadı sayılır).
    ///
    /// Denetimler onaydan önce yapılır (reddedilecek istek için onay sorulmaz) ve yazarken güncel kayda karşı
    /// yinelenir: onay penceresi açıkken başka bir çağrı kaydı değiştirmiş olabilir. Onay yalnız sorulduğu andaki
    /// kayıt için geçerlidir; kayıt o arada değiştiyse ve değişiklik hâlâ onay istiyorsa yazılmaz.
    private func writeServer(
        id: UUID, changes: SSHCredentialChanges, authorization: Data?, build: (SSHServer?) -> SSHServer?
    ) async throws {
        let all: [StoredServer]
        do {
            all = try vault.storedServers()
        } catch {
            throw SSHServiceError.vaultUnavailable
        }
        let before = all.first { $0.server.id == id }
        guard let target = build(before?.server) else { throw SSHServiceError.notFound }
        try SSHServerRules.check(target, changes: changes, stored: before.map { ($0.server, $0.presence) }, others: all.map(\.server))

        var approvedRecord: StoredServer?
        if let before, SSHServerRules.requiresApproval(target, changes: changes, stored: (before.server, before.presence)) {
            let keeps = SSHServerRules.keepsSecret(stored: before.presence, changes: changes)
            let prompt = SSHServerRules.approvalPrompt(existing: before.server, new: target, keepsSecret: keeps)
            let approved: Bool
            do {
                approved = try await gate.verify(authorization, right: HelperServiceNames.sensitiveRight, prompt: prompt)
            } catch VPNServiceError.setupIncomplete {
                // Hak tanımı eksik: onay sorulmadı, kullanıcı yeniden kurulumla yönlendirilir.
                throw SSHServiceError.setupIncomplete
            } catch {
                throw SSHServiceError.authorizationRequired
            }
            guard approved else { throw SSHServiceError.authorizationRequired }
            approvedRecord = before
        }

        try mapVaultErrors {
            try vault.update { contents, crypto in
                let index = contents.servers.firstIndex { $0.server.id == id }
                let current = index.map { contents.servers[$0] }
                if before != nil, current == nil { throw SSHServiceError.notFound }
                guard let final = build(current?.server) else { throw SSHServiceError.notFound }
                try SSHServerRules.check(
                    final, changes: changes, stored: current.map { ($0.server, $0.presence) }, others: contents.servers.map(\.server)
                )
                if let current, SSHServerRules.requiresApproval(final, changes: changes, stored: (current.server, current.presence)) {
                    guard let approvedRecord, approvedRecord == current else { throw SSHServiceError.authorizationRequired }
                }
                var record = current ?? StoredServer(server: final)
                record.server = final
                record.sealedPassword = try Self.apply(changes.password, to: record.sealedPassword, field: .sshPassword, id: id, crypto: crypto)
                record.sealedPrivateKey = try Self.apply(changes.privateKey, to: record.sealedPrivateKey, field: .sshPrivateKey, id: id, crypto: crypto)
                record.sealedPassphrase = try Self.apply(changes.passphrase, to: record.sealedPassphrase, field: .sshPassphrase, id: id, crypto: crypto)
                if let index {
                    contents.servers[index] = record
                } else {
                    contents.servers.append(record)
                }
            }
        }
    }

    private static func apply(_ change: SecretChange, to sealed: Data?, field: SealedField, id: UUID, crypto: VaultCrypto) throws -> Data? {
        switch change {
        case .keep: return sealed
        case .set(let secret): return try crypto.seal(secret, field: field, id: id)
        case .remove: return nil
        }
    }

    /// `SSHServiceError` olduğu gibi geçer; kasanın her hatası `vaultUnavailable` olur.
    private func mapVaultErrors<T>(_ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let error as SSHServiceError {
            throw error
        } catch {
            throw SSHServiceError.vaultUnavailable
        }
    }
}
