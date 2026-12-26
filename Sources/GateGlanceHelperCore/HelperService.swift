import Foundation
import GateGlanceCore

/// Kasadan bağlantı bilgisini veren kaynak. Şifre yalnız bağlanırken açılır.
public struct VaultProfileSource: ProfileSource {
    private let vault: VaultStore

    public init(vault: VaultStore) {
        self.vault = vault
    }

    public func loadForConnect(id: UUID) throws -> (VPNProfile, Secret) {
        do {
            let stored = try vault.storedProfiles()
            guard let entry = stored.first(where: { $0.profile.id == id }) else { throw VPNServiceError.notFound }
            guard entry.sealedPassword != nil, let secret = try vault.openPassword(for: id) else {
                throw VPNServiceError.passwordMissing
            }
            return (entry.profile, secret)
        } catch let error as VPNServiceError {
            throw error
        } catch {
            throw VPNServiceError.vaultUnavailable
        }
    }

    public func trustedCerts(for id: UUID) -> [String] {
        ((try? vault.storedProfiles()) ?? []).first { $0.profile.id == id }?.profile.trustedCerts ?? []
    }
}

/// Yardımcının iş katmanı: kasa + tünel denetleyicisi + sistem onayı. XPC bunun üzerinden çalışır.
/// SSH sunucu kayıtları `HelperService+SSH.swift` içindedir.
public actor HelperService: VPNService {
    public nonisolated let isSimulated = false

    let vault: VaultStore
    private let tunnel: TunnelController
    let gate: AuthorizationGate

    public init(vault: VaultStore, tunnel: TunnelController, gate: AuthorizationGate) {
        self.vault = vault
        self.tunnel = tunnel
        self.gate = gate
    }

    // MARK: VPNService

    public func profiles() throws -> [ProfileEntry] {
        do {
            return try vault.storedProfiles().map { ProfileEntry(profile: $0.profile, hasPassword: $0.sealedPassword != nil) }
        } catch {
            throw VPNServiceError.vaultUnavailable
        }
    }

    public func save(_ profile: VPNProfile, newPassword: Secret?) async throws {
        try await save(profile, newPassword: newPassword, authorization: nil)
    }

    /// Sunucu alanları şifre korunarak değişirse ya da kayıtlı parmak izi değişirse sistem onayı gerekir
    /// (`ProfileChangePolicy`; onay yardımcıda doğrulanır). Hak tanımı eksikse `setupIncomplete` olduğu gibi iletilir.
    public func save(_ profile: VPNProfile, newPassword: Secret?, authorization: Data?) async throws {
        var errors = ProfileValidator.validate(profile).errors
        if let newPassword, let issue = ProfileValidator.validatePassword(newPassword) { errors[.password] = issue.message }
        let existing: StoredProfile?
        do {
            existing = try vault.storedProfiles().first { $0.profile.id == profile.id }
        } catch {
            throw VPNServiceError.vaultUnavailable
        }
        if existing == nil, newPassword == nil { errors[.password] = "Şifre boş olamaz." }
        guard errors.isEmpty else { throw VPNServiceError.invalid(errors) }

        // Parmak izleri normalleşmiş (küçük harf) biçimde kaydedilir.
        var clean = profile
        clean.trustedCerts = ProfileValidator.validate(profile).profile?.trustedCerts ?? profile.trustedCerts

        var approvedRecord: StoredProfile?
        let passwordGiven = newPassword != nil
        if ProfileChangePolicy.requiresApproval(existing: existing?.profile, new: clean, newPasswordGiven: passwordGiven) {
            // Kayıtlı ad gösterilir: yeni adı istemci belirler, yanıltıcı olabilir.
            let shownName = existing?.profile.name ?? clean.name
            let prompt = "GateGlance, “\(shownName)” VPN profilinin sunucu ya da sertifika bilgisini değiştirmek istiyor. Yeni sunucu: \(clean.host):\(clean.port)."
            guard try await gate.verify(authorization, right: HelperServiceNames.sensitiveRight, prompt: prompt) else {
                throw VPNServiceError.authorizationRequired
            }
            // Onay yalnız sorulduğu andaki kayıt için geçerlidir.
            approvedRecord = existing
        }

        do {
            try vault.update { contents, crypto in
                let index = contents.profiles.firstIndex { $0.profile.id == clean.id }
                // Beklerken kayıt değişmiş olabilir: onay gerektiren değişiklik, onay sorulan kayıt için yazılır.
                let current = index.map { contents.profiles[$0] }
                // Beklerken silinen kayıt (şifresiz) yeniden doğmaz.
                if existing != nil, current == nil { throw VPNServiceError.notFound }
                if ProfileChangePolicy.requiresApproval(existing: current?.profile, new: clean, newPasswordGiven: passwordGiven) {
                    guard let approvedRecord, approvedRecord == current else { throw VPNServiceError.authorizationRequired }
                }
                let sealed = try newPassword.map { try crypto.seal($0, for: clean.id) }
                if let index {
                    contents.profiles[index].profile = clean
                    if let sealed { contents.profiles[index].sealedPassword = sealed }
                } else {
                    contents.profiles.append(StoredProfile(profile: clean, sealedPassword: sealed))
                }
            }
        } catch let error as VPNServiceError {
            throw error
        } catch {
            throw VPNServiceError.vaultUnavailable
        }
    }

    public func delete(id: UUID) async throws {
        do {
            try await tunnel.performIfIdle(profileID: id) {
                try vault.update { contents, _ in
                    guard let index = contents.profiles.firstIndex(where: { $0.profile.id == id }) else { throw VPNServiceError.notFound }
                    contents.profiles.remove(at: index)
                }
            }
        } catch let error as VPNServiceError {
            throw error
        } catch {
            throw VPNServiceError.vaultUnavailable
        }
    }

    public func connect(id: UUID) async throws {
        try await tunnel.connect(id: id)
    }

    public func disconnect() async {
        await tunnel.disconnect()
    }

    public func forceClose() async throws {
        try await tunnel.forceClose()
    }

    public func refresh() async {
        await tunnel.refresh()
    }

    public func helperInfo() async -> HelperInfo? {
        guard let kind = try? vault.keyKind() else { return nil }
        return HelperInfo(vaultKey: kind)
    }

    public func statusUpdates() async -> AsyncStream<TunnelStatus> {
        await tunnel.statusUpdates()
    }

    public func currentStatus() async -> TunnelStatus {
        await tunnel.status()
    }
}
