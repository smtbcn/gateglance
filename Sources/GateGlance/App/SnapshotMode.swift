import AppKit
import SwiftUI
import GateGlanceCore

/// `GateGlance --snapshot <dizin>`: panel, profil penceresi, ayarlar ve menü çubuğu simgelerini
/// açık ve koyu temada PNG olarak yazar. Sahte hizmet kullanılır; bildirim izni istenmez.
/// Not: sistem malzemeleri (blur) ekran dışında çizilemediği için arka planlar düz renkle taklit edilir.
@MainActor
enum SnapshotMode {
    private static let digestOld = "0fa1c9d2" + "7b3e4410" + "5c6d8e9f" + "a0b1c2d3" + "e4f50617" + "28394a5b" + "6c7d8e9f" + "00112233"
    private static let digestNew = FakeVPNService.changedCertificate
    private static let sampleSince: Date = Calendar.current.date(bySettingHour: 9, minute: 41, second: 0, of: Date()) ?? Date()

    private struct PanelCase {
        var name: String
        var entries: [ProfileEntry]
        var status: (UUID?) -> TunnelStatus
        var pendingTrust = false
        var pendingSwitchIndex: Int?
        var pendingForceClose = false
        var noResponse = false
        var closeStuck = false
    }

    static func run(directory: String) {
        let outputURL = URL(fileURLWithPath: directory, isDirectory: true)
        try? FileManager.default.createDirectory(at: outputURL, withIntermediateDirectories: true)

        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)

        // Kullanıcının gerçek tercihlerine dokunmamak için ayrı bir UserDefaults alanı.
        let suiteName = "com.smtbcn.gateglance.snapshot"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defaults.removePersistentDomain(forName: suiteName)
        let settings = Settings(defaults: defaults)
        let loginItem = LoginItem()
        let service = FakeVPNService(scenario: .success, timings: .zero)

        let two = sampleEntries(count: 2)
        let three = sampleEntries(count: 3)
        let cases: [PanelCase] = [
            PanelCase(name: "kapali", entries: three, status: { _ in .off }),
            PanelCase(name: "bos", entries: [], status: { _ in .off }),
            PanelCase(name: "aciliyor", entries: two, status: { TunnelStatus(state: .connecting, profileID: $0) }),
            PanelCase(name: "acik", entries: two, status: { TunnelStatus(state: .on(since: sampleSince), profileID: $0) }),
            PanelCase(name: "gecis-onayi", entries: two, status: { TunnelStatus(state: .on(since: sampleSince), profileID: $0) }, pendingSwitchIndex: 1),
            PanelCase(name: "yanit-yok", entries: two, status: { TunnelStatus(state: .on(since: sampleSince), profileID: $0) }, noResponse: true),
            PanelCase(name: "kapanmadi", entries: two, status: { TunnelStatus(state: .disconnecting, profileID: $0, closeStuck: true) }, closeStuck: true),
            PanelCase(name: "zorla-kapat-onay", entries: two, status: { TunnelStatus(state: .disconnecting, profileID: $0, closeStuck: true) }, pendingForceClose: true, closeStuck: true),
            PanelCase(name: "koptu", entries: two, status: { TunnelStatus(state: .dropped, profileID: $0) }),
            PanelCase(name: "yanlis-sifre", entries: two, status: { TunnelStatus(state: .failed(.wrongPassword), profileID: $0) }),
            PanelCase(name: "sertifika", entries: two, status: { TunnelStatus(state: .failed(.certificateChanged(old: [digestOld], new: digestNew)), profileID: $0) }),
            PanelCase(name: "sertifika-onay", entries: two, status: { TunnelStatus(state: .failed(.certificateChanged(old: [digestOld], new: digestNew)), profileID: $0) }, pendingTrust: true),
            PanelCase(name: "disaridan", entries: two, status: { _ in TunnelStatus(state: .external, profileID: nil) }),
        ]

