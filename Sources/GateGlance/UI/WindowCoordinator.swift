import AppKit
import GateGlanceCore
import SwiftUI

/// Profil, sunucu ve ayar pencerelerini açar. Bir pencere açıkken uygulama Dock'ta ve Cmd+Tab'da görünür
/// (`.regular`, ana menü ile ⌘V çalışır); son pencere kapanınca yeniden yalnız menü çubuğundadır (`.accessory`).
/// Kaydedilmemiş yazı varken kapatma sorulur; pencerenin arkaya gitmesi formu silmez.
@MainActor
final class WindowCoordinator: NSObject, NSWindowDelegate {
    private let vpn: VPNModel
    private let ssh: SSHModel
    private let settings: Settings
    private let loginItem: LoginItem
    private var editors: [ObjectIdentifier: (window: NSWindow, model: ProfileEditorModel)] = [:]
    private var serverEditors: [ObjectIdentifier: (window: NSWindow, model: SSHEditorModel)] = [:]
    private var importWindows: [ObjectIdentifier: (window: NSWindow, model: SSHImportModel)] = [:]
    private var settingsWindow: NSWindow?
    /// Kullanıcının yazı yazdığı düzenleme pencereleri (alan değişimi bildirimiyle işaretlenir).
    private var editedWindows = Set<ObjectIdentifier>()
    private var textObserver: NSObjectProtocol?

    init(vpn: VPNModel, ssh: SSHModel, settings: Settings, loginItem: LoginItem) {
        self.vpn = vpn
        self.ssh = ssh
        self.settings = settings
        self.loginItem = loginItem
        super.init()
        // Pencerelerdeki her yazı alanı (TextField, SecureField) değişince bildirim gönderir; hangi model olursa olsun
        // "kaydedilmemiş yazı" böyle anlaşılır.
        textObserver = NotificationCenter.default.addObserver(
            forName: NSControl.textDidChangeNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let window = (note.object as? NSView)?.window else { return }
            MainActor.assumeIsolated { self?.markEdited(window) }
        }
    }

    // MARK: Uygulama kipi (Dock) ve öne getirme

    /// Açık (görünür) pencereler.
    var openWindows: [NSWindow] {
        (editors.values.map(\.window) + serverEditors.values.map(\.window) + importWindows.values.map(\.window) + [settingsWindow].compactMap { $0 })
            .filter(\.isVisible)
    }

    /// Menü simgesine tıklanınca: açık pencereler öne gelir ama anahtar olmaz, panel açılıp kullanılabilir kalır.
    func orderFrontOpenWindows() {
        for window in openWindows { window.orderFront(nil) }
    }

    /// Dock simgesi: açık pencere varsa öne gelir. Yoksa false.
    @discardableResult
    func bringToFront() -> Bool {
        let windows = openWindows
        guard let first = windows.first else { return false }
        for window in windows.dropFirst() { window.orderFront(nil) }
        first.makeKeyAndOrderFront(nil)
        NSApp.activate()
        return true
    }

    private func updateActivationPolicy() {
        let wanted: NSApplication.ActivationPolicy = openWindows.isEmpty ? .accessory : .regular
        guard NSApp.activationPolicy() != wanted else { return }
        NSApp.setActivationPolicy(wanted)
    }

    // MARK: Kaydedilmemiş değişiklik

    private func markEdited(_ window: NSWindow) {
        let key = ObjectIdentifier(window)
        guard editors[key] != nil || serverEditors[key] != nil || importWindows[key] != nil else { return }
        editedWindows.insert(key)
    }

    private func hasUnsavedChanges(_ window: NSWindow) -> Bool {
        let key = ObjectIdentifier(window)
        if let editor = editors[key], editor.model.hasUnsavedChanges { return true }
        if let editor = serverEditors[key] { return editor.model.hasUnsavedChanges }
        if let importer = importWindows[key] { return importer.model.hasUnsavedChanges }
        return editedWindows.contains(key) && editors[key] != nil
    }

    /// Kapatma düğmesi ve ⌘W buradan geçer; kaydet ve "Vazgeç" geçmez. Varsayılan (Return) güvenli seçenektir.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard hasUnsavedChanges(sender) else { return true }
        let alert = NSAlert()
        alert.messageText = "Kaydedilmemiş değişiklikler var"
        alert.informativeText = "Kaydetmeden kapatırsanız yazdıklarınız silinir."
        alert.addButton(withTitle: "Düzenlemeye dön").keyEquivalent = "\r"
        let discard = alert.addButton(withTitle: "Kaydetmeden kapat")
        discard.hasDestructiveAction = true
        alert.beginSheetModal(for: sender) { [weak self, weak sender] response in
            guard response == .alertSecondButtonReturn, let sender else { return }
            MainActor.assumeIsolated {
                self?.editedWindows.remove(ObjectIdentifier(sender))
                sender.close()
            }
        }
        return false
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

