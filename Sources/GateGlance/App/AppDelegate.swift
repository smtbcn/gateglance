import AppKit
import GateGlanceCore
import GateGlanceSSH
import Network

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let settings: Settings
    private let isTestMode: Bool
    private let loginItem = LoginItem()
    private let model: VPNModel
    private let ssh: SSHModel
    private let activity: ActivityModel
    private let notifier: Notifier
    private var panel: PanelController?
    private var menuBar: MenuBarController?
    private var pathMonitor: NWPathMonitor?
    private var terminateSignal: DispatchSourceSignal?
    private var terminationReply: TerminationReply?

    /// Çıkışta oturum hizmetinin temizliği için en çok beklenen süre.
    static let sessionStopTimeout: Duration = .seconds(3)

    /// Test için: GATEGLANCE_DEFAULTS_SUITE ayrı bir tercih alanı kullanır (gerçek tercihlere dokunulmaz),
    /// GATEGLANCE_ALLOW_MULTIPLE=1 tek örnek korumasını atlar, GATEGLANCE_FAKE_SCENARIO sahte hizmetin
    /// senaryosunu seçer (success, wrongPassword, certificateChanged, dropsAfter, slowDisconnect, stuckDisconnect, external)
    /// ve iki örnek profil ile iki örnek sunucu (`sunucu1`, `sunucu2`) yükler.
    /// GATEGLANCE_TEST_SSH_HOME=<geçici klasör> yalnız bu test kipinde (taklit VPN ve sunucu hizmeti) anlamlıdır:
    /// gerçek oturum katmanı o klasördeki `.gateglance` ve `.ssh/config` ile çalışır, sunucular klasördeki
    /// `deneme-sunucular.json` dosyasından gelir. Gerçek ev klasörü reddedilir; yardımcıya bağlanılmaz.
    override init() {
        let environment = ProcessInfo.processInfo.environment
        let suite = environment["GATEGLANCE_DEFAULTS_SUITE"].flatMap { UserDefaults(suiteName: $0) }
        let scenarioName = environment["GATEGLANCE_FAKE_SCENARIO"]
        let scenario = scenarioName.flatMap { FakeScenario(rawValue: $0) } ?? .success
        isTestMode = suite != nil || scenarioName != nil
        settings = Settings(defaults: suite ?? .standard)
        notifier = Notifier(settings: settings, isTestMode: isTestMode)

        var seed: [(VPNProfile, Secret?)] = []
        if scenarioName != nil {
            seed = [
                (VPNProfile(name: "Ofis VPN", host: "vpn.example.com", username: "deneme"), Secret("deneme")),
                (VPNProfile(name: "Yedek VPN", host: "yedek.example.com", username: "deneme"), Secret("deneme")),
            ]
        }
        var service = AppDelegate.makeService(isTestMode: isTestMode, scenario: scenario, seed: seed)
        // Deneme kipinde gerçek hizmetin gecikmesi taklit edilebilir (tek tık denetimi için).
        if scenarioName != nil, let delay = environment["GATEGLANCE_FAKE_CONNECT_DELAY_MS"].flatMap(Int.init), delay > 0 {
            service = LatencyVPNService(
                base: service, delay: .milliseconds(delay), rejectConnect: environment["GATEGLANCE_FAKE_CONNECT_REJECT"] == "1"
            )
        }
        model = VPNModel(service: service, lastProfile: LastProfileStore(defaults: suite ?? .standard))
        let services = AppDelegate.makeSSHServices(
            vpn: service, isTestMode: isTestMode, testHome: environment["GATEGLANCE_TEST_SSH_HOME"], seedSamples: scenarioName != nil
        )
        ssh = SSHModel(servers: services.servers, sessions: services.sessions)
        // Deneme kipinde ana sayfa örnek kullanım ve hareketle dolar; gerçek kipte boş başlar.
        let sampling = scenarioName != nil && services.sessions is PreviewSSHSessionService
        if sampling { ssh.previewUsage = PreviewHome.usage }
        activity = ActivityModel(
            events: sampling
                ? PreviewHome.activity(vpnID: seed.first?.0.id, servers: PreviewHome.serverSeeds.map(\.server.id), now: Date()) : [],
            store: services.activityStore
        )
        ssh.bypassCheck = services.bypassCheck
        ssh.importer = services.importer
        if let refusal = services.refusal { ssh.reportSessionError(refusal) }
        model.registrar = services.registrar
        // Yardımcıyla yeniden bağlanma tek yoldan geçer (`VPNModel.retryHelper`): VPN profilleri ve sunucu listesi birlikte yenilenir.
        model.onHelperReconnected = { [weak ssh] in await ssh?.reload() }
        ssh.retryConnection = { [weak model] in model?.retryHelper() }
        super.init()
    }

    /// SSH tarafının hizmetleri.
    struct SSHServices {
        var servers: SSHServerService
        var sessions: SSHSessionService
        /// Yardımcının tanıtma hizmetiyle konuşan istemci (sürüm onayı). nil: kartta "Sürümü onayla" çıkmaz.
        var registrar: HelperRegistering?
        /// `~/.ssh/config` içinde sunucunun adresine giren anahtar var mı (salt okuma). nil: uyarı gösterilmez.
        var bypassCheck: (@Sendable ([SSHServerEntry]) async -> Set<UUID>)?
        /// Hizmet kurulurken belli olan sorun (reddedilen deneme klasörü); panelde gösterilir.
        var refusal: String?
        /// ssh ayarından içe aktarma. Gerçekte ev klasörünü okur, taklitte örnek liste verir.
        var importer: SSHImportService?
        /// Hareket kayıt dosyası; yalnız gerçek kipte. Deneme, test ve anlık görüntü kiplerinde nil (yalnız bellek).
        var activityStore: ActivityStore?
    }

    /// Gerçek kipte sunucu kayıtları VPN ile aynı XPC istemcisidir (yeniden bağlanma ikisini birlikte kapsar) ve oturum
    /// katmanı gerçek `~/.gateglance` ile `~/.ssh/config` üzerinde çalışır. Deneme kipinde bellekte çalışan sahte hizmet
    /// ve "Deneme kipi" rozeti; oturum katmanı taklittir. Tek istisna `testHome`: yalnız test kipinde ve yalnız taklit
    /// VPN ile gerçek oturum katmanı o klasörde çalışır (yardımcıya hiç bağlanılmaz).
    private static func makeSSHServices(vpn: VPNService, isTestMode: Bool, testHome: String?, seedSamples: Bool) -> SSHServices {
        if let client = vpn as? XPCVPNService {
            let configuration = SSHSessionConfiguration.standard()
            let manager = SSHSessionManager(configuration: configuration, serverService: client)
            let importer = SSHHomeImporter(home: configuration.homeDirectory, workDirectory: configuration.layout.base.path)
            return SSHServices(
                servers: client, sessions: manager, registrar: XPCHelperRegistrar(), bypassCheck: bypassCheck(manager), refusal: nil,
                importer: importer, activityStore: ActivityStore(path: configuration.layout.activityPath)
            )
        }
        var refusal: String?
        if isTestMode, let testHome, !testHome.isEmpty {
            switch testSessionServices(home: testHome) {
            case .success(let services): return services
            case .failure(let message): refusal = message
            }
        }
        return SSHServices(
            servers: FakeSSHServerService(seed: seedSamples ? PreviewHome.serverSeeds : []),
            sessions: PreviewSSHSessionService(), registrar: nil, bypassCheck: nil, refusal: refusal, importer: PreviewSSHImporter()
        )
    }

    private enum TestServicesResult {
        case success(SSHServices)
        case failure(String)
    }

    /// Deneme klasöründe gerçek oturum katmanı: klasör ve sunucu dosyası denetlenir, biri uymazsa taklide dönülür.
    private static func testSessionServices(home: String) -> TestServicesResult {
        let resolved: String
        switch SSHTestHome.validate(home, realHomes: SSHTestHome.currentRealHomes()) {
        case .success(let path): resolved = path
        case .failure(let rejection): return .failure(rejection.message)
        }
        let seeds: [FakeSSHServerService.Seed]
        do {
            seeds = try SSHTestServersFile.load(home: resolved)
        } catch let error as SSHTestServersFile.LoadError {
            return .failure(error.message)
        } catch {
            return .failure("Deneme sunucu dosyası okunamadı.")
        }
        let servers = FakeSSHServerService(seed: seeds)
        var configuration = SSHSessionConfiguration.standard()
        configuration.layout = SSHRunLayout(base: URL(fileURLWithPath: resolved).appendingPathComponent(".gateglance"))
        configuration.sshConfigPath = resolved + "/.ssh/config"
        configuration.homeDirectory = resolved
        let manager = SSHSessionManager(configuration: configuration, serverService: servers)
        let importer = SSHHomeImporter(home: resolved, workDirectory: resolved + "/.gateglance", confineToHome: true)
        return .success(SSHServices(
            servers: servers, sessions: manager, registrar: nil, bypassCheck: bypassCheck(manager), refusal: nil, importer: importer
        ))
    }

    /// Yalnız Şifreli sunucular için: `~/.ssh/config`te ya da varsayılan anahtar dosyalarında girişe yarayan anahtar var mı.
    private static func bypassCheck(_ manager: SSHSessionManager) -> @Sendable ([SSHServerEntry]) async -> Set<UUID> {
        { entries in
            Set(entries.filter { $0.server.mode == .prompt && manager.keyBypassPossible(for: $0.server) }.map(\.id))
        }
    }

    /// Yardımcı kuruluysa XPC istemcisi; değilse (ve test kipinde) sahte hizmet ve "Deneme kipi" satırı.
    private static func makeService(isTestMode: Bool, scenario: FakeScenario, seed: [(VPNProfile, Secret?)]) -> VPNService {
        if !isTestMode, HelperInstallation.isInstalled(),
           let requirement = HelperConnection.helperRequirement(),
           let client = XPCVPNService(requirement: requirement, authorizationProvider: { await HelperConnection.authorizationForm() }) {
            return client
        }
        return FakeVPNService(scenario: scenario, timings: .demo, seed: seed)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Aynı anda tek örnek: ikincisi sessizce kapanır.
        if ProcessInfo.processInfo.environment["GATEGLANCE_ALLOW_MULTIPLE"] != "1", let bundleID = Bundle.main.bundleIdentifier {
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .filter { $0 != NSRunningApplication.current }
            if !others.isEmpty {
                NSApp.terminate(nil)
                return
            }
        }
        NSApp.setActivationPolicy(.accessory)
        MainMenu.install(settingsTarget: self)
        observeTerminateSignal()

        let panel = PanelController(vpn: model, ssh: ssh, activity: activity, settings: settings, loginItem: loginItem)
        self.panel = panel
        // Model geri çağrıları (anahtar, sonuç ekranı, sunucu anahtarı değişimi) paneli gerekirse açıp ekranı gösterir.
        model.openEditor = { [weak panel] id in panel?.present { $0.showProfileEditor(for: id) } }
        ssh.openEditor = { [weak panel] id in panel?.present { $0.showServerEditor(for: id) } }
        ssh.openImport = { [weak panel] in panel?.present { $0.showImporter() } }
        ssh.onHostKeyChanged = { [weak panel] id in panel?.hostKeyChanged(id) }
        model.onConnected = { [weak self] in self?.notifier.requestAuthorizationIfNeeded() }
        model.onDropped = { [weak self] name in self?.notifier.notifyDropped(profileName: name) }
        model.onActivity = { [weak self] id, kind in self?.activity.record(ActivityEvent(subject: id, kind: kind, date: Date())) }
        ssh.onActivity = { [weak self] event in self?.activity.record(event) }
        Task { await activity.loadStored() }

        let menuBar = MenuBarController(model: model)
        menuBar.onClick = { [weak panel] in panel?.toggleFromStatusItem() }
        panel.anchorFrame = { [weak menuBar] in menuBar?.anchorFrame }
        self.menuBar = menuBar
        model.start()
        ssh.start()
        observeWakeAndNetwork()
        // Yalnız deneme kipinde (taklit hizmet): panele süreç içinden gerçek fare olayı yollayan denetimler.
        if model.isSimulated, ProcessInfo.processInfo.environment["GATEGLANCE_FAKE_SCENARIO"] != nil {
            switch ProcessInfo.processInfo.environment["GATEGLANCE_SELF_CHECK"] {
            case "panel-click":
                let check = PanelClickCheck(model: model, panel: panel)
                Task { @MainActor in await check.run() }
            case "panel-show":
                let check = PanelShowCheck(model: model, panel: panel)
                Task { @MainActor in await check.run() }
            default:
                break
            }
        }
    }

    /// Dock simgesine tıklanınca (panel açıkken uygulama Dock'tadır): panel açıksa öne gelir, kapalıysa açılır.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        panel?.reopen()
        return true
    }

    /// Cmd+Tab ya da Dock ile yeniden etkinleşince panel açıksa anahtar olur.
    func applicationDidBecomeActive(_ notification: Notification) {
        panel?.applicationActivated()
    }

    /// Ana menüdeki "Ayarlar…" (⌘,): panel açılır ve ayarlar ekranı gösterilir.
    @objc func showSettingsFromMenu(_ sender: Any?) {
        panel?.present { $0.showSettings() }
    }

    /// Uyanma ve ağ değişiminde yardımcıdan güncel durumu ister (süreç ve dışarıdan açık VPN yeniden denetlenir).
    private func observeWakeAndNetwork() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.refresh() }
        }
        let monitor = NWPathMonitor()
        let initial = InitialPathUpdate()
        monitor.pathUpdateHandler = { [weak self] _ in
            // İlk çağrı başlangıç durumudur.
            if initial.consume() { return }
            Task { @MainActor in self?.model.refresh() }
        }
        monitor.start(queue: DispatchQueue(label: "gateglance.path"))
        pathMonitor = monitor
    }

    /// `kill <pid>` (SIGTERM) de normal çıkış yolundan geçer: ana bağlantılar ve soket temizlenir.
    private func observeTerminateSignal() {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        // `terminate` iç içe bir olay döngüsü açar; ana kuyruğun kendi boşaltması içinden çağrılırsa `terminateLater`
        // bekleyişindeki görevler hiç çalışmaz. Bu yüzden zamanlayıcıyla (ana kuyruk dışından) çağrılır.
        source.setEventHandler { NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0) }
        source.resume()
        terminateSignal = source
    }

    /// Oturum hizmeti açıksa çıkış, hizmet temizlenene kadar (en çok `sessionStopTimeout`) bekler. Hizmet açılmadıysa
    /// (örneğin başka bir kopya soketi tutuyor) hemen çıkılır ve o kopyanın dosyalarına dokunulmaz.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if terminationReply != nil { return .terminateLater }
        let reply = TerminationReply()
        terminationReply = reply
        Task { @MainActor [ssh] in
            await ssh.stop()
            reply.send()
        }
        Task { @MainActor in
            try? await Task.sleep(for: Self.sessionStopTimeout)
            reply.send()
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        // VPN bağlantısına dokunulmaz: uygulama kapanınca tünel olduğu gibi kalır.
        menuBar?.remove()
    }
}