        for (suffix, name) in [("acik", NSAppearance.Name.aqua), ("koyu", NSAppearance.Name.darkAqua)] {
            let appearance = NSAppearance(named: name)!
            let dark = name == .darkAqua
            let background = Color(nsColor: .windowBackgroundColor)

            for item in cases {
                let model = VPNModel(service: service, entries: item.entries, status: item.status(item.entries.first?.id), noResponse: item.noResponse)
                model.pendingTrust = item.pendingTrust
                model.pendingForceClose = item.pendingForceClose
                if let index = item.pendingSwitchIndex { model.pendingSwitch = item.entries[index].id }
                write(
                    PanelView(model: model, actions: PanelActions()).background(background),
                    appearance: appearance,
                    to: outputURL.appendingPathComponent("panel-\(item.name)-\(suffix).png")
                )
            }

            // Profil penceresi: boş, hatalı ve kayıtlı şifreli düzenleme.
            let vpn = VPNModel(service: service, entries: two, status: .off)
            let empty = ProfileEditorModel(vpn: vpn, entry: nil)
            write(ProfileEditorView(model: empty).background(background), appearance: appearance,
                  to: outputURL.appendingPathComponent("profil-bos-\(suffix).png"))

            let invalid = ProfileEditorModel(vpn: vpn, entry: nil)
            invalid.prepareInvalidPreview(
                ProfileDraft(name: "Ofis VPN", host: "-o ProxyCommand=x", port: "99999", username: "deneme#1",
                             trustedCerts: "abc123", realm: "", probeAddress: "10.0.0.1"),
                password: ""
            )
            write(ProfileEditorView(model: invalid).background(background), appearance: appearance,
                  to: outputURL.appendingPathComponent("profil-hatali-\(suffix).png"))

            let existing = ProfileEditorModel(vpn: vpn, entry: two[0])
            write(ProfileEditorView(model: existing).background(background), appearance: appearance,
                  to: outputURL.appendingPathComponent("profil-kayitli-\(suffix).png"))

            let denied = ProfileEditorModel(vpn: vpn, entry: two[0])
            denied.formError = ProfileChangePolicy.deniedMessage
            write(ProfileEditorView(model: denied).background(background), appearance: appearance,
                  to: outputURL.appendingPathComponent("profil-onay-reddedildi-\(suffix).png"))

            write(SettingsView(settings: settings, loginItem: loginItem, model: vpn).background(background), appearance: appearance,
                  to: outputURL.appendingPathComponent("ayarlar-\(suffix).png"))
            let installed = VPNModel(service: service, entries: two, status: .off, helperInfo: HelperInfo(vaultKey: .secureEnclave), helperInstalled: true)
            write(SettingsView(settings: settings, loginItem: loginItem, model: installed).background(background), appearance: appearance,
                  to: outputURL.appendingPathComponent("ayarlar-yardimci-\(suffix).png"))

            writeMenuBar(appearance: appearance, dark: dark, to: outputURL.appendingPathComponent("menubar-\(suffix).png"))
        }

