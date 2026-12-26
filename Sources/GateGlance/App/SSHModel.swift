import Combine
import Foundation
import GateGlanceCore
import GateGlanceSSH

/// Sunucu listesinin, sunucu formunun ve "Terminal bağlantısı" ayarının tek gerçek kaynağı.
/// `loginSecret` burada çağrılmaz: sırrı yalnız oturum katmanı ana bağlantıyı açarken ister.
@MainActor
final class SSHModel: ObservableObject {
    let servers: SSHServerService
    let sessions: SSHSessionService

    @Published private(set) var entries: [SSHServerEntry] = []
    @Published private(set) var states: [UUID: SSHSessionState] = [:]
    /// Liste okunamadı (kısa Türkçe); başarılı okumada kalkar.
    @Published private(set) var loadError: String?
    /// Oturum hizmeti (soket, ana bağlantılar) başlatılamadı.
    @Published private(set) var sessionError: String?
    /// Satır işleminin hatası (kip, erişim). Panel kapanınca ya da satırda yeni işlem başlayınca kalkar.
    @Published private(set) var rowNotices: [UUID: String] = [:]
    /// Hizmetten yanıt bekleyen satırlar (sistem onayı penceresi açık olabilir).
    @Published private(set) var busy: Set<UUID> = []
    /// "Anahtarla atlanabilir" uyarısı gereken Şifreli sunucular.
    @Published private(set) var bypassWarnings: Set<UUID> = []
    /// Sunucuların açık terminal oturumları (ana sayfa). Kaydı olmayan sunucu için kullanım bilinmiyor demektir.
    @Published private(set) var usage: [UUID: ServerUsage] = [:]
    /// Deneme kipinde: yüklenen listeden örnek kullanım üretir. Gerçek kipte nil.
    var previewUsage: (([SSHServerEntry]) -> [UUID: ServerUsage])?

    @Published private(set) var connector: SSHConnectorStatus?
    @Published private(set) var connectorBusy = false
    @Published private(set) var connectorError: String?
    /// Kur ya da kaldır için satır içi onay bekliyor.
    @Published var connectorPending: ConnectorAction?

    enum ConnectorAction: Equatable {
        case install, remove
    }

    /// "Bağlantıyı dene" sonuçları (tek satır) ve süren denemeler. Panel kapanınca sonuçlar atılır.
    @Published private(set) var tryResults: [UUID: SSHTryResult] = [:]
    @Published private(set) var trying: Set<UUID> = []
    /// Bu Mac'in ssh kayıtlarını okuyan hizmet (ev klasörü enjekte edilmiştir). nil: içe aktarma yok.
    var importer: SSHImportService?
    /// İçe aktarma ekranını açar.
    var openImport: () -> Void = {}

    /// nil: yeni sunucu.
    var openEditor: (UUID?) -> Void = { _ in }
    /// `~/.ssh/config` içinde sunucunun adresine giren bir anahtar var mı. Gerçek denetimi (salt okuma) takan taraf verir;
    /// dönen küme uyarılacak sunucuların kimlikleridir. Yoksa uyarı gösterilmez.
    var bypassCheck: (@Sendable ([SSHServerEntry]) async -> Set<UUID>)?

    /// "Yeniden dene" için: yardımcıya yeniden bağlanıp listeyi yeniler (VPN ile aynı bağlantı). Takılı değilse yalnız liste okunur.
    var retryConnection: (() -> Void)?
    /// Bir sunucunun anahtarı değişti: panelde sunucunun formu açılıp "Anahtarı al" akışı başlatılır. Aynı durum için bir kez çağrılır.
    var onHostKeyChanged: (UUID) -> Void = { _ in }