/// `terminateLater` yanıtının tam bir kez gönderilmesi için.
@MainActor
private final class TerminationReply {
    private var sent = false

    func send() {
        guard !sent else { return }
        sent = true
        NSApp.reply(toApplicationShouldTerminate: true)
    }
}

/// Ana menü. Uygulama yalnız menü çubuğundayken görünmez ama kısayolları (⌘C/V/X/A) panelde çalışır;
/// panel açıkken (`.regular`) menü çubuğunda görünür. "Küçült" ve "Kapat (⌘W)" yoktur: panel yalnız Esc ve simgeyle kapanır.
@MainActor
enum MainMenu {
    static func install(settingsTarget: AnyObject? = nil) {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "GateGlance")
        let settings = appMenu.addItem(withTitle: "Ayarlar…", action: #selector(AppDelegate.showSettingsFromMenu(_:)), keyEquivalent: ",")
        settings.target = settingsTarget
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "GateGlance'i gizle", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let others = appMenu.addItem(withTitle: "Diğerlerini gizle", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        others.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "GateGlance'ten çık", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Düzen")
        edit.addItem(withTitle: "Geri al", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Yinele", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Kes", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Kopyala", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Yapıştır", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Tümünü seç", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)

        let windowItem = NSMenuItem()
        let window = NSMenu(title: "Pencere")
        window.addItem(withTitle: "Tümünü öne getir", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        windowItem.submenu = window
        main.addItem(windowItem)

        NSApp.mainMenu = main
        NSApp.windowsMenu = window
    }
}

/// `NWPathMonitor`'ın başlangıçta bir kez çağırdığı geri çağrıyı atlamak için.
private final class InitialPathUpdate: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = true

    /// İlk çağrıda true, sonrakilerde false.
    func consume() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let was = pending
        pending = false
        return was
    }
}
