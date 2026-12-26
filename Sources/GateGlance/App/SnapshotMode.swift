import AppKit
import SwiftUI
import GateGlanceCore

/// `GateGlance --snapshot <dizin>`: tek geniş panelin (760x520) her ekranını (VPN ve sunucu ayrıntıları, formlar, içe aktarma,
/// sonuç, ayarlar, soru kartları) ve menü çubuğu simgelerini açık ve koyu temada PNG olarak yazar. Sahte hizmet kullanılır;
/// bildirim izni istenmez.
/// Not: sistem malzemeleri (blur) ekran dışında çizilemediği için arka planlar düz renkle taklit edilir.
@MainActor
enum SnapshotMode {
    private static let digestOld = "0fa1c9d2" + "7b3e4410" + "5c6d8e9f" + "a0b1c2d3" + "e4f50617" + "28394a5b" + "6c7d8e9f" + "00112233"
    private static let digestNew = FakeVPNService.changedCertificate
    static let sampleNow = Date()
    static let sampleSince = sampleNow.addingTimeInterval(-(83 * 60 + 20))
    static let sampleTraffic = TrafficReading(received: 139_217_728, sent: 14_900_000)

    /// Son bir dakikanın örnek hız geçmişi (deneme kipinin sahte sayacından).
    static var sampleHistory: TrafficHistory {
        var history = TrafficHistory()
        for ago in stride(from: TrafficHistory.window, through: 0, by: -2) {
            let time = sampleNow.addingTimeInterval(-ago)
            history.add(SimulatedTraffic.reading(since: sampleSince, now: time), at: time)
        }
        return history
    }

    /// Görüntü üretimindeki beklenti ihlalleri; doluysa süreç hata koduyla biter.
    static var failures: [String] = []

    private struct PanelCase {
        var name: String
        var entries: [ProfileEntry]
        var status: (UUID?) -> TunnelStatus
        var pendingTrust = false
        var pendingSwitchIndex: Int?
        var pendingForceClose = false
        var noResponse = false
        var closeStuck = false
        var traffic: TrafficReading?
        var notice: CardNotice?
        var simulated = true
        /// nil: iki örnek sunucu.
        var servers: [SSHServerEntry]?
        /// Kart içindeki kehribar uyarı satırı (dış VPN de açık).
        var alongside: String?
    }

    private static let previewSettings = Settings(defaults: UserDefaults(suiteName: "com.smtbcn.gateglance.snapshot") ?? .standard)
    private static let previewLoginItem = LoginItem()

    /// Panelin tamamı (760x520) hazır bir gezginle.
    static func panelView(
        navigator: PanelNavigator, settings: Settings? = nil, loginItem: LoginItem? = nil
    ) -> some View {
        PanelRootView(navigator: navigator, settings: settings ?? previewSettings, loginItem: loginItem ?? previewLoginItem)
            .frame(width: Metrics.panelSize.width, height: Metrics.panelSize.height)
    }

    /// Panelin tamamı; `configure` ile gezgin istenen ekrana getirilir (form, ayarlar, soru kartı).
    static func panelView(
        vpn: VPNModel, ssh: SSHModel, settings: Settings? = nil, loginItem: LoginItem? = nil,
        configure: (PanelNavigator) -> Void = { _ in }
    ) -> some View {
        let navigator = PanelNavigator(vpn: vpn, ssh: ssh)
        configure(navigator)
        return panelView(navigator: navigator, settings: settings, loginItem: loginItem)
    }