    private var streamTask: Task<Void, Never>?
    private var eventTask: Task<Void, Never>?
    /// Oturum katmanından gelen "girdi" ve "giriş engellendi" kayıtları.
    var onActivity: (ActivityEvent) -> Void = { _ in }
    private var usageTask: Task<Void, Never>?
    private var panelVisible = false
    private var sessionStart: Task<Void, Never>?
    private var started = false
    private var reloadGeneration = 0
    private var keyChanges = SSHHostKeyChangeTracker()
    /// Oturum hizmeti başarıyla başladı. Başlamadıysa (örneğin başka kopya soketi tutuyorsa) hizmete liste bildirilmez
    /// ve durdurulmaz: o kopyanın dosyalarına dokunulmasın.
    private(set) var sessionRunning = false

    var isSimulated: Bool { servers.isSimulated }

    init(servers: SSHServerService, sessions: SSHSessionService) {
        self.servers = servers
        self.sessions = sessions
    }

    /// Anlık görüntü için: hizmete bağlanmadan hazır durum.
    init(
        servers: SSHServerService, sessions: SSHSessionService, entries: [SSHServerEntry],
        states: [UUID: SSHSessionState] = [:], connector: SSHConnectorStatus? = nil,
        bypass: Set<UUID> = [], loadError: String? = nil, rowNotices: [UUID: String] = [:],
        busy: Set<UUID> = [], connectorError: String? = nil, connectorPending: ConnectorAction? = nil,
        sessionError: String? = nil, tryResults: [UUID: SSHTryResult] = [:], trying: Set<UUID> = [],
        usage: [UUID: ServerUsage] = [:]
    ) {
        self.usage = usage
        self.tryResults = tryResults
        self.trying = trying
        self.sessionError = sessionError
        self.servers = servers
        self.sessions = sessions
        self.entries = entries
        self.states = states
        self.connector = connector
        self.bypassWarnings = bypass
        self.loadError = loadError
        self.rowNotices = rowNotices
        self.busy = busy
        self.connectorError = connectorError
        self.connectorPending = connectorPending
    }

    // MARK: Başlangıç

    func start() {
        guard !started else { return }
        started = true
        let startup = Task { [weak self] in
            guard let self else { return }
            do {
                try await sessions.start()
                sessionRunning = true
            } catch {
                sessionError = SSHSessionText.startFailure(error)
            }
        }
        sessionStart = startup
        streamTask = Task { [weak self] in
            await startup.value
            guard let self else { return }
            await reload()
            await refreshConnector()
            eventTask = Task { [weak self] in
                guard let self else { return }
                for await event in await sessions.activityEvents() { onActivity(event) }
            }
            let stream = await sessions.stateUpdates()
            for await next in stream {
                states = next
                for id in keyChanges.update(next) { onHostKeyChanged(id) }
                // Sunucu durumu değişince (ana bağlantı açıldı ya da kapandı) oturum sayısı bir kez yenilenir.
                if panelVisible { Task { await refreshUsage() } }
            }
        }
    }

    /// Çıkışta çağrılır: oturum hizmeti açıksa ana bağlantıları, soketi ve geçici dosyaları temizler.
    /// Hizmet başlamadıysa hiçbir şey yapmaz.
    func stop() async {
        await sessionStart?.value  // açılış sürüyorsa bitmesi beklenir; yoksa arkada kalan soket ve süreçler temizlenemez
        guard sessionRunning else { return }
        sessionRunning = false
        streamTask?.cancel()
        eventTask?.cancel()
        usageTask?.cancel()
        await sessions.stop()
    }

    /// Hizmet kurulurken belli olan bir sorunu (ör. reddedilen deneme klasörü) panelde gösterir.
    func reportSessionError(_ text: String) {
        sessionError = text
    }

