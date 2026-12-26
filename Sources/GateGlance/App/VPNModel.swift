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
    @Published var notice: CardNotice?
    /// Anahtara basıldı, hizmet henüz yanıtlamadı: kart ve menü simgesi isteği hemen gösterir (`displayStatus`).
    /// Gerçek durum gelince, istek reddedilince ya da `OptimisticIntent.timeout` dolunca bırakılır.
    @Published private(set) var intent: OptimisticIntent?
    /// Kart içindeki kehribar uyarı satırı: kendi tünel açıkken başka bir VPN de görünüyorsa (dış VPN birlikte açık)
    /// tek cümle. nil: satır yok. Durumdan türetilen kaynak bağlanınca buradan beslenir.
    @Published var alongsideWarning: String?
    /// Denetim adresi art arda 3 kez yanıt vermedi (tünel açık sayılmaya devam eder).
    @Published private(set) var noResponse = false
    /// Ayarlar için: kasa anahtarının türü (yardımcı yoksa nil).
    @Published private(set) var helperInfo: HelperInfo?
    /// Kartta gösterilecek profil etkin değilken son kullanılan profilin kimliği.
    @Published private(set) var lastUsedID: UUID?
    /// Tünelin ppp arayüz sayaçları. Yalnız panel açıkken ve tünel açıkken ölçülür; okunamazsa nil.
    @Published private(set) var traffic: TrafficReading?
    /// Son bir dakikanın hız geçmişi (ana sayfadaki grafik). Ölçümle birlikte başlar ve durur.
    @Published private(set) var trafficHistory = TrafficHistory()
    /// Tünel açık ve panel açıkken sayaç art arda okunamadı: ana sayfa hız yerine "Trafik okunamadı" yazar.
    @Published private(set) var trafficUnreadable = false
    /// Süre metni için saat; dakika değişince güncellenir (her saniye değil).
    @Published private(set) var now = Date()

    /// Uygulamanın sürümünü yardımcıya tanıtan istemci; nil ise kartta "Sürümü onayla" gösterilmez.
    var registrar: HelperRegistering?
    @Published private(set) var registration: VersionRegistration = .idle

    /// nil: yeni profil.
    var openEditor: (UUID?) -> Void = { _ in }
    var onConnected: () -> Void = {}
    var onDropped: (String) -> Void = { _ in }
    /// Gerçekten açık bir tünelin açılması, kapanması ya da kopması ("Son hareketler" için).
    var onActivity: (UUID, ActivityEvent.Kind) -> Void = { _, _ in }
    /// Yardımcıyla bağlantı yeniden kurulup profiller okunduktan sonra çalışır (SSH sunucu listesi gibi aynı
    /// bağlantıyı kullanan hizmetler kendini burada yeniler). Yeniden bağlanan her yol `retryHelper` üzerinden geçer.
    var onHelperReconnected: () async -> Void = {}

    private var switchTarget: UUID?
    private var intentTimeout: Task<Void, Never>?
    /// Bağlanma isteği yoldayken kullanıcı kapattı: istek dönünce kapatılır.
    private var cancelAfterConnect = false
    private var streamTask: Task<Void, Never>?
    private var probeMonitor: ProbeMonitor?
    private var probingProfile: UUID?
    private let probe: @Sendable (String) async -> Bool
    private let lastProfile: LastProfileStore?
    private let interfaceReader: () -> [InterfaceRecord]
    private var meterTask: Task<Void, Never>?
    private var panelVisible = false
    private var retryingHelper = false
    private var failedReadings = 0
    private var eventDetector = VPNEventDetector()

    var isSimulated: Bool { service.isSimulated }
    private var helperInstalledOverride: Bool?
    /// Gerçek yardımcıya bağlı mı (anlık görüntüde zorlanabilir).
    var isHelperInstalled: Bool { helperInstalledOverride ?? !service.isSimulated }

    init(
        service: VPNService,
        lastProfile: LastProfileStore? = nil,
        interfaceReader: @escaping () -> [InterfaceRecord] = { SystemInterfaces.read() },
        probe: @escaping @Sendable (String) async -> Bool = { await TCPProbe.check(address: $0) }
    ) {
        self.service = service
        self.probe = probe
        self.lastProfile = lastProfile
        self.interfaceReader = interfaceReader
        lastUsedID = lastProfile?.id
    }

    /// Anlık görüntü için: hizmete bağlanmadan hazır durum.
    init(
        service: VPNService, entries: [ProfileEntry], status: TunnelStatus, noResponse: Bool = false,
        helperInfo: HelperInfo? = nil, helperInstalled: Bool? = nil,
        traffic: TrafficReading? = nil, trafficHistory: TrafficHistory = TrafficHistory(), trafficUnreadable: Bool = false,
        now: Date = Date(), lastUsedID: UUID? = nil,
        registrar: HelperRegistering? = nil, registration: VersionRegistration = .idle
    ) {
        self.service = service
        self.registrar = registrar
        self.registration = registration
        self.helperInfo = helperInfo
        self.helperInstalledOverride = helperInstalled
        self.probe = { _ in true }
        self.lastProfile = nil
        self.interfaceReader = { [] }
        self.entries = entries
        self.status = status
        self.noResponse = noResponse
        self.traffic = traffic
        self.trafficHistory = trafficHistory
        self.trafficUnreadable = trafficUnreadable
        self.now = now
        self.lastUsedID = lastUsedID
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
            // Yardımcı yanıt verdi: eski "ulaşılamadı" uyarısı geçersiz.
            if notice?.isHelperUnavailable == true { notice = nil }
        } catch let error as VPNServiceError {
            notice = .service(error)
        } catch {
            notice = .text("Profiller okunamadı.")
        }
    }

    // MARK: Türetilmiş

    func entry(_ id: UUID?) -> ProfileEntry? {
        guard let id else { return nil }
        return entries.first { $0.id == id }
    }

    /// Profil satırının durumu: yalnız etkin profil durumu taşır.
    func state(for id: UUID) -> TunnelState {
        let shown = displayStatus
        if shown.state == .external { return .off }
        return shown.profileID == id ? shown.state : .off
    }

    /// Kartın, profil satırlarının ve menü simgesinin gösterdiği durum: gerçek durum + yoldaki istek.
    var displayStatus: TunnelStatus { intent?.display(over: status) ?? status }

    /// Durum kartının gösterdiği profil.
    var cardEntry: ProfileEntry? {
        CardPresentation.subject(entries: entries, active: displayStatus.profileID, lastUsed: lastUsedID)
    }

    var cardText: CardText {
        CardPresentation.text(
            status: displayStatus, noResponse: noResponse, hasProfiles: !entries.isEmpty, hasPassword: cardEntry?.hasPassword ?? false,
            helperInstalled: isHelperInstalled
        )
    }

    /// Menü çubuğu simgesinin erişilebilirlik etiketi ve araç ipucu.
    var summary: String {
        StatusPresentation.summary(status: displayStatus, entries: entries, noResponse: noResponse)
    }

    var iconKind: StatusIconKind {
        StatusPresentation.iconKind(status: displayStatus, noResponse: noResponse, hasProfiles: !entries.isEmpty)
    }

    // MARK: Eylemler

    /// Anahtar: karar kullanıcının gördüğü duruma (`displayStatus`) göre verilir; yoldaki istek de sayılır.
    func setOn(_ on: Bool, for id: UUID) {
        guard let entry = entry(id) else { return }
        let shown = displayStatus
        if !on {
            pendingSwitch = nil
            if case .connect = intent {
                // Bağlanma isteği henüz dönmedi: kart hemen kapalı görünür, istek dönünce kapatılır.
                cancelAfterConnect = true
                begin(.disconnect)
                return
            }
            disconnect()
            return
        }
        notice = nil
        if !entry.hasPassword {
            openEditor(id)
            return
        }
        switch shown.state {
        case .external:
            notice = .service(.externalActive)
        case .disconnecting:
            break
        case .connecting, .on:
            if shown.profileID != id { pendingSwitch = id }
        case .failed(let failure) where shown.profileID == id:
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
        remember(id)
        cancelAfterConnect = false
        begin(.connect(id))
        Task {
            do {
                try await service.connect(id: id)
                if cancelAfterConnect {
                    cancelAfterConnect = false
                    await service.disconnect()
                }
            } catch let error as VPNServiceError {
                // Ret: kart gerçek duruma döner, neden yazılır.
                cancelAfterConnect = false
                end(.connect(id))
                notice = .service(error)
            } catch {
                cancelAfterConnect = false
                end(.connect(id))
                notice = .text("Bağlanılamadı.")
            }
        }
    }

    func disconnect() {
        if status.state == .connecting || status.state.isOn { begin(.disconnect) }
        Task { await service.disconnect() }
    }

    // MARK: İyimser durum

    private func begin(_ next: OptimisticIntent) {
        intent = next
        intentTimeout?.cancel()
        intentTimeout = Task { [weak self] in
            try? await Task.sleep(for: OptimisticIntent.timeout)
            guard !Task.isCancelled else { return }
            self?.end(next)
        }
    }

    /// Yalnız hâlâ aynı istek bekliyorsa bırakır (sonra gelen isteğe dokunmaz).
    private func end(_ finished: OptimisticIntent) {
        guard intent == finished else { return }
        intent = nil
        intentTimeout?.cancel()
        intentTimeout = nil
    }

    /// Kapanmayan süreci SIGKILL ile sonlandırır; rotalar geri alınmaz.
    func forceClose() {
        pendingForceClose = false
        Task {
            do {
                try await service.forceClose()
            } catch let error as VPNServiceError {
                notice = .service(error)
            } catch {
                notice = .text("Zorla kapatılamadı.")
            }
        }
    }

    /// Uyanma ve ağ değişiminde yardımcıdan güncel durumu ister.
    func refresh() {
        Task { await service.refresh() }
    }

    /// Yardımcıyla bağlantıyı yeniden kurar, durumu ve profil listesini yeniler. VPN bağlamaz.
    func retryHelper() {
        guard !retryingHelper else { return }
        retryingHelper = true
        // Yeniden bağlanınca gelen ilk durum hareket sayılmaz.
        eventDetector.rebase()
        Task {
            defer { retryingHelper = false }
            if await service.reconnect() {
                await reload()  // Başarılıysa "ulaşılamadı" uyarısını da kaldırır.
                await loadHelperInfo()
                await onHelperReconnected()
            } else {
                notice = .service(.helperUnavailable)
            }
        }
    }

    /// Yardımcı kurulu ama bağlantıyı reddediyor ya da çalışmıyor: sürümü onaylatma seçeneği sunulur.
    var canRegisterVersion: Bool { registrar != nil && isHelperInstalled }

    /// Uygulamanın bu sürümünü yardımcıya tanıttırır (sistem onayı istenir), sonra bağlantıyı yeniden dener.
    func registerVersion() {
        guard let registrar, registration != .working else { return }
        registration = .working
        Task {
            do {
                try await registrar.register()
                registration = .idle
                retryHelper()
            } catch {
                registration = .failed(Self.registrationFailureText(error))
            }
        }
    }

    static func registrationFailureText(_ error: Error) -> String {
        let detail = (error as? HelperRegistrationError)?.message ?? (error as? VPNServiceError)?.message
        guard let detail else { return "Sürüm onaylanamadı." }
        return "Sürüm onaylanamadı. " + detail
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
                notice = .service(error)
            } catch {
                notice = .text("Parmak izi kaydedilemedi.")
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
        if let event = eventDetector.observe(next) { onActivity(event.subject, event.kind) }
        let previous = status
        guard next != previous else { return }
        if let intent, intent.isSettled(by: next, previous: previous) { end(intent) }
        status = next
        if next.state != previous.state {
            pendingTrust = false
            pendingForceClose = false
        }
        if let id = next.profileID, next.state != .external, next.state != .off { remember(id) }
        updateProbe()
        updateMeter()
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

    // MARK: Son kullanılan profil

    private func remember(_ id: UUID) {
        guard lastUsedID != id else { return }
        lastUsedID = id
        lastProfile?.save(id)
    }

    // MARK: Sayaçlar

    /// Panel açılınca ve kapanınca çağrılır. Panel kapalıyken ölçüm yapılmaz, zamanlayıcı çalışmaz.
    func setPanelVisible(_ visible: Bool) {
        panelVisible = visible
        if visible { now = Date() }
        updateMeter()
    }

    private func updateMeter() {
        guard panelVisible, status.state.isOn else {
            meterTask?.cancel()
            meterTask = nil
            if traffic != nil { traffic = nil }
            // Ölçüm durunca geçmiş de atılır: eski hızlar bir sonraki açılışta görünmez.
            if trafficHistory != TrafficHistory() { trafficHistory = TrafficHistory() }
            if trafficUnreadable { trafficUnreadable = false }
            failedReadings = 0
            return
        }
        guard meterTask == nil else { return }
        if service.isSimulated, case .on(let since) = status.state { seedSimulatedHistory(since: since) }
        sampleTraffic()
        meterTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2), tolerance: .milliseconds(500))
                if Task.isCancelled { return }
                self?.sampleTraffic()
            }
        }
    }

    /// Deneme kipinde sahte sayaç zamanın işlevidir; grafik ilk açılışta da dolu görünsün diye son dakika önceden hesaplanır.
    private func seedSimulatedHistory(since: Date) {
        let current = Date()
        var history = TrafficHistory()
        for ago in stride(from: TrafficHistory.window, to: 0, by: -2) {
            let time = current.addingTimeInterval(-ago)
            history.add(SimulatedTraffic.reading(since: since, now: time), at: time)
        }
        trafficHistory = history
    }

    private func sampleTraffic() {
        guard case .on(let since) = status.state else { return }
        let current = Date()
        let reading: TrafficReading?
        if service.isSimulated {
            reading = SimulatedTraffic.reading(since: since, now: current)
        } else if let record = TunnelInterface.select(interfaceReader()) {
            // Arayüz tünelle birlikte doğar; sayaçlar 64 bittir, toplama gerekmez.
            reading = TrafficReading(received: record.bytesIn, sent: record.bytesOut)
        } else {
            reading = nil
        }
        if traffic != reading { traffic = reading }
        recordHistory(reading, at: current)
        if TrafficFormat.duration(since: since, now: current) != TrafficFormat.duration(since: since, now: now) { now = current }
    }

    /// Okunamayan sayaç geçmişi sıfırlar; "okunamadı" ancak art arda ikinci başarısızlıkta söylenir (tünel arayüzü
    /// bağlanır bağlanmaz henüz görünmeyebilir).
    private func recordHistory(_ reading: TrafficReading?, at time: Date) {
        guard let reading else {
            failedReadings += 1
            if trafficHistory != TrafficHistory() { trafficHistory = TrafficHistory() }
            if failedReadings >= 2, !trafficUnreadable { trafficUnreadable = true }
            return
        }
        failedReadings = 0
        if trafficUnreadable { trafficUnreadable = false }
        var next = trafficHistory
        next.add(reading, at: time)
        trafficHistory = next
    }
}
