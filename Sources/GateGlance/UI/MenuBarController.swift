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

/// Durum çubuğu öğesi: sol ya da sağ tık (Ctrl+tık, klavye, VoiceOver dahil) paneli açar ya da kapatır. Panelin kendisi
/// `PanelController`'dır; burada yalnız simge, tıklama ve simgenin ekrandaki yeri vardır.
@MainActor
final class MenuBarController: NSObject {
    private let model: VPNModel
    private let statusItem: NSStatusItem
    private var cancellables = Set<AnyCancellable>()
    private var animationTimer: Timer?
    private var animationFrame = 0
    private var lastShownKind: StatusIconKind?
    private var lastShownLabel: String?

    /// Simgeye tıklandı (tek olayda aç/kapa). Fare bırakılınca bir kez çağrılır.
    var onClick: () -> Void = {}

    var button: NSStatusBarButton? { statusItem.button }
    /// Simgenin ekran koordinatındaki çerçevesi; panel bunun altına yerleşir.
    var anchorFrame: NSRect? { statusItem.button?.window?.frame }

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    init(model: VPNModel) {
        self.model = model
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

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

    /// Sol tık, sağ tık, klavye ve VoiceOver basması aynı işi yapar. Panel simgeye basılınca kendiliğinden kapanmaz
    /// (geçici pencere değil); bu yüzden tıklama tek olayda aç/kapa çalışır.
    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        onClick()
    }
}
