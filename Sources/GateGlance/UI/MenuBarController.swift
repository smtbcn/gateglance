import AppKit
import Combine
import GateGlanceCore
import SwiftUI

/// Menü çubuğu simgesi: her durumun biçimi farklıdır, renk kullanılmaz (şablon; rengi sistem verir).
enum StatusIcon {
    /// `frame` 1: açılıyor/kapanıyor animasyonunun ikinci karesi.
    @MainActor
    static func image(for kind: StatusIconKind, frame: Int = 0, accessibilityLabel: String? = nil) -> NSImage {
        let image = GateIcon.image(for: kind, frame: frame)
        image.accessibilityDescription = accessibilityLabel
        return image
    }

    static func animates(_ kind: StatusIconKind) -> Bool {
        kind == .connecting || kind == .disconnecting
    }
}

/// Durum çubuğu öğesi: sol ya da sağ tık (Ctrl+tık, klavye, VoiceOver dahil) paneli açar ya da kapatır.
@MainActor
final class MenuBarController: NSObject, NSPopoverDelegate {
    private let model: VPNModel
    private let ssh: SSHModel
    private let statusItem: NSStatusItem
    private let popover = NSPopover()
    private var cancellables = Set<AnyCancellable>()
    private var animationTimer: Timer?
    private var animationFrame = 0
    private var lastShownKind: StatusIconKind?
    private var lastShownLabel: String?
    private var lastPopoverClose = Date.distantPast

    var actions = PanelActions()
    var onVisibilityChange: ((Bool) -> Void)?
    /// Panel açılmadan hemen önce: açık pencereler öne gelir (anahtar olmadan), sonra panel anahtar olur.
    var onWillShow: (() -> Void)?

