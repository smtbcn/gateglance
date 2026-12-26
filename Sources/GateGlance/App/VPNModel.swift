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
    /// Kapanmayan tünel için "Zorla kapat" onayı.
    @Published var pendingForceClose = false
    @Published var notice: String?
    /// Denetim adresi art arda 3 kez yanıt vermedi (tünel açık sayılmaya devam eder).
    @Published private(set) var noResponse = false
    /// Ayarlar için: kasa anahtarının türü (yardımcı yoksa nil).
    @Published private(set) var helperInfo: HelperInfo?

    /// nil: yeni profil.
    var openEditor: (UUID?) -> Void = { _ in }
    var onConnected: () -> Void = {}
    var onDropped: (String) -> Void = { _ in }

    private var switchTarget: UUID?
    private var streamTask: Task<Void, Never>?
    private var probeMonitor: ProbeMonitor?
    private var probingProfile: UUID?
    private let probe: @Sendable (String) async -> Bool

    var isSimulated: Bool { service.isSimulated }
    private var helperInstalledOverride: Bool?
    /// Gerçek yardımcıya bağlı mı (anlık görüntüde zorlanabilir).
    var isHelperInstalled: Bool { helperInstalledOverride ?? !service.isSimulated }

    init(service: VPNService, probe: @escaping @Sendable (String) async -> Bool = { await TCPProbe.check(address: $0) }) {
        self.service = service
        self.probe = probe
    }

    /// Anlık görüntü için: hizmete bağlanmadan hazır durum.
    init(
        service: VPNService, entries: [ProfileEntry], status: TunnelStatus, noResponse: Bool = false,
        helperInfo: HelperInfo? = nil, helperInstalled: Bool? = nil
    ) {
        self.service = service
        self.helperInfo = helperInfo
        self.helperInstalledOverride = helperInstalled
        self.probe = { _ in true }
        self.entries = entries
        self.status = status
        self.noResponse = noResponse
    }

    func loadHelperInfo() async {
        if let info = await service.helperInfo() { helperInfo = info }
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
        do {
            entries = try await service.profiles()
        } catch let error as VPNServiceError {
            notice = error.message
        } catch {
            notice = "Profiller okunamadı."
        }
    }

    // MARK: Türetilmiş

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
        StatusPresentation.summary(status: status, entries: entries, noResponse: noResponse)
    }

    var iconKind: StatusIconKind {
        StatusPresentation.iconKind(status: status, noResponse: noResponse, hasProfiles: !entries.isEmpty)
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

    /// Kapanmayan süreci SIGKILL ile sonlandırır; rotalar geri alınmaz.
    func forceClose() {
        pendingForceClose = false
        Task {
            do {
                try await service.forceClose()
            } catch let error as VPNServiceError {
                notice = error.message
            } catch {
                notice = "Zorla kapatılamadı."
            }
        }
    }

    /// Uyanma ve ağ değişiminde yardımcıdan güncel durumu ister.
    func refresh() {
        Task { await service.refresh() }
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
        if next.state != previous.state {
            pendingTrust = false
            pendingForceClose = false
        }
        updateProbe()
        if case .on = next.state, !previous.state.isOn { onConnected() }
        if previous.state.isOn, next.state == .dropped {
            onDropped(entry(next.profileID)?.profile.name ?? "VPN")
        }
        if next.state == .off, let target = switchTarget {
            switchTarget = nil
            connect(target)
        }
    }

    // MARK: Canlılık denetimi

    /// Tünel açıkken ve profilde denetim adresi varsa TCP denemesini uygulama yapar (root değil).
    private func updateProbe() {
        guard status.state.isOn, let id = status.profileID, let address = entry(id)?.profile.probeAddress else {
            if probingProfile != nil || noResponse {
                probingProfile = nil
                let monitor = probeMonitor
                noResponse = false
                Task { await monitor?.stop() }
            }
            return
        }
        guard probingProfile != id else { return }
        probingProfile = id
        let monitor = probeMonitor ?? ProbeMonitor(probe: probe, onChange: { [weak self] value in
            Task { @MainActor in self?.noResponse = value }
        })
        probeMonitor = monitor
        Task { await monitor.start(address: address) }
    }
}