        verifyStatusItem()
        print("Anlık görüntüler yazıldı: \(outputURL.path)")
    }

    // MARK: Örnek veri

    private static func sampleEntries(count: Int) -> [ProfileEntry] {
        let all = [
            ProfileEntry(profile: VPNProfile(name: "Ofis VPN", host: "vpn.example.com", username: "deneme"), hasPassword: true),
            ProfileEntry(profile: VPNProfile(name: "Yedek VPN", host: "yedek.example.com", username: "deneme"), hasPassword: true),
            ProfileEntry(profile: VPNProfile(name: "Deneme", host: "deneme.example.com", username: "deneme"), hasPassword: false),
        ]
        return Array(all.prefix(count))
    }

    // MARK: Çizim

    private static func write<V: View>(_ view: V, appearance: NSAppearance, to url: URL) {
        let hosting = NSHostingView(rootView: view)
        let size = hosting.fittingSize
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = appearance
        window.contentView = hosting
        window.orderBack(nil)
        settle()
        hosting.layoutSubtreeIfNeeded()
        savePNG(of: hosting, to: url)
        window.orderOut(nil)
    }

    /// 2x (Retina) çözünürlükte PNG yazar.
    private static func savePNG(of view: NSView, to url: URL) {
        guard let rep = retinaRep(for: view.bounds.size) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: url)
        }
    }

    private static func retinaRep(for size: NSSize) -> NSBitmapImageRep? {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )
        rep?.size = size
        return rep
    }

    /// Tüm menü çubuğu simgeleri, menü çubuğu zemini üzerinde, altlarında adlarıyla.
    private static func writeMenuBar(appearance: NSAppearance, dark: Bool, to url: URL) {
        let items: [(String, StatusIconKind, Int)] = [
            ("Kapalı", .off, 0), ("Açılıyor", .connecting, 0), ("Açılıyor (sönük)", .connecting, 1), ("Açık", .on, 0),
            ("Kapanıyor", .disconnecting, 0), ("Koptu", .dropped, 0), ("Yanıt yok", .noResponse, 0), ("Hata", .failed, 0),
            ("Dışarıdan açık", .external, 0), ("Profil yok", .noProfile, 0),
        ]
        let cell: CGFloat = 78
        let canvas = NSSize(width: cell * CGFloat(items.count), height: 52)
        guard let rep = retinaRep(for: canvas), let context = NSGraphicsContext(bitmapImageRep: rep) else { return }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let background = dark ? NSColor(white: 0.12, alpha: 1) : NSColor(white: 0.94, alpha: 1)
        let foreground = dark ? NSColor(white: 0.95, alpha: 1) : NSColor(white: 0.08, alpha: 1)
        background.setFill()
        NSRect(origin: .zero, size: canvas).fill()

        for (index, item) in items.enumerated() {
            let icon = StatusIcon.image(for: item.1, frame: item.2)
            let drawn = icon.isTemplate ? tinted(icon, color: foreground) : icon
            let x = cell * CGFloat(index) + (cell - drawn.size.width) / 2
            drawn.draw(in: NSRect(x: x, y: 26, width: drawn.size.width, height: drawn.size.height))
            let text = NSAttributedString(string: item.0, attributes: [
                .font: NSFont.systemFont(ofSize: 10), .foregroundColor: foreground.withAlphaComponent(0.75),
            ])
            text.draw(at: NSPoint(x: cell * CGFloat(index) + (cell - text.size().width) / 2, y: 6))
        }
        NSGraphicsContext.restoreGraphicsState()

        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: url)
        }
    }

    /// Şablon görseli verilen renge boyar (canlı çubukta bunu sistem yapar).
    private static func tinted(_ image: NSImage, color: NSColor) -> NSImage {
        NSImage(size: image.size, flipped: false) { rect in
            image.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
    }

    private static func settle() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
    }

    // MARK: Gerçek pencere denetimi

    /// Durum çubuğu öğesini gerçekten oluşturup penceresinin konumunu ve popover açılışını yazar.
    private static func verifyStatusItem() {
        let service = FakeVPNService(scenario: .success, timings: .zero)
        let model = VPNModel(service: service, entries: sampleEntries(count: 2), status: .off)
        let controller = MenuBarController(model: model)
        defer { controller.remove() }
        settle()
        guard let window = controller.button?.window else {
            print("Durum çubuğu öğesi: pencere yok")
            return
        }
        print("Durum çubuğu öğesi: görünür=\(window.isVisible) seviye=\(window.level.rawValue) çerçeve=\(NSStringFromRect(window.frame)) görsel=\(controller.button?.image.map { NSStringFromSize($0.size) } ?? "yok") şablon=\(controller.button?.image?.isTemplate ?? false) etiket=\(controller.button?.accessibilityLabel() ?? "yok")")

        controller.showPopover()
        settle()
        print("Popover: açık=\(controller.isPopoverShown)")
        controller.closePopover()
        settle()
        print("Popover kapandıktan sonra: açık=\(controller.isPopoverShown)")
    }
}