    var button: NSStatusBarButton? { statusItem.button }
    var isPopoverShown: Bool { popover.isShown }
    /// Açık panelin penceresi (denetim için).
    var popoverWindow: NSWindow? { popover.contentViewController?.view.window }

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    init(model: VPNModel, ssh: SSHModel) {
        self.model = model
        self.ssh = ssh
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        popover.behavior = .transient
        popover.animates = false
        // İçerik okun altına da uzanır: panel zemini (`Color.canvas`) ok dahil tek renk görünür.
        popover.hasFullSizeContent = true
        popover.delegate = self
        KeyboardFocusVisibility.shared.install()

        if let button = statusItem.button {
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageOnly
        }

        // Simge yalnız VPN durumuna bakar; sunucu listesi değişince yeniden çizilmez.
        model.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)
        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh(force: true) }
            .store(in: &cancellables)
        refresh(force: true)
    }

    func remove() {
        animationTimer?.invalidate()
        NSStatusBar.system.removeStatusItem(statusItem)
    }

    /// Durum ya da etiket değişince düğme görselini günceller; aynıysa dokunmaz.
    func refresh(force: Bool = false) {
        guard let button = statusItem.button else { return }
        let kind = model.iconKind
        let label = model.summary
        if force || lastShownKind != kind {
            lastShownKind = kind
            animationFrame = 0
            apply(image: StatusIcon.image(for: kind, frame: 0, accessibilityLabel: label), to: button)
            updateAnimation(for: kind)
        }
        if force || lastShownLabel != label {
            lastShownLabel = label
            button.setAccessibilityLabel(label)
            button.toolTip = label
            button.image?.accessibilityDescription = label
        }
    }

    private func apply(image: NSImage, to button: NSStatusBarButton) {
        button.image = image
        button.imagePosition = .imageOnly
        button.title = ""
    }

    /// Açılıyor/kapanıyor sırasında raflar dolar ya da boşalır; Hareketi Azalt açıksa sabit kalır.
    private func updateAnimation(for kind: StatusIconKind) {
        animationTimer?.invalidate()
        animationTimer = nil
        guard StatusIcon.animates(kind), !reduceMotion else { return }
        animationTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let button = self.statusItem.button else { return }
                self.animationFrame = 1 - self.animationFrame
                self.apply(image: StatusIcon.image(for: self.model.iconKind, frame: self.animationFrame, accessibilityLabel: self.model.summary), to: button)
            }
        }
    }

    // MARK: Tıklama

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let isMouseUp = event?.type == .leftMouseUp || event?.type == .rightMouseUp

        // Geçici panel, simgeye basılınca fare düğmesi bırakılmadan kapanır; o tıklamayı yok say.
        if isMouseUp, Date().timeIntervalSince(lastPopoverClose) < 0.25 { return }

        // Sol tık, sağ tık, klavye ve VoiceOver basması aynı işi yapar.
        if popover.isShown { closePopover() } else { showPopover() }
    }

    func showPopover() {
        guard let button = statusItem.button, !popover.isShown else { return }
        let view = PanelView(model: model, ssh: ssh, actions: PanelActions(
            editProfile: { [weak self] id in
                self?.closePopover()
                self?.actions.editProfile(id)
            },
            editServer: { [weak self] id in
                self?.closePopover()
                self?.actions.editServer(id)
            },
            importServers: { [weak self] in
                self?.closePopover()
                self?.actions.importServers()
            },
            // Sonuç satırda göründüğü için panel açık kalır.
            testServer: { [weak self] id in self?.actions.testServer(id) },
            openSettings: { [weak self] in
                self?.closePopover()
                self?.actions.openSettings()
            },
            quit: { [weak self] in self?.actions.quit() }
        ))
        onWillShow?()
        let controller = PanelContainerController(rootView: view.gateGlanceRoot()) { [weak self] size in
            guard let self, popover.isShown, popover.contentSize != size else { return }
            popover.contentSize = size
        }
        popover.contentViewController = controller
        popover.contentSize = controller.fittingSize
        // Fareyle açılınca odak halkası gizli başlar; klavye (Tab) ile açılır. Klavye ya da VoiceOver ile
        // açıldıysa (olay fare değilse) halka görünür kalır.
        let byMouse = [.leftMouseUp, .rightMouseUp, .leftMouseDown, .rightMouseDown].contains(NSApp.currentEvent?.type)
        if byMouse { KeyboardFocusVisibility.shared.reset() }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        KeyboardFocusVisibility.shared.revealWindow = popoverWindow
        NSApp.activate()
        model.setPanelVisible(true)
        ssh.setPanelVisible(true)
        onVisibilityChange?(true)
    }

    func closePopover() {
        popover.performClose(nil)
    }

    func popoverDidClose(_ notification: Notification) {
        // İçerik atılır: kapalıyken SwiftUI görünümü güncellenmesin.
        lastPopoverClose = Date()
        popover.contentViewController = nil
        model.pendingTrust = false
        model.pendingForceClose = false
        model.pendingSwitch = nil
        model.setPanelVisible(false)
        ssh.setPanelVisible(false)
        onVisibilityChange?(false)
    }
}

/// Panelin içeriğini NSPopover'ın güvenli alanına oturtur. Popover ok payını güvenli alan olarak verir; barındıran görünüm
/// doğrudan içerik olursa bu pay ölçüye ikinci kez eklenir ve panelin sağında, üstünde gri şerit kalır.
private final class PanelContainerController: NSViewController {
    private let host: NSHostingController<AnyView>

    init(rootView: some View, onResize: @escaping @MainActor (NSSize) -> Void) {
        // İçerik kendi boyunda kalır; boyu değişince popover'a yerleşim bittikten sonra bildirilir.
        host = NSHostingController(rootView: AnyView(
            rootView
                .fixedSize()
                .background(GeometryReader { proxy in
                    Color.clear.onChange(of: proxy.size, initial: true) { _, size in
                        DispatchQueue.main.async { onResize(size) }
                    }
                })
                .frame(maxHeight: .infinity, alignment: .top)
        ))
        host.sizingOptions = []
        host.safeAreaRegions = []
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) kullanılmaz") }

    var fittingSize: NSSize { host.sizeThatFits(in: NSSize(width: Metrics.panelWidth, height: 0)) }

    override func loadView() {
        view = NSView(frame: NSRect(origin: .zero, size: fittingSize))
        // Zemin okun altına da uzanır.
        let backdrop = NSHostingView(rootView: Color.canvas.ignoresSafeArea())
        backdrop.sizingOptions = []
        backdrop.frame = view.bounds
        backdrop.autoresizingMask = [.width, .height]
        view.addSubview(backdrop)
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        let area = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: area.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: area.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: area.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: area.bottomAnchor),
        ])
    }
}
