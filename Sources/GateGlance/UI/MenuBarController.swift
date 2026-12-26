import AppKit
import Combine
import GateGlanceCore
import SwiftUI

/// Menü çubuğu simgesi: durum şekille ve renkle ayrılır.
enum StatusIcon {
    /// `frame` 1: açılıyor/kapanıyor animasyonunun sönük karesi.
    @MainActor
    static func image(for state: TunnelState?, frame: Int = 0, accessibilityLabel: String? = nil) -> NSImage {
        let symbol = symbolName(for: state)
        let base = NSImage(systemSymbolName: symbol, accessibilityDescription: accessibilityLabel)
            ?? NSImage(systemSymbolName: "shield", accessibilityDescription: accessibilityLabel)
            ?? NSImage()
        let result: NSImage
        if let color = color(for: state) {
            // Dolgu renkli, içindeki işaret (tik, ünlem, çarpı) beyaz: durum renkten bağımsız da okunur.
            let configuration = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold, scale: .medium)
                .applying(NSImage.SymbolConfiguration(paletteColors: [.white, color]))
            result = base.withSymbolConfiguration(configuration) ?? base
            result.isTemplate = false
        } else {
            let plain = base.withSymbolConfiguration(
                NSImage.SymbolConfiguration(pointSize: 15, weight: .regular, scale: .medium)
            ) ?? base
            if frame == 0 {
                result = plain
            } else {
                result = NSImage(size: plain.size, flipped: false) { rect in
                    plain.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 0.35)
                    return true
                }
            }
            result.isTemplate = true
        }
        result.accessibilityDescription = accessibilityLabel
        return result
    }

    static func symbolName(for state: TunnelState?) -> String {
        state?.symbolName ?? "shield"
    }

    /// nil: şablon (sistem rengi).
    static func color(for state: TunnelState?) -> NSColor? {
        switch state {
        case .on, .external: return .systemGreen
        case .dropped: return .systemOrange
        case .failed: return .systemRed
        case .off, .connecting, .disconnecting, nil: return nil
        }
    }

    static func animates(_ state: TunnelState?) -> Bool {
        state == .connecting || state == .disconnecting
    }
}

/// Durum çubuğu öğesi: sol tık eylemi yapar, sağ tık ve Ctrl+tık paneli açar.
@MainActor
final class MenuBarController: NSObject, NSPopoverDelegate {
    private let model: VPNModel
    private let statusItem: NSStatusItem
    private let popover = NSPopover()
    private var cancellables = Set<AnyCancellable>()
    private var animationTimer: Timer?
    private var animationFrame = 0
    private var lastShownState: TunnelState??
    private var lastShownLabel: String?
    private var lastPopoverClose = Date.distantPast

    var actions = PanelActions()
    var onVisibilityChange: ((Bool) -> Void)?

    var button: NSStatusBarButton? { statusItem.button }
    var isPopoverShown: Bool { popover.isShown }

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    init(model: VPNModel) {
        self.model = model
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self

        if let button = statusItem.button {
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageOnly
            // VoiceOver ve klavye: "basma" eylemi sol tık gibi çalışır, panel için ayrı eylem sunulur.
            button.setAccessibilityCustomActions([
                NSAccessibilityCustomAction(name: "Paneli aç") { [weak self] in
                    MainActor.assumeIsolated { self?.showPopover() }
                    return true
                }
            ])
        }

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
        let state = model.status.state
        let label = model.summary
        let stateKey: TunnelState? = model.status.state == .off && model.entries.isEmpty ? nil : state
        if force || lastShownState == nil || lastShownState! != stateKey {
            lastShownState = .some(stateKey)
            animationFrame = 0
            apply(image: StatusIcon.image(for: stateKey, frame: 0, accessibilityLabel: label), to: button)
            updateAnimation(for: stateKey)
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

    /// Açılıyor/kapanıyor sırasında simge hafifçe yanıp söner; Hareketi Azalt açıksa sabit kalır.
    private func updateAnimation(for state: TunnelState?) {
        animationTimer?.invalidate()
        animationTimer = nil
        guard StatusIcon.animates(state), !reduceMotion else { return }
        animationTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let button = self.statusItem.button else { return }
                self.animationFrame = 1 - self.animationFrame
                let state = self.model.status.state
                self.apply(image: StatusIcon.image(for: state, frame: self.animationFrame, accessibilityLabel: self.model.summary), to: button)
            }
        }
    }

    // MARK: Tıklama

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let isMouseUp = event?.type == .leftMouseUp || event?.type == .rightMouseUp
        let secondary = event?.type == .rightMouseUp || (event?.modifierFlags.contains(.control) ?? false)

        // Geçici panel, simgeye basılınca fare düğmesi bırakılmadan kapanır; o tıklamayı yok say.
        if isMouseUp, Date().timeIntervalSince(lastPopoverClose) < 0.25 { return }

        // Klavye ve VoiceOver etkinleştirmesi fare olayı değildir: eylem yerine panel açılır.
        if !isMouseUp || secondary {
            if popover.isShown { closePopover() } else { showPopover() }
            return
        }
        if popover.isShown {
            closePopover()
            return
        }
        switch model.performClick() {
        case .showPanel: showPopover()
        case .newProfile: actions.editProfile(nil)
        case .connect, .disconnect, .nothing: break
        }
    }

    func showPopover() {
        guard let button = statusItem.button, !popover.isShown else { return }
        let view = PanelView(model: model, actions: PanelActions(
            editProfile: { [weak self] id in
                self?.closePopover()
                self?.actions.editProfile(id)
            },
            openSettings: { [weak self] in
                self?.closePopover()
                self?.actions.openSettings()
            },
            quit: { [weak self] in self?.actions.quit() }
        ))
        let controller = NSHostingController(rootView: view)
        controller.sizingOptions = [.preferredContentSize]
        popover.contentViewController = controller
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate()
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
        model.pendingSwitch = nil
        onVisibilityChange?(false)
    }
}
