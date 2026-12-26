import AppKit
import GateGlanceCore
import Network

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let settings: Settings
    private let isTestMode: Bool
    private let loginItem = LoginItem()
    private let model: VPNModel
    private let ssh: SSHModel
    private let notifier: Notifier
    private var windows: WindowCoordinator?
    private var menuBar: MenuBarController?
    private var pathMonitor: NWPathMonitor?

    /// Test için: GATEGLANCE_DEFAULTS_SUITE ayrı bir tercih alanı kullanır (gerçek tercihlere dokunulmaz),
    /// GATEGLANCE_ALLOW_MULTIPLE=1 tek örnek korumasını atlar, GATEGLANCE_FAKE_SCENARIO sahte hizmetin
    /// senaryosunu seçer (success, wrongPassword, certificateChanged, dropsAfter, slowDisconnect, stuckDisconnect, external)
    /// ve iki örnek profil ile iki örnek sunucu (`sunucu1`, `sunucu2`) yükler.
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
        model = VPNModel(
            service: AppDelegate.makeService(isTestMode: isTestMode, scenario: scenario, seed: seed),
            lastProfile: LastProfileStore(defaults: suite ?? .standard)
        )
        let services = AppDelegate.makeSSHServices(isTestMode: isTestMode, seedSamples: scenarioName != nil)
        ssh = SSHModel(servers: services.servers, sessions: services.sessions)
        ssh.bypassCheck = services.bypassCheck
        model.registrar = services.registrar
        super.init()
    }

    /// SSH tarafının hizmetleri. Bu tek yer gerçek hizmetlerin takılacağı yerdir.
    struct SSHServices {
        var servers: SSHServerService
        var sessions: SSHSessionService
        /// Yardımcının tanıtma hizmetiyle konuşan istemci (sürüm onayı). nil: kartta "Sürümü onayla" çıkmaz.
        var registrar: HelperRegistering?
        /// `~/.ssh/config` içinde sunucunun adresine giren anahtar var mı (salt okuma). nil: uyarı gösterilmez.
        var bypassCheck: (@Sendable ([SSHServerEntry]) async -> Set<UUID>)?
    }

    // TAKILACAK (2a): yardımcı kuruluysa ve test kipinde değilse buraya gerçek hizmetler konur:
    //   servers: XPC istemcisi (SSHServerService), sessions: GateGlanceSSH oturum katmanı (SSHSessionService),
    //   registrar: HelperRegistrationClient (HelperRegistering), bypassCheck: anahtar uyarısı denetimi.
    // Şimdilik yalnız yerel taklitler var; Sunucular grubunda eklenenler kalıcı olmaz ve "Deneme kipi" rozeti görünür.
    private static func makeSSHServices(isTestMode: Bool, seedSamples: Bool) -> SSHServices {
        SSHServices(
            servers: PreviewSSHServerService(seed: seedSamples ? PreviewSSHSamples.entries() : []),
            sessions: PreviewSSHSessionService(),
            registrar: nil,
            bypassCheck: nil
        )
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
        MainMenu.install()

        let windows = WindowCoordinator(vpn: model, ssh: ssh, settings: settings, loginItem: loginItem)
        self.windows = windows
        model.openEditor = { [weak windows] id in windows?.showEditor(for: id) }
        ssh.openEditor = { [weak windows] id in windows?.showServerEditor(for: id) }
        model.onConnected = { [weak self] in self?.notifier.requestAuthorizationIfNeeded() }
        model.onDropped = { [weak self] name in self?.notifier.notifyDropped(profileName: name) }

        let menuBar = MenuBarController(model: model, ssh: ssh)
        menuBar.actions = PanelActions(
            editProfile: { [weak windows] id in windows?.showEditor(for: id) },
            editServer: { [weak windows] id in windows?.showServerEditor(for: id) },
            openSettings: { [weak windows] in windows?.showSettings() },
            quit: { NSApp.terminate(nil) }
        )
        self.menuBar = menuBar
        model.start()
        ssh.start()
        observeWakeAndNetwork()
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

    func applicationWillTerminate(_ notification: Notification) {
        // VPN bağlantısına dokunulmaz: uygulama kapanınca tünel olduğu gibi kalır.
        menuBar?.remove()
    }
}

/// Menü çubuğu uygulamasında da Cmd+C/V/X/A ve Cmd+W çalışsın diye asgari ana menü.
@MainActor
enum MainMenu {
    static func install() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "GateGlance")
        appMenu.addItem(withTitle: "GateGlance'ten çık", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Düzen")
        edit.addItem(withTitle: "Geri Al", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Yinele", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Kes", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Kopyala", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Yapıştır", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Tümünü Seç", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)

        let windowItem = NSMenuItem()
        let window = NSMenu(title: "Pencere")
        window.addItem(withTitle: "Kapat", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = window
        main.addItem(windowItem)

        NSApp.mainMenu = main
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
