import Combine
import Foundation
import GateGlanceCore

/// Arayüzün tek gerçek kaynağı: hizmetten gelen profil listesi ve tünel durumu.
@MainActor
final class VPNModel: ObservableObject {
    let service: VPNService

    @Published private(set) var entries: [ProfileEntry] = []
    @Published private(set) var status: TunnelStatus = .off
    /// Başka profil açıkken seçilen hedef; kullanıcı onaylayana kadar bekler.
    @Published var pendingSwitch: UUID?
    /// "Yeni sertifikaya güven" için satır içi onay.
    @Published var pendingTrust = false
    @Published var notice: String?

    /// nil: yeni profil.
    var openEditor: (UUID?) -> Void = { _ in }
    var onConnected: () -> Void = {}
    var onDropped: (String) -> Void = { _ in }

    private var switchTarget: UUID?
    private var streamTask: Task<Void, Never>?

    var isSimulated: Bool { service.isSimulated }

    init(service: VPNService) {
        self.service = service
    }

    /// Anlık görüntü için: hizmete bağlanmadan hazır durum.
    init(service: VPNService, entries: [ProfileEntry], status: TunnelStatus) {
        self.service = service
        self.entries = entries
        self.status = status
    }

    func start() {
        guard streamTask == nil else { return }
        streamTask = Task { [weak self] in
            guard let self else { return }
            await reload()
            let stream = await service.statusUpdates()
            for await next in stream { apply(next) }
        }
    }

    func reload() async {
        entries = await service.profiles()
    }

    // MARK: Türetilmiş

    var defaultEntry: ProfileEntry? { entries.first { $0.profile.isDefault } ?? entries.first }

    func entry(_ id: UUID?) -> ProfileEntry? {
        guard let id else { return nil }
        return entries.first { $0.id == id }
    }

    /// Profil satırının durumu: yalnız etkin profil durumu taşır.
    func state(for id: UUID) -> TunnelState {
        if status.state == .external { return .off }
        return status.profileID == id ? status.state : .off
    }

    /// Menü çubuğu simgesinin erişilebilirlik etiketi ve araç ipucu.
    var summary: String {
        if status.state == .external { return "GateGlance: başka bir VPN açık" }
        guard let name = (entry(status.profileID) ?? defaultEntry)?.profile.name else { return "GateGlance: profil yok" }
        let word: String
        switch status.state {
        case .off: word = "kapalı"
        case .connecting: word = "açılıyor"
        case .on: word = "açık"
        case .disconnecting: word = "kapanıyor"
        case .dropped: word = "koptu"
        case .failed(let failure): word = "hata, \(failure.shortName)"
        case .external: word = "açık"
        }
        return "GateGlance: \(name) \(word)"
    }

    // MARK: Menü çubuğu tıklaması

    func performClick() -> ClickAction {
        let action = ClickAction.decide(
            state: status.state, hasProfile: defaultEntry != nil, defaultHasPassword: defaultEntry?.hasPassword ?? false
        )
        switch action {
        case .connect:
            if let entry = defaultEntry { connect(entry.id) }
        case .disconnect:
            disconnect()
        case .showPanel, .newProfile, .nothing:
            break
        }
        return action
    }

    // MARK: Eylemler

    func setOn(_ on: Bool, for id: UUID) {
        guard let entry = entry(id) else { return }
        if !on {
            pendingSwitch = nil
            disconnect()
            return
        }
        notice = nil
        if !entry.hasPassword {
            openEditor(id)
            return
        }
        switch status.state {
        case .external:
            notice = VPNServiceError.externalActive.message
        case .disconnecting:
            break
        case .connecting, .on:
            if status.profileID != id { pendingSwitch = id }
        case .failed(let failure) where status.profileID == id:
            switch failure {
            case .wrongPassword: openEditor(id)  // Aynı şifreyle yeniden denenmez.
            case .certificateChanged, .otpRequired, .helperMissing: break
            case .unreachable, .alreadyRunning, .other: connect(id)
            }
        case .off, .dropped, .failed:
            connect(id)
        }
    }

    func connect(_ id: UUID) {
        notice = nil
        Task {
            do {
                try await service.connect(id: id)
            } catch let error as VPNServiceError {
                notice = error.message
            } catch {
                notice = "Bağlanılamadı."
            }
        }
    }

    func disconnect() {
        Task { await service.disconnect() }
    }

    func confirmSwitch() {
        guard let target = pendingSwitch else { return }
        pendingSwitch = nil
        switchTarget = target
        disconnect()
    }

    func cancelSwitch() { pendingSwitch = nil }

    /// Eski parmak izi yerine sunucunun gösterdiği yeniyi kaydeder ve yeniden bağlanır.
    func trustNewCertificate() {
        guard case .failed(.certificateChanged(_, let new?)) = status.state,
              let id = status.profileID, var profile = entry(id)?.profile else { return }
        pendingTrust = false
        profile.trustedCerts = [new]
        Task {
            do {
                try await service.save(profile, newPassword: nil)
                await reload()
                try await service.connect(id: id)
            } catch let error as VPNServiceError {
                notice = error.message
            } catch {
                notice = "Parmak izi kaydedilemedi."
            }
        }
    }

    func setDefault(_ id: UUID) {
        Task {
            try? await service.setDefault(id: id)
            await reload()
        }
    }

    func save(_ profile: VPNProfile, password: Secret?) async throws {
        try await service.save(profile, newPassword: password)
        await reload()
    }

    func delete(_ id: UUID) async throws {
        try await service.delete(id: id)
        await reload()
    }

    // MARK: Durum akışı

    private func apply(_ next: TunnelStatus) {
        let previous = status
        guard next != previous else { return }
        status = next
        if next.state != previous.state { pendingTrust = false }
        if case .on = next.state, !previous.state.isOn { onConnected() }
        if previous.state.isOn, next.state == .dropped {
            onDropped((entry(next.profileID) ?? defaultEntry)?.profile.name ?? "VPN")
        }
        if next.state == .off, let target = switchTarget {
            switchTarget = nil
            connect(target)
        }
    }
}
