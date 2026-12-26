import AppKit
import GateGlanceCore
import SwiftUI

/// Panelin penceresi: kenarlıksız, yuvarlak köşeli, gölgeli tek pencere. Esc'i pencere kendisi yakalar (alan düzenleyicisinde
/// işaretli metin varsa, yani bir giriş yöntemi yazıyorsa Esc ona gider).
final class PanelWindow: FocusRinglessWindow {
    /// Esc basıldı (tekrar eden olaylar atılır).
    var onEscape: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53,
           event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
            if (firstResponder as? NSTextView)?.hasMarkedText() == true {
                super.sendEvent(event)
            } else if !event.isARepeat {
                onEscape?()
            }
            return
        }
        super.sendEvent(event)
    }
}

/// Menü simgesinin açtığı tek geniş panelin penceresi ve yaşam döngüsü. Açıkken uygulama Dock'ta ve Cmd+Tab'da görünür
/// (`.regular`), kapanınca yeniden yalnız menü çubuğundadır (`.accessory`). Panel yalnız Esc ve simgeye tıklamayla kapanır;
/// dışarı tıklamak, başka uygulamaya geçmek, dosya seçici ve yönetici onayı onu kapatmaz.
/// Ne gösterileceği `PanelNavigator`'dadır; kapanma isteği oraya sorulur (kaydedilmemiş form varsa soru kartı).
@MainActor
final class PanelController: NSObject {
    let navigator: PanelNavigator
    private let vpn: VPNModel
    private let ssh: SSHModel
    private let settings: Settings
    private let loginItem: LoginItem
    private var screenObserver: NSObjectProtocol?

    private(set) var window: PanelWindow?
    /// Panel açık mı (mantıksal): ⌘H ile uygulama gizlenince pencere görünmez olur ama panel açık sayılır.
    private(set) var isOpen = false

    /// Menü simgesinin ekran çerçevesi; panel bunun altına yerleşir. nil: ekran ortası.
    var anchorFrame: () -> NSRect? = { nil }
    var onVisibilityChange: ((Bool) -> Void)?