    static func run(directory: String) {
        let outputURL = URL(fileURLWithPath: directory, isDirectory: true)
        try? FileManager.default.createDirectory(at: outputURL, withIntermediateDirectories: true)

        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        // Etkin uygulama gibi çizilsin (anahtar ve belirgin düğme renkleri).
        application.activate()
        settle()

        // Kullanıcının gerçek tercihlerine dokunmamak için ayrı bir UserDefaults alanı.
        let suiteName = "com.smtbcn.gateglance.snapshot"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defaults.removePersistentDomain(forName: suiteName)
        let settings = Settings(defaults: defaults)
        let loginItem = LoginItem()
        let service = FakeVPNService(scenario: .success, timings: .zero)

        let two = sampleEntries(count: 2)
        let three = sampleEntries(count: 3)
        let on: (UUID?) -> TunnelStatus = { TunnelStatus(state: .on(since: sampleSince), profileID: $0) }
        let cases: [PanelCase] = [
            PanelCase(name: "kapali", entries: three, status: { _ in .off }),
            PanelCase(name: "tek-profil", entries: sampleEntries(count: 1), status: { _ in .off }),
            PanelCase(name: "bos", entries: [], status: { _ in .off }, servers: []),
            PanelCase(name: "sifre-yok", entries: [three[2], three[0]], status: { _ in .off }),
            PanelCase(name: "aciliyor", entries: three, status: { TunnelStatus(state: .connecting, profileID: $0) }),
            PanelCase(name: "acik", entries: three, status: on, traffic: sampleTraffic),
            PanelCase(name: "acik-az-once", entries: two, status: { TunnelStatus(state: .on(since: sampleNow.addingTimeInterval(-20)), profileID: $0) },
                      traffic: TrafficReading(received: 2_300, sent: 900)),
            PanelCase(name: "acik-sayac-yok", entries: two, status: on),
            PanelCase(name: "gecis-onayi", entries: three, status: on, pendingSwitchIndex: 1, traffic: sampleTraffic),
            PanelCase(name: "yanit-yok", entries: two, status: on, noResponse: true, traffic: sampleTraffic),
            PanelCase(name: "kapaniyor", entries: two, status: { TunnelStatus(state: .disconnecting, profileID: $0) }),
            PanelCase(name: "kapanmadi", entries: two, status: { TunnelStatus(state: .disconnecting, profileID: $0, closeStuck: true) }, closeStuck: true),
            PanelCase(name: "zorla-kapat-onay", entries: two, status: { TunnelStatus(state: .disconnecting, profileID: $0, closeStuck: true) }, pendingForceClose: true, closeStuck: true),
            PanelCase(name: "koptu", entries: three, status: { TunnelStatus(state: .dropped, profileID: $0) }),
            PanelCase(name: "yanlis-sifre", entries: three, status: { TunnelStatus(state: .failed(.wrongPassword), profileID: $0) }),
            PanelCase(name: "ulasilamadi", entries: two, status: { TunnelStatus(state: .failed(.unreachable), profileID: $0) }),
            PanelCase(name: "kod-isteniyor", entries: two, status: { TunnelStatus(state: .failed(.otpRequired), profileID: $0) }),
            PanelCase(name: "sertifika", entries: two, status: { TunnelStatus(state: .failed(.certificateChanged(old: [digestOld], new: digestNew)), profileID: $0) }),
            PanelCase(name: "sertifika-onay", entries: two, status: { TunnelStatus(state: .failed(.certificateChanged(old: [digestOld], new: digestNew)), profileID: $0) }, pendingTrust: true),
            PanelCase(name: "sertifika-yeni-yok", entries: two, status: { TunnelStatus(state: .failed(.certificateChanged(old: [digestOld], new: nil)), profileID: $0) }),
            PanelCase(name: "disaridan", entries: two, status: { _ in TunnelStatus(state: .external, profileID: nil) }),
            PanelCase(name: "yardimci-yok", entries: two, status: { _ in .off }, notice: .service(.helperUnavailable)),
            PanelCase(name: "yardimci-kurulu-degil", entries: two, status: { TunnelStatus(state: .failed(.helperMissing), profileID: $0) }),
            PanelCase(name: "gercek-kip", entries: two, status: on, traffic: sampleTraffic, simulated: false),
            // Yeni tasarımın özet durumları (kontak sayfası).
            PanelCase(name: "yalniz-vpn", entries: sampleEntries(count: 1), status: { _ in .off }, servers: []),
            PanelCase(name: "vpn-3-sunucu", entries: two, status: on, traffic: sampleTraffic, servers: threeServers()),
            PanelCase(name: "acik-dis-vpn", entries: two, status: on, traffic: sampleTraffic,
                      alongside: "GateGlance dışında başka bir VPN de açık; trafik onun üzerinden gidebilir."),
        ]

        for (suffix, name) in [("acik", NSAppearance.Name.aqua), ("koyu", NSAppearance.Name.darkAqua)] {
            let appearance = NSAppearance(named: name)!
            let dark = name == .darkAqua
            let background = Color(nsColor: .windowBackgroundColor)

            for item in cases {
                let model = VPNModel(
                    service: item.simulated ? service : RealStub(), entries: item.entries,
                    status: item.status(item.entries.first?.id), noResponse: item.noResponse,
                    traffic: item.traffic,
                    trafficHistory: item.traffic == nil ? TrafficHistory() : sampleHistory,
                    trafficUnreadable: item.traffic == nil && item.status(item.entries.first?.id).state.isOn,
                    now: sampleNow
                )
                model.notice = item.notice
                model.alongsideWarning = item.alongside
                model.pendingTrust = item.pendingTrust
                model.pendingForceClose = item.pendingForceClose
                if let index = item.pendingSwitchIndex { model.pendingSwitch = item.entries[index].id }
                let servers = item.servers ?? PreviewSSHSamples.entries()
                let ssh = sshModel(servers, simulated: item.simulated, usage: PreviewHome.usage(for: servers))
                write(
                    SnapshotMode.panelView(vpn: model, ssh: ssh).background(background),
                    appearance: appearance,
                    to: outputURL.appendingPathComponent("panel-\(item.name)-\(suffix).png")
                )
            }

            writeProfileForms(two: two, service: service, appearance: appearance, background: background, suffix: suffix, output: outputURL)

            // Ayarlar: yardımcı yok, kurulu, anahtar dosyada.
            let plainSSH = sshModel([], connector: .notInstalled)
            let vpn = VPNModel(service: service, entries: two, status: .off)
            func settingsShot(_ name: String, _ model: VPNModel) {
                write(panelView(vpn: model, ssh: plainSSH, settings: settings, loginItem: loginItem) { $0.showSettings() }.background(background),
                      appearance: appearance, to: outputURL.appendingPathComponent("\(name)-\(suffix).png"))
            }
            settingsShot("ayarlar", vpn)
            settingsShot("ayarlar-yardimci", VPNModel(service: service, entries: two, status: .off, helperInfo: HelperInfo(vaultKey: .secureEnclave), helperInstalled: true))
            settingsShot("ayarlar-anahtar-dosyada", VPNModel(service: service, entries: two, status: .off, helperInfo: HelperInfo(vaultKey: .file), helperInstalled: true))

            writeMenuBar(appearance: appearance, dark: dark, to: outputURL.appendingPathComponent("menubar-\(suffix).png"))

            writeSSHSnapshots(
                directory: outputURL, suffix: suffix, appearance: appearance, background: background,
                settings: settings, loginItem: loginItem
            )
        }

        writeContactSheet(directory: outputURL)
        verifyPanelPlacement()
        verifyStatusItem()
        verifyMeter()
        print("Anlık görüntüler yazıldı: \(outputURL.path)")
        if !failures.isEmpty {
            for failure in failures { print("HATA: \(failure)") }
            exit(1)
        }
    }