    /// `scanHostKey`: pencere açılınca sunucunun anahtarı hemen alınır ("Anahtarı al"); sunucu anahtarı değişince kullanılır.
    /// Açık pencerede bir tarama ya da onay sürüyorsa ona dokunulmaz.
    func showServerEditor(for id: UUID?, scanHostKey: Bool = false) {
        if let id, let existing = serverEditors.values.first(where: { $0.model.id == id }) {
            existing.window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            if scanHostKey, existing.model.scan == .idle { existing.model.scanHostKeys() }
            return
        }
        let choices = vpn.entries.map { SSHEditorModel.VPNChoice(id: $0.id, name: $0.profile.name) }
        let model = SSHEditorModel(ssh: ssh, entry: ssh.entry(id), vpnProfiles: choices)
        model.pickKeyFile = { directory in await Self.pickKeyFile(startingIn: directory) }
        model.readPasteboard = { NSPasteboard.general.string(forType: .string) }
        model.openImport = { [weak self] in self?.showServerImport() }
        // Form uzunsa ekrandan taşmasın: görünür alanın içinde kalır, düğmeler altta sabit durur.
        let available = (NSScreen.main?.visibleFrame.height ?? 800) - 160
        let window = makeWindow(title: model.title, content: ServerEditorView(model: model, ssh: ssh, maxContentHeight: max(320, available)))
        model.close = { [weak window] in window?.close() }
        serverEditors[ObjectIdentifier(window)] = (window, model)
        present(window)
        if scanHostKey, !model.isNew { model.scanHostKeys() }
    }

    /// "Sunucuları içe aktar" penceresi (tek örnek). ~/.ssh yalnız bu pencere açılınca okunur.
    func showServerImport() {
        if let existing = importWindows.values.first {
            existing.window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        let model = SSHImportModel(ssh: ssh)
        let available = (NSScreen.main?.visibleFrame.height ?? 800) - 260
        let window = makeWindow(title: "Sunucuları içe aktar", content: ServerImportView(model: model, ssh: ssh, maxListHeight: max(200, min(340, available))))
        model.close = { [weak window] in window?.close() }
        importWindows[ObjectIdentifier(window)] = (window, model)
        present(window)
    }

    /// Özel anahtar dosyası seçici. Verilen klasörde (~/.ssh) açılır, gizli dosyalar görünür; hiçbir şey kendiliğinden taranmaz.
    private static func pickKeyFile(startingIn directory: URL?) async -> URL? {
        await withCheckedContinuation { continuation in
            let panel = NSOpenPanel()
            panel.title = "Özel anahtar dosyasını seçin"
            panel.message = "Dosyanın içeriği GateGlance kasasına kaydedilir."
            panel.prompt = "Seç"
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = false
            panel.showsHiddenFiles = true
            panel.directoryURL = directory
            NSApp.activate()
            panel.begin { response in
                continuation.resume(returning: response == .OK ? panel.url : nil)
            }
        }
    }

    func showSettings() {
        loginItem.refresh()
        if let settingsWindow {
            present(settingsWindow)
            return
        }
        let window = makeWindow(title: "GateGlance Ayarları", content: SettingsView(settings: settings, loginItem: loginItem, model: vpn, ssh: ssh))
        settingsWindow = window
        present(window)
    }

    private func makeWindow<V: View>(title: String, content: V) -> NSWindow {
        let controller = NSHostingController(rootView: content.gateGlanceRoot())
        controller.sizingOptions = [.preferredContentSize]
        let window = FocusRinglessWindow(contentViewController: controller)
        window.title = title
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        // Pencere zemini panelle aynı belirteç; gruplar bunun üstünde `Color.surface` ile durur.
        window.backgroundColor = NSColor(Palette.canvas)
        window.delegate = self
        return window
    }

    private func present(_ window: NSWindow) {
        if !window.isVisible { window.center() }
        window.makeKeyAndOrderFront(nil)
        updateActivationPolicy()
        NSApp.activate()
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        // Pencere kapanınca şifre alanı boşaltılır.
        if let editor = editors.removeValue(forKey: ObjectIdentifier(window)) {
            editor.model.clearSecrets()
        }
        if let editor = serverEditors.removeValue(forKey: ObjectIdentifier(window)) {
            editor.model.clearSecrets()
        }
        if let importer = importWindows.removeValue(forKey: ObjectIdentifier(window)) {
            importer.model.clearSecrets()
        }
        if window === settingsWindow { settingsWindow = nil }
        editedWindows.remove(ObjectIdentifier(window))
        // Pencere bu çağrıdan sonra görünmez olur; kip bir sonraki turda güncellenir.
        DispatchQueue.main.async { [weak self] in self?.updateActivationPolicy() }
    }
}