    init(vpn: VPNModel, ssh: SSHModel, activity: ActivityModel? = nil, settings: Settings, loginItem: LoginItem) {
        self.vpn = vpn
        self.ssh = ssh
        self.settings = settings
        self.loginItem = loginItem
        navigator = PanelNavigator(vpn: vpn, ssh: ssh, activity: activity ?? ActivityModel())
        super.init()
        navigator.closePanel = { [weak self] in self?.hide() }
        navigator.pickKeyFile = { [weak self] directory in await self?.pickKeyFile(startingIn: directory) }
        navigator.settingsOpened = { [weak loginItem] in loginItem?.refresh() }
        // Ekran düzeni (çözünürlük, ekran takma/çıkarma) değişince panel yeniden yerleşir.
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.relayout() }
        }
    }

    // MARK: Açma, kapama

    /// Menü simgesine tıklama: tek olayda aç ya da kapat. ⌘H ile gizlenmişse kapatmaz, geri getirir.
    func toggleFromStatusItem() {
        guard isOpen else {
            show()
            return
        }
        if NSApp.isHidden {
            NSApp.unhide(nil)
            bringToFront()
            return
        }
        requestClose()
    }

    /// Kapanma isteği (menü simgesi): açık sayfa (dosya seçici) varsa yok sayılır ve panel öne gelir; yoksa gezgine sorulur.
    func requestClose() {
        if window?.attachedSheet != nil {
            bringToFront()
            return
        }
        navigator.requestClose()
    }

    func show() {
        guard !isOpen else {
            bringToFront()
            return
        }
        isOpen = true
        // Her açılış ana sayfadan başlar; kaydedilmemiş form, süren iş ya da sonuç adımı varsa o ekranda kalınır.
        navigator.panelWillOpen()
        let window = makeWindow()
        self.window = window
        place(window)
        // Fareyle açılınca odak halkası gizli başlar; klavye (Tab) ile açılır. Klavye ya da VoiceOver ile açıldıysa
        // (olay fare değilse) halka görünür kalır.
        let byMouse = [.leftMouseUp, .rightMouseUp, .leftMouseDown, .rightMouseDown].contains(NSApp.currentEvent?.type)
        if byMouse { KeyboardFocusVisibility.shared.reset() }
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        KeyboardFocusVisibility.shared.revealWindow = window
        vpn.setPanelVisible(true)
        ssh.setPanelVisible(true)
        onVisibilityChange?(true)
    }

    /// Paneli gerçekten kapatır. Formun sırları temizlenir, içerik atılır; kaydedilmemiş ya da süren iş varsa yeniden
    /// açılışta o ekranda sürer, yoksa ana sayfadan başlanır.
    func hide() {
        guard isOpen else { return }
        isOpen = false
        navigator.panelDidClose()
        KeyboardFocusVisibility.shared.revealWindow = nil
        window?.onEscape = nil
        window?.orderOut(nil)
        window = nil
        NSApp.setActivationPolicy(.accessory)
        if NSApp.isActive { NSApp.deactivate() }
        vpn.pendingTrust = false
        vpn.pendingForceClose = false
        vpn.pendingSwitch = nil
        vpn.setPanelVisible(false)
        ssh.setPanelVisible(false, keepingResultsFor: navigator.resultIDsToKeep)
        onVisibilityChange?(false)
    }

    /// Panel öne gelir ve anahtar olur (açık dosya seçici varsa o).
    func bringToFront() {
        guard isOpen, let window else { return }
        NSApp.activate()
        if let sheet = window.attachedSheet {
            sheet.makeKeyAndOrderFront(nil)
        } else {
            window.makeKeyAndOrderFront(nil)
        }
    }

    /// Uygulama yeniden etkinleşti (Cmd+Tab, Dock): panel açıksa anahtar olur.
    func applicationActivated() {
        guard isOpen, let window, !window.isKeyWindow, window.attachedSheet?.isKeyWindow != true else { return }
        bringToFront()
    }

    /// Dock simgesine tıklama: panel açıksa öne gelir, kapalıysa açılır.
    func reopen() {
        if isOpen { bringToFront() } else { show() }
    }

    /// Panelde bir ekran açmak isteyen dış çağrılar (model geri çağrıları, menü): panel kapalıysa önce açılır.
    func present(_ action: (PanelNavigator) -> Void) {
        if !isOpen { show() }
        action(navigator)
    }

    /// Bir sunucunun anahtarı değişti. Panelde kaydedilmemiş ya da süren bir iş yoksa panel açılır ve sunucunun formu
    /// parmak izi adımıyla gösterilir; varsa bölünmez (satırdaki hata zaten görünür).
    func hostKeyChanged(_ id: UUID) {
        guard !navigator.isEngaged else { return }
        present { $0.showServerEditor(for: id, scanHostKey: true) }
    }

    // MARK: Pencere

    private func makeWindow() -> PanelWindow {
        let window = PanelWindow(
            contentRect: NSRect(origin: .zero, size: Metrics.panelSize), styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.title = "GateGlance"
        window.isReleasedWhenClosed = false
        // Köşeler dışında saydam; zemin ve yuvarlak kenar içerikten gelir, gölge saydam olmayan şekli izler.
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.level = .floating
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.onEscape = { [weak self] in self?.escape() }
        let hosting = NSHostingView(rootView: PanelRootView(navigator: navigator, settings: settings, loginItem: loginItem).gateGlanceRoot())
        hosting.sizingOptions = []
        window.contentView = hosting
        return window
    }

    /// Esc: açık dosya seçici varsa ona dokunulmaz; yoksa gezgin karar verir (soruyu iptal eder ya da kapatma ister).
    private func escape() {
        guard window?.attachedSheet == nil else { return }
        navigator.handleEscape()
    }

    /// Ölçü ve yer: ekranın görünür alanına sığacak kadar küçülür; simgenin altında, simgeye ortalı ve ekranın içine kıstırılmış.
    private func place(_ window: NSWindow) {
        let anchor = anchorFrame()
        let screen = anchor.flatMap { frame in NSScreen.screens.first { $0.frame.intersects(frame) } } ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return }
        let frame = Self.frame(anchor: anchor, visible: visible)
        window.setFrame(frame, display: true)
    }

    /// Yerleşim hesabı (ekran koordinatı, sol alt köken). `anchor`: simgenin çerçevesi; nil ise ekran ortası.
    static func frame(anchor: NSRect?, visible: NSRect, preferred: CGSize = Metrics.panelSize, margin: CGFloat = 8) -> NSRect {
        let size = NSSize(
            width: max(1, min(preferred.width, visible.width - 2 * margin)),
            height: max(1, min(preferred.height, visible.height - 2 * margin))
        )
        var origin: NSPoint
        if let anchor {
            origin = NSPoint(x: anchor.midX - size.width / 2, y: min(anchor.minY, visible.maxY) - 4 - size.height)
        } else {
            origin = NSPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2)
        }
        origin.x = min(max(origin.x, visible.minX + margin), visible.maxX - margin - size.width)
        origin.y = min(max(origin.y, visible.minY + margin), visible.maxY - margin - size.height)
        return NSRect(origin: origin, size: size)
    }

    private func relayout() {
        guard isOpen, let window else { return }
        place(window)
    }

    // MARK: Dosya seçici

    /// Özel anahtar dosyası seçici. Panele sayfa olarak bağlanır (panel kapanmaz, Esc ve simge sayfa açıkken yok sayılır);
    /// verilen klasörde (~/.ssh) açılır, gizli dosyalar görünür, hiçbir şey kendiliğinden taranmaz.
    private func pickKeyFile(startingIn directory: URL?) async -> URL? {
        await withCheckedContinuation { continuation in
            let picker = NSOpenPanel()
            picker.title = "Özel anahtar dosyasını seçin"
            picker.message = "Dosyanın içeriği GateGlance kasasına kaydedilir."
            picker.prompt = "Seç"
            picker.canChooseFiles = true
            picker.canChooseDirectories = false
            picker.allowsMultipleSelection = false
            picker.showsHiddenFiles = true
            picker.directoryURL = directory
            NSApp.activate()
            let finish: (NSApplication.ModalResponse) -> Void = { response in
                continuation.resume(returning: response == .OK ? picker.url : nil)
            }
            if let window, isOpen {
                picker.beginSheetModal(for: window, completionHandler: finish)
            } else {
                picker.begin(completionHandler: finish)
            }
        }
    }
}
