import AppKit
import SwiftUI

/// Profil ve ayar pencerelerini açar. Uygulama menü çubuğu uygulaması olduğundan pencereler öne getirilir.
@MainActor
final class WindowCoordinator: NSObject, NSWindowDelegate {
    private let vpn: VPNModel
    private let settings: Settings
    private let loginItem: LoginItem
    private var editors: [ObjectIdentifier: (window: NSWindow, model: ProfileEditorModel)] = [:]
    private var settingsWindow: NSWindow?

    init(vpn: VPNModel, settings: Settings, loginItem: LoginItem) {
        self.vpn = vpn
        self.settings = settings
        self.loginItem = loginItem
    }

    func showEditor(for id: UUID?) {
        let entry = vpn.entry(id)
        if let id, let existing = editors.values.first(where: { $0.model.id == id }) {
            existing.window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        let model = ProfileEditorModel(vpn: vpn, entry: entry)
        let window = makeWindow(title: model.title, content: ProfileEditorView(model: model))
        model.close = { [weak window] in window?.close() }
        editors[ObjectIdentifier(window)] = (window, model)
        present(window)
    }

    func showSettings() {
        loginItem.refresh()
        if let settingsWindow {
            present(settingsWindow)
            return
        }
        let window = makeWindow(title: "GateGlance Ayarları", content: SettingsView(settings: settings, loginItem: loginItem, model: vpn))
        settingsWindow = window
        present(window)
    }

    private func makeWindow<V: View>(title: String, content: V) -> NSWindow {
        let controller = NSHostingController(rootView: content)
        controller.sizingOptions = [.preferredContentSize]
        let window = NSWindow(contentViewController: controller)
        window.title = title
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        return window
    }

    private func present(_ window: NSWindow) {
        if !window.isVisible { window.center() }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        // Pencere kapanınca şifre alanı boşaltılır.
        if let editor = editors.removeValue(forKey: ObjectIdentifier(window)) {
            editor.model.clearSecrets()
        }
        if window === settingsWindow { settingsWindow = nil }
    }
}