    func reload() async {
        reloadGeneration += 1
        let generation = reloadGeneration
        do {
            let loaded = try await servers.servers()
            guard generation == reloadGeneration else { return }
            let before = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            entries = loaded
            loadError = nil
            // Silinen sunucunun eski uyarıları ve durumları kalmasın.
            let ids = Set(loaded.map(\.id))
            rowNotices = rowNotices.filter { ids.contains($0.key) }
            usage = previewUsage?(loaded) ?? usage.filter { ids.contains($0.key) }
            if sessionRunning {
                await sessions.serversChanged(loaded)
                // Kaydı değişen sunucunun eski hata satırı kalmasın (ör. yeni anahtar onaylandı): sonraki bağlantıda yeniden denenir.
                for entry in loaded where before[entry.id] != nil && before[entry.id] != entry {
                    if case .failed? = states[entry.id] { await sessions.close(id: entry.id) }
                }
            }
            if let check = bypassCheck {
                let found = await check(loaded)
                if generation == reloadGeneration { bypassWarnings = found.intersection(ids) }
            }
        } catch {
            guard generation == reloadGeneration else { return }
            loadError = SSHPresentation.failureText(error, action: .load)
        }
    }

    // MARK: Oturum ölçümü

    /// Ölçüm aralığı: yalnız panel açıkken ve yalnız bilgi amaçlıdır.
    static let usageInterval: Duration = .seconds(2)

