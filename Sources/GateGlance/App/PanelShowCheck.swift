import AppKit
import GateGlanceCore

/// `GATEGLANCE_SELF_CHECK=panel-show` (yalnız deneme kipinde): paneli açar, pencere numarasını yazar ve belirli süre açık
/// bekler; ekran görüntüsünü dışarıdan `screencapture -l<numara>` alır. Hiçbir olay yollamaz.
/// `GATEGLANCE_PANEL_SCREEN` açılışta gösterilecek ekranı seçer (verilmezse panelin her açılıştaki ana sayfası):
/// `vpn-connected` (VPN bağlanır, ana sayfada kalınır), `vpn` (ilk VPN'in ayrıntısı), `vpn-2` (ikinci VPN), `server` (ilk sunucu),
/// `server-switch` (sunucu ayrıntısında VPN geçiş şeridi), `server-prompt` (Şifreli sunucu), `server-manual` (yeni sunucu formu), `profile-form`,
/// `server-form`, `server-new`, `import`, `settings`, `question-close` (formda yazı varken kapatma sorusu),
/// `question-delete` (ilk sunucu için silme sorusu). `GATEGLANCE_SHOW_SECONDS` (varsayılan 30) açık kalma süresidir.
/// `GATEGLANCE_SHOT_PATH` verilirse pencerenin içeriği süreç içinden de bu PNG dosyasına yazılır (izin gerektirmez).
@MainActor
final class PanelShowCheck {
    private let model: VPNModel
    private let panel: PanelController

    init(model: VPNModel, panel: PanelController) {
        self.model = model
        self.panel = panel
    }

    func run() async {
        let environment = ProcessInfo.processInfo.environment
        guard await waitUntil(5, { !self.model.entries.isEmpty && !self.panel.navigator.ssh.entries.isEmpty }) else {
            return finish("profiller ya da sunucular yüklenmedi")
        }
        // Durum öğesinin menü çubuğuna yerleşmesi beklenir; panel yine de açılır, yeri yoksa ekran ortasındadır.
        await spin(0.8)
        panel.show()
        await spin(0.5)
        guard let window = panel.window else { return finish("panel penceresi yok") }
        await showScreen(environment["GATEGLANCE_PANEL_SCREEN"])
        await spin(0.8)
        print("pencere-no=\(window.windowNumber)")
        let screens = NSScreen.screens.map { "\(NSStringFromRect($0.frame)) görünür=\(NSStringFromRect($0.visibleFrame))" }.joined(separator: " | ")
        print("simge=\(panel.anchorFrame().map(NSStringFromRect) ?? "yok") ekranlar=\(screens)")
        print("çerçeve=\(NSStringFromRect(window.frame)) anahtar=\(window.isKeyWindow) etkin=\(NSApp.isActive) kip=\(NSApp.activationPolicy().rawValue)")
        fflush(stdout)
        if let path = environment["GATEGLANCE_SHOT_PATH"] { writeSnapshot(of: window, to: path) }
        let seconds = environment["GATEGLANCE_SHOW_SECONDS"].flatMap(Double.init) ?? 30
        await spin(seconds)
        finish(nil)
    }

    private func showScreen(_ name: String?) async {
        let navigator = panel.navigator
        switch name {
        case "vpn-connected":
            if let first = navigator.vpn.entries.first {
                navigator.vpn.setOn(true, for: first.id)
                _ = await waitUntil(6, { navigator.vpn.status.state.isOn })
                await spin(0.5)
            }
        case "server-switch":
            if let first = navigator.vpn.entries.first, navigator.vpn.entries.count > 1, let server = navigator.ssh.entries.first {
                navigator.vpn.setOn(true, for: first.id)
                _ = await waitUntil(6, { navigator.vpn.status.state.isOn })
                navigator.select(.server(server.id))
                navigator.vpn.setOn(true, for: navigator.vpn.entries[1].id)
            }
        case "vpn":
            if let first = navigator.vpn.entries.first { navigator.select(.vpn(first.id)) }
        case "server-prompt":
            if let server = navigator.ssh.entries.first(where: { $0.server.mode == .prompt }) { navigator.select(.server(server.id)) }
        case "server-manual":
            navigator.showServerEditor(for: nil)
            navigator.serverEditor?.startManually()
        case "vpn-2":
            if navigator.vpn.entries.count > 1 { navigator.select(.vpn(navigator.vpn.entries[1].id)) }
        case "server":
            if let first = navigator.ssh.entries.first { navigator.select(.server(first.id)) }
        case "profile-form":
            navigator.showProfileEditor(for: navigator.vpn.entries.first?.id)
        case "server-form":
            navigator.showServerEditor(for: navigator.ssh.entries.first?.id)
        case "server-new":
            navigator.showServerEditor(for: nil)
        case "import":
            navigator.showImporter()
        case "settings":
            navigator.showSettings()
        case "question-close":
            navigator.showProfileEditor(for: nil)
            await spin(0.3)
            navigator.profileEditor?.draft.name = "Deneme"
            navigator.requestClose()
        case "question-delete":
            if let first = navigator.ssh.entries.first { navigator.askDeleteServer(first.id) }
        default:
            break
        }
    }

    private func writeSnapshot(of window: NSWindow, to path: String) {
        guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: URL(fileURLWithPath: path))
        print("içerik görüntüsü yazıldı")
        fflush(stdout)
    }

    private func spin(_ seconds: TimeInterval) async {
        try? await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
    }

    private func waitUntil(_ seconds: TimeInterval, _ condition: () -> Bool) async -> Bool {
        let start = Date()
        while Date().timeIntervalSince(start) < seconds {
            if condition() { return true }
            await spin(0.05)
        }
        return condition()
    }

    private func finish(_ error: String?) {
        if let error { print("HATA  \(error)") }
        fflush(stdout)
        exit(error == nil ? 0 : 1)
    }
}