    /// Anahtar pencere olabilen, ekran dışı çizim penceresi.
    private final class SnapshotWindow: NSWindow {
        override var canBecomeKey: Bool { true }
    }

    /// Gerçek (sahte olmayan) hizmet görünümünü çizmek için: hiçbir şey yapmaz.
    struct RealStub: VPNService {
        var isSimulated: Bool { false }
        func profiles() async throws -> [ProfileEntry] { [] }
        func save(_ profile: VPNProfile, newPassword: Secret?) async throws {}
        func delete(id: UUID) async throws {}
        func connect(id: UUID) async throws {}
        func disconnect() async {}
        func statusUpdates() async -> AsyncStream<TunnelStatus> { AsyncStream { $0.finish() } }
    }

    // MARK: Örnek veri

    /// Üç sunucu: bağlı Şifresiz, Şifreli ve VPN isteyen Şifresiz.
    static func threeServers() -> [SSHServerEntry] {
        let keys = [PreviewSSHSamples.ed25519]
        return [
            SSHServerEntry(server: SSHServer(alias: "sunucu1", host: "sunucu1.example.com", username: "deneme", mode: .passwordless, hostKeys: keys),
                           hasPassword: true, hasPrivateKey: false, hasPassphrase: false),
            SSHServerEntry(server: SSHServer(alias: "sunucu2", host: "sunucu2.example.com", username: "deneme", mode: .prompt, hostKeys: keys),
                           hasPassword: false, hasPrivateKey: false, hasPassphrase: false),
            SSHServerEntry(server: SSHServer(alias: "sunucu3", host: "sunucu3.example.com", username: "deneme", mode: .passwordless,
                                             accessEnabled: false, hostKeys: keys),
                           hasPassword: false, hasPrivateKey: true, hasPassphrase: false),
        ]
    }

    // MARK: Kontak sayfası