    /// Panel açıkken 2 sn'de bir yerel oturum sayısı ve programları okunur. Deneme kipinde (`previewUsage`) ölçüm yoktur.
    private func startUsagePolling() {
        guard previewUsage == nil, usageTask == nil else { return }
        usageTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await refreshUsage()
                try? await Task.sleep(for: Self.usageInterval)
            }
        }
    }

    /// Panel kapanınca ölçüm durur ve kullanım silinir (kapalıyken eski sayı gösterilmez).
    private func stopUsagePolling() {
        usageTask?.cancel()
        usageTask = nil
        if previewUsage == nil, !usage.isEmpty { usage = [:] }
    }

    func refreshUsage() async {
        guard panelVisible, previewUsage == nil else { return }
        let measured = await sessions.usage()
        // Ölçüm sürerken panel kapanmış olabilir.
        guard panelVisible else { return }
        let ids = Set(entries.map(\.id))
        let next = measured.filter { ids.contains($0.key) }
        if next != usage { usage = next }
    }

    func retryLoad() {
        if let retryConnection {
            retryConnection()
        } else {
            Task { await reload() }
        }
    }

    // MARK: Türetilmiş

    func entry(_ id: UUID?) -> SSHServerEntry? {
        guard let id else { return nil }
        return entries.first { $0.id == id }
    }

    /// Panel açılınca ve kapanınca çağrılır. Açılışta liste yenilenir (zamanlayıcı yok); kapanınca satır uyarıları atılır.
    /// Panel sonuç adımında kapandıysa o sunucuların deneme sonuçları (`keepingResultsFor`) yeniden açılınca da görünür.
    func setPanelVisible(_ visible: Bool, keepingResultsFor keep: Set<UUID> = []) {
        panelVisible = visible
        if visible {
            Task { await reload() }
            startUsagePolling()
        } else {
            stopUsagePolling()
            if !rowNotices.isEmpty { rowNotices = [:] }
            let kept = tryResults.filter { keep.contains($0.key) }
            if kept.count != tryResults.count { tryResults = kept }
        }
    }

    func dismissNotice(_ id: UUID) {
        rowNotices[id] = nil
    }

    // MARK: Satır eylemleri

    func setMode(_ id: UUID, to mode: SSHMode) {
        guard let entry = entry(id), entry.server.mode != mode, !busy.contains(id) else { return }
        if mode == .passwordless, let blocker = SSHPresentation.passwordlessBlocker(entry) {
            rowNotices[id] = blocker
            return
        }
        perform(id, action: .setMode) { [servers] in try await servers.setMode(id: id, mode: mode) }
    }

    func setAccess(_ id: UUID, enabled: Bool) {
        guard let entry = entry(id), entry.server.accessEnabled != enabled, !busy.contains(id) else { return }
        perform(id, action: .setAccess) { [servers] in try await servers.setAccess(id: id, enabled: enabled) }
    }

    private func perform(_ id: UUID, action: SSHPresentation.Action, _ operation: @escaping @Sendable () async throws -> Void) {
        rowNotices[id] = nil
        busy.insert(id)
        Task {
            defer { busy.remove(id) }
            do {
                try await operation()
            } catch {
                rowNotices[id] = SSHPresentation.failureText(error, action: action)
            }
            await reload()
        }
    }

    // MARK: Bağlantıyı dene

    /// Şifresiz: ana bağlantıyı açtırır. Şifreli: ulaşılabilirlik ve kayıtlı anahtarla eşleşme. Sunucuda komut çalıştırılmaz.
    func tryConnection(_ id: UUID) {
        guard let entry = entry(id), !trying.contains(id) else { return }
        trying.insert(id)
        tryResults[id] = nil
        Task {
            defer { trying.remove(id) }
            if entry.server.mode == .passwordless {
                tryResults[id] = SSHTryResult(state: await sessions.open(id: id))
            } else {
                let scan: Result<[SSHHostKey], Error>
                do { scan = .success(try await sessions.scanHostKeys(host: entry.server.host, port: entry.server.port)) } catch { scan = .failure(error) }
                tryResults[id] = SSHTryResult(scan: scan, stored: entry.server.hostKeys)
            }
        }
    }

    // MARK: Form eylemleri

    /// Kayıt başarısızsa hatayı çağırana fırlatır (ekran türüne göre gösterir). Başarıda liste yenilenir.
    func save(_ server: SSHServer, credentials: SSHCredentialChanges) async throws {
        try await servers.saveServer(server, credentials: credentials)
        await reload()
    }

    func delete(_ id: UUID) async throws {
        try await servers.deleteServer(id: id)
        await reload()
    }

    func scanHostKeys(host: String, port: Int) async throws -> [SSHHostKey] {
        try await sessions.scanHostKeys(host: host, port: port)
    }

    // MARK: Terminal bağlantısı

    func refreshConnector() async {
        connector = await sessions.connectorStatus()
    }

    func requestConnector(_ action: ConnectorAction) {
        guard !connectorBusy else { return }
        connectorError = nil
        connectorPending = action
    }

    func cancelConnector() {
        connectorPending = nil
    }

    /// Sonuç adımındaki "Kur": açıklama metni onay yerine geçer, ikinci onay sorulmaz.
    func installConnectorNow() {
        requestConnector(.install)
        confirmConnector()
    }

    /// Onaydan sonra çağrılır; onay verilmeden hiçbir şey yazılmaz.
    func confirmConnector() {
        guard let action = connectorPending, !connectorBusy else { return }
        connectorPending = nil
        connectorBusy = true
        connectorError = nil
        Task {
            defer { connectorBusy = false }
            do {
                switch action {
                case .install: try await sessions.installConnector()
                case .remove: try await sessions.removeConnector()
                }
            } catch {
                connectorError = SSHConnectorError.displayText(for: error, action: action == .install ? .installConnector : .removeConnector)
            }
            await refreshConnector()
        }
    }
}

/// Oturum hizmetinin (GateGlanceSSH) başlatma hatalarının kısa Türkçe metinleri. Yol ya da ham hata metni içermez.
enum SSHSessionText {
    static func startFailure(_ error: Error) -> String {
        guard let failure = error as? SSHSessionError else { return SSHPresentation.failureText(error, action: .start) }
        switch failure {
        case .alreadyRunning: return "GateGlance'in başka bir kopyası açık; terminal bağlantısı o kopyada çalışıyor."
        case .insecureDirectory: return "~/.gateglance klasörü güvenli değil. Sahibi siz olmalı, başkalarına izin verilmemeli."
        case .pathTooLong: return "Ev klasörünün yolu çok uzun; terminal bağlantısı başlatılamadı."
        case .socketUnavailable: return "Terminal bağlantı soketi açılamadı."
        }
    }
}