    /// Seçili durumlar açık ve koyu temada yan yana, adlarıyla: `panel-durumlar.png` (1x).
    static func writeContactSheet(directory: URL) {
        let items: [(String, String)] = [
            ("Bağlı", "panel-acik"), ("Kapalı", "panel-kapali"), ("Bağlanıyor", "panel-aciliyor"), ("Kapanıyor", "panel-kapaniyor"),
            ("Hata: yanlış şifre", "panel-yanlis-sifre"), ("Kopma", "panel-koptu"), ("Dışarıdan açık", "panel-disaridan"),
            ("Sertifika değişti", "panel-sertifika"), ("Bağlı + dış VPN uyarısı", "panel-acik-dis-vpn"), ("İlk açılış (boş)", "panel-bos"),
            ("Yalnız VPN", "panel-yalniz-vpn"), ("VPN + 3 sunucu", "panel-vpn-3-sunucu"),
            ("Profil formu", "profil-kayitli"), ("Ayarlar", "ayarlar"),
        ]
        let gap: CGFloat = 24, label: CGFloat = 26, columns = 2
        struct Tile { let title: String; let light: NSImage; let dark: NSImage }
        let tiles: [Tile] = items.compactMap { item in
            guard let light = NSImage(contentsOf: directory.appendingPathComponent("\(item.1)-acik.png")),
                  let dark = NSImage(contentsOf: directory.appendingPathComponent("\(item.1)-koyu.png")) else {
                failures.append("kontak sayfası: \(item.1) görüntüsü yok")
                return nil
            }
            return Tile(title: item.0, light: light, dark: dark)
        }
        func size(_ tile: Tile) -> NSSize {
            NSSize(width: tile.light.size.width + gap / 2 + tile.dark.size.width, height: label + max(tile.light.size.height, tile.dark.size.height))
        }
        let rows = stride(from: 0, to: tiles.count, by: columns).map { Array(tiles[$0..<min($0 + columns, tiles.count)]) }
        let width = rows.map { $0.reduce(gap) { $0 + size($1).width + gap } }.max() ?? 0
        let height = rows.reduce(gap) { $0 + ($1.map { size($0).height }.max() ?? 0) + gap }
        let sheet = NSImage(size: NSSize(width: width, height: height), flipped: true) { _ in
            NSColor(white: 0.55, alpha: 1).setFill()
            NSRect(x: 0, y: 0, width: width, height: height).fill()
            var y = gap
            for row in rows {
                var x = gap
                for tile in row {
                    let title = NSAttributedString(string: tile.title, attributes: [
                        .font: NSFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: NSColor.white,
                    ])
                    title.draw(at: NSPoint(x: x, y: y + 2))
                    tile.light.draw(in: NSRect(x: x, y: y + label, width: tile.light.size.width, height: tile.light.size.height),
                                    from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                    let darkX = x + tile.light.size.width + gap / 2
                    tile.dark.draw(in: NSRect(x: darkX, y: y + label, width: tile.dark.size.width, height: tile.dark.size.height),
                                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                    x += size(tile).width + gap
                }
                y += (row.map { size($0).height }.max() ?? 0) + gap
            }
            return true
        }
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(width), pixelsHigh: Int(height), bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return }
        rep.size = NSSize(width: width, height: height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        sheet.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()
        try? rep.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent("panel-durumlar.png"))
    }

    static func sampleEntries(count: Int) -> [ProfileEntry] {
        let all = [
            ProfileEntry(profile: VPNProfile(name: "Ofis VPN", host: "vpn.example.com", username: "deneme"), hasPassword: true),
            ProfileEntry(profile: VPNProfile(name: "Yedek VPN", host: "yedek.example.com", username: "deneme"), hasPassword: true),
            ProfileEntry(profile: VPNProfile(name: "Deneme", host: "deneme.example.com", username: "deneme"), hasPassword: false),
        ]
        return Array(all.prefix(count))
    }

    // MARK: Çizim

    static func write<V: View>(_ view: V, appearance: NSAppearance, to url: URL) {
        let hosting = NSHostingView(rootView: view.environment(\.controlActiveState, .key))
        var size = hosting.fittingSize
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = SnapshotWindow(contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size),
                                    styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = appearance
        window.contentView = hosting
        // Etkin pencere gibi çizilsin; pencere ekran dışındadır.
        window.makeKeyAndOrderFront(nil)
        settle()
        // İlk ölçüm yerleşimden önce yapıldığı için içerik büyüyebilir: boyutu yerleşimden sonra yeniden al.
        for _ in 0..<3 {
            hosting.layoutSubtreeIfNeeded()
            let measured = hosting.fittingSize
            if abs(measured.width - size.width) < 0.5, abs(measured.height - size.height) < 0.5 { break }
            size = measured
            window.setContentSize(size)
            hosting.frame = NSRect(origin: .zero, size: size)
            settle()
        }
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
            ("Kapalı", .off, 0), ("Açılıyor", .connecting, 0), ("Açılıyor 2", .connecting, 1), ("Açık", .on, 0),
            ("Kapanıyor", .disconnecting, 0), ("Kapanıyor 2", .disconnecting, 1), ("Koptu", .dropped, 0), ("Yanıt yok", .noResponse, 0), ("Hata", .failed, 0),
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

    // MARK: Sayaç denetimi

    /// Sahte hizmetle bağlanıp paneli açar: sayaç yalnız panel açıkken akar, kapanınca durur.
    private static func verifyMeter() {
        let profile = VPNProfile(name: "Deneme", host: "vpn.example.com", username: "deneme")
        let service = FakeVPNService(scenario: .success, timings: .zero, seed: [(profile, Secret("deneme"))])
        let model = VPNModel(service: service)
        model.start()
        settle()
        model.connect(profile.id)
        settle()
        print("Sayaç: panel kapalı, bağlı=\(model.status.state.isOn) sayaç=\(model.traffic == nil ? "yok" : "var")")
        model.setPanelVisible(true)
        let first = model.traffic
        RunLoop.main.run(until: Date().addingTimeInterval(4.5))
        let second = model.traffic
        print("Sayaç: panel açık, ilk=\(first?.received ?? 0) 4,5 sn sonra=\(second?.received ?? 0) artış=\((second?.received ?? 0) > (first?.received ?? 0))")
        model.setPanelVisible(false)
        RunLoop.main.run(until: Date().addingTimeInterval(2.5))
        print("Sayaç: panel kapandı, sayaç=\(model.traffic == nil ? "yok" : "var")")
    }

    // MARK: Profil formları

    /// Profil formu: boş, hatalı, kayıtlı, gelişmiş alanlar açık ve onayı reddedilmiş; hepsi panelin sağ sütununda.
    private static func writeProfileForms(
        two: [ProfileEntry], service: FakeVPNService, appearance: NSAppearance, background: Color, suffix: String, output: URL
    ) {
        func shot(_ name: String, entries: [ProfileEntry] = two, editing id: UUID?, _ configure: (ProfileEditorModel) -> Void = { _ in }) {
            let vpn = VPNModel(service: service, entries: entries, status: .off)
            let view = panelView(vpn: vpn, ssh: sshModel(PreviewSSHSamples.entries())) { navigator in
                navigator.showProfileEditor(for: id)
                if let model = navigator.profileEditor { configure(model) }
            }
            write(view.background(background), appearance: appearance, to: output.appendingPathComponent("\(name)-\(suffix).png"))
        }
        shot("profil-bos", editing: nil)
        shot("profil-hatali", editing: nil) { model in
            model.prepareInvalidPreview(
                ProfileDraft(name: "Ofis VPN", host: "-o ProxyCommand=x", port: "99999", username: "deneme#1",
                             trustedCerts: "abc123", realm: "", probeAddress: "10.0.0.1"),
                password: ""
            )
        }
        shot("profil-kayitli", editing: two[0].id)
        var advanced = two
        advanced[0].profile.realm = "kurumsal"
        advanced[0].profile.probeAddress = "10.0.0.1:443"
        shot("profil-gelismis", entries: advanced, editing: two[0].id)
        shot("profil-onay-reddedildi", editing: two[0].id) { $0.formError = ProfileChangePolicy.deniedMessage }
    }

    // MARK: Panel yerleşimi

    /// Panel konumu: simgenin altında ortalı, ekran kenarında kıstırılmış, küçük ekranda küçülmüş.
    private static func verifyPanelPlacement() {
        let visible = NSRect(x: 0, y: 59, width: 1920, height: 990)
        let icon = NSRect(x: 1106, y: 1050, width: 34, height: 30)
        let normal = PanelController.frame(anchor: icon, visible: visible)
        if normal.size != Metrics.panelSize { failures.append("panel yerleşimi: boyut \(normal.size)") }
        if abs(normal.midX - icon.midX) > 0.5 || normal.maxY > icon.minY { failures.append("panel yerleşimi: simgenin altında ortalı değil \(normal)") }
        let edge = PanelController.frame(anchor: NSRect(x: 1890, y: 1050, width: 34, height: 30), visible: visible)
        if edge.maxX > visible.maxX - 8 + 0.5 { failures.append("panel yerleşimi: sağ kenardan taştı \(edge)") }
        let small = PanelController.frame(anchor: icon, visible: NSRect(x: 0, y: 0, width: 700, height: 480))
        if small.width > 700 - 16 + 0.5 || small.height > 480 - 16 + 0.5 { failures.append("panel yerleşimi: küçük ekrana sığmadı \(small)") }
        print("Panel yerleşimi: normal=\(NSStringFromRect(normal)) kenar=\(NSStringFromRect(edge)) küçük=\(NSStringFromRect(small))")
    }

    // MARK: Gerçek pencere denetimi

    /// Durum çubuğu öğesini gerçekten oluşturup penceresinin konumunu ve simgesini yazar.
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
    }
}
