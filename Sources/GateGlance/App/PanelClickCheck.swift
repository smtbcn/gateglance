import AppKit
import GateGlanceCore

/// Gerçek hizmetin gecikmesini taklit eden sarmalayıcı: bağlanma ve kapatma isteği hizmete `delay` sonra ulaşır.
/// Yalnız deneme kipinde (`GATEGLANCE_FAKE_SCENARIO`) `GATEGLANCE_FAKE_CONNECT_DELAY_MS` ile kullanılır;
/// `GATEGLANCE_FAKE_CONNECT_REJECT=1` bağlanma isteğini gecikmeden sonra reddeder (sistem onayı verilmedi).
struct LatencyVPNService: VPNService {
    let base: VPNService
    let delay: Duration
    let rejectConnect: Bool

    var isSimulated: Bool { base.isSimulated }
    func profiles() async throws -> [ProfileEntry] { try await base.profiles() }
    func save(_ profile: VPNProfile, newPassword: Secret?) async throws { try await base.save(profile, newPassword: newPassword) }
    func delete(id: UUID) async throws { try await base.delete(id: id) }
    func connect(id: UUID) async throws {
        try? await Task.sleep(for: delay)
        if rejectConnect { throw VPNServiceError.authorizationRequired }
        try await base.connect(id: id)
    }
    func disconnect() async {
        try? await Task.sleep(for: delay)
        await base.disconnect()
    }
    func forceClose() async throws { try await base.forceClose() }
    func refresh() async { await base.refresh() }
    func reconnect() async -> Bool { await base.reconnect() }
    func helperInfo() async -> HelperInfo? { await base.helperInfo() }
    func statusUpdates() async -> AsyncStream<TunnelStatus> { await base.statusUpdates() }
}

/// `GATEGLANCE_SELF_CHECK=panel-click` (yalnız deneme kipinde): paneli açar, soldaki açma anahtarına süreç içinden gerçek
/// `NSEvent` fare olayları yollar (kaydırma yok, tek tık) ve karttaki durumun ne zaman değiştiğini ölçer. Fare ya da
/// ekran ele geçirilmez: olaylar `NSApp.postEvent` ve `NSWindow.sendEvent` ile yalnız bu sürecin penceresine gider.
/// Çıktı satırları `ok`/`HATA` ile başlar; bir HATA varsa süreç 1 ile biter.
@MainActor
final class PanelClickCheck {
    private let model: VPNModel
    private let panel: PanelController
    private var failures = 0
    /// Tek tıktan sonra kartın "Bağlanıyor…" ya da "Kapanıyor…" göstermesi için üst sınır.
    static let budget: TimeInterval = 0.1

    init(model: VPNModel, panel: PanelController) {
        self.model = model
        self.panel = panel
    }

    func run() async {
        log("başlangıç: uygulama etkin=\(NSApp.isActive)")
        guard await waitUntil(3, { !self.model.entries.isEmpty }) else { return finish("profiller yüklenmedi") }
        let rejecting = ProcessInfo.processInfo.environment["GATEGLANCE_FAKE_CONNECT_REJECT"] == "1"

        // 1) Panel, uygulama etkin değilken açılır (menü simgesine ilk tık gibi). Durum öğesinin yerleşmesi beklenir.
        // Durum öğesi menü çubuğuna yerleşmeden panel açılamaz; birkaç kez denenir.
        await spin(0.8)
        panel.show()
        await spin(0.35)
        guard let window = panel.window else { return finish("panel penceresi yok (açık=\(panel.isOpen))") }
        log("panel açıldı: pencere anahtar=\(window.isKeyWindow) uygulama etkin=\(NSApp.isActive) ilk yanıtlayan=\(describe(window.firstResponder))")
        if KeyboardFocusVisibility.shared.isKeyboardNavigating { fail("fareyle açılan panelde odak halkası görünür durumda") }
        else { pass("fareyle açılan panelde odak halkası görünmüyor") }

        // 2) Bağlan: tek tık (kaydırma yok). Hizmet yanıtı gecikse de kart hemen "Bağlanıyor…", anahtar açık; ekran değişmez.
        await clickAndMeasure(in: window, expectTitle: "Bağlanıyor…", expectSwitch: "açık", phase: "bağlan (panel anahtar=\(window.isKeyWindow))")
        if rejecting {
            // Ret gelince kart eski durumuna döner ve uyarı gösterir.
            let reverted = await waitUntil(3) { self.model.cardText.title == "Bağlı değil" && self.model.notice != nil }
            reverted ? pass("ret gelince kart 'Bağlı değil' durumuna döndü, anahtar \(Self.switchValue(in: window)), uyarı: \(model.notice?.message ?? "-")")
                : fail("ret sonrası kart dönmedi: \(model.cardText.title)")
            if Self.switchValue(in: window) != "kapalı" { fail("ret sonrası anahtar kapalıya dönmedi") }
            return finish(nil)
        }
        guard await waitUntil(6, { self.model.status.state.isOn }) else { return finish("bağlantı kurulmadı: \(model.status.state)") }
        pass("bağlantı kuruldu")
        panel.navigator.route == .home ? pass("anahtar ekranı değiştirmedi (ana sayfa)") : fail("anahtar ekranı değiştirdi: \(panel.navigator.route)")

        // 3) Kapat: tek tık. Kart hemen "Kapanıyor…", anahtar kapalı.
        await clickAndMeasure(in: window, expectTitle: "Kapanıyor…", expectSwitch: "kapalı", phase: "kapat (panel anahtar=\(window.isKeyWindow))")
        guard await waitUntil(6, { self.model.status.state == .off }) else { return finish("bağlantı kapanmadı: \(model.status.state)") }
        pass("bağlantı kapandı")

        // 4) Panel anahtar değilken: başka bir pencere anahtar olur. Panel açık kalır; ilk tık yine işlemeli.
        let other = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 40, height: 40), styleMask: [.titled], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        other.makeKeyAndOrderFront(nil)
        await spin(0.3)
        if panel.isOpen, let shown = panel.window {
            log("başka pencere anahtar: panel açık, panel anahtar=\(shown.isKeyWindow)")
            await clickAndMeasure(in: shown, expectTitle: "Bağlanıyor…", expectSwitch: "açık", phase: "bağlan (panel anahtar=\(shown.isKeyWindow))")
            _ = await waitUntil(6, { self.model.status.state.isOn })
            model.disconnect()
            _ = await waitUntil(6, { self.model.status.state == .off })
        } else {
            fail("başka pencere anahtar olunca panel kapandı")
        }
        other.orderOut(nil)

        // 5) Klavye: Tab ile odak halkası görünür olur.
        if !panel.isOpen {
            panel.show()
            await spin(0.35)
        }
        guard let shownPanel = panel.window else { return finish("panel yeniden açılmadı") }
        let tab = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: shownPanel.windowNumber, context: nil, characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48
        )
        if let tab { NSApp.postEvent(tab, atStart: false) }
        await spin(0.2)
        KeyboardFocusVisibility.shared.isKeyboardNavigating ? pass("Tab sonrası odak halkası görünür") : fail("Tab sonrası odak halkası görünmedi")
        panel.hide()
        await spin(0.2)
        await checkActivationPolicy()
        await checkIconToggle()
        await checkEscape()
        await checkUnsavedQuestion()
        await checkSecretsAndLastScreen()
        panel.hide()
        finish(nil)
    }

    // MARK: Etkinleştirme kipi

    /// Panel kapalıyken yalnız menü çubuğunda (`.accessory`), açıkken Dock ve Cmd+Tab'da (`.regular`).
    private func checkActivationPolicy() async {
        NSApp.activationPolicy() == .accessory ? pass("panel kapalıyken yalnız menü çubuğunda (.accessory)") : fail("kapalıyken kip \(NSApp.activationPolicy().rawValue)")
        panel.show()
        await spin(0.4)
        NSApp.activationPolicy() == .regular ? pass("panel açıkken Dock ve Cmd+Tab'da (.regular)") : fail("açıkken kip \(NSApp.activationPolicy().rawValue)")
        panel.hide()
        await spin(0.3)
        NSApp.activationPolicy() == .accessory ? pass("panel kapanınca yeniden .accessory") : fail("kapanınca kip \(NSApp.activationPolicy().rawValue)")
    }

    // MARK: Simge, Esc, soru kartı

    /// Menü simgesi tek olayda açar ve kapatır; art arda iki tık gecikme beklemeden aç-kapa yapar.
    private func checkIconToggle() async {
        panel.toggleFromStatusItem()
        panel.isOpen ? pass("simge tıklaması: panel tek olayda açıldı") : fail("simge tıklaması paneli açmadı")
        await spin(0.3)
        panel.toggleFromStatusItem()
        !panel.isOpen ? pass("simge tıklaması: panel tek olayda kapandı (gecikme yok)") : fail("ikinci simge tıklaması paneli kapatmadı")
        await spin(0.2)
        panel.toggleFromStatusItem()
        panel.isOpen ? pass("kapandıktan hemen sonra simge yeniden açtı") : fail("kapandıktan hemen sonra simge açmadı")
        await spin(0.3)
    }

    /// Esc paneli kapatır (kaydedilmemiş yazı yokken); işaretli metin varken Esc pencereye ait değildir (denetlenemez, yalnız kodda).
    private func checkEscape() async {
        if !panel.isOpen { panel.show(); await spin(0.3) }
        guard let window = panel.window else { return fail("Esc denetimi: panel yok") }
        Self.sendEscape(to: window)
        await spin(0.3)
        !panel.isOpen ? pass("Esc paneli kapattı") : fail("Esc paneli kapatmadı")
        NSApp.activationPolicy() == .accessory ? pass("Esc sonrası .accessory") : fail("Esc sonrası kip \(NSApp.activationPolicy().rawValue)")
    }

    /// Yarım formda Esc ve simge soru açar; "Düzenlemeye dön" formu korur, "Kaydetmeden kapat" kapatır ve formu sıfırlar.
    private func checkUnsavedQuestion() async {
        let navigator = panel.navigator
        panel.show()
        await spin(0.3)
        navigator.showProfileEditor(for: nil)
        await spin(0.1)
        navigator.profileEditor?.draft.name = "Yarım profil"
        guard let window = panel.window else { return fail("soru denetimi: panel yok") }

        Self.sendEscape(to: window)
        await spin(0.2)
        panel.isOpen && navigator.question != nil ? pass("yarım formda Esc: panel açık, soru kartı çıktı (\(navigator.question?.confirmTitle ?? "-"))")
            : fail("yarım formda Esc: açık=\(panel.isOpen) soru=\(navigator.question != nil)")
        navigator.question?.cancelTitle == "Düzenlemeye dön" ? pass("güvenli düğme 'Düzenlemeye dön'") : fail("güvenli düğme adı: \(navigator.question?.cancelTitle ?? "-")")

        // Birinci yanıt: Esc soruyu iptal eder; form yerinde kalır.
        Self.sendEscape(to: window)
        await spin(0.2)
        panel.isOpen && navigator.question == nil && navigator.route == .profileEditor && navigator.profileEditor?.draft.name == "Yarım profil"
            ? pass("soruda Esc: soru kapandı, panel ve yazı yerinde")
            : fail("soruda Esc: açık=\(panel.isOpen) soru=\(navigator.question != nil) ekran=\(navigator.route)")

        // Simge tıklaması da aynı soruyu açar.
        panel.toggleFromStatusItem()
        await spin(0.2)
        panel.isOpen && navigator.question != nil ? pass("yarım formda simge tıklaması: panel açık, soru kartı çıktı") : fail("simge tıklaması soru açmadı (açık=\(panel.isOpen))")

        // İkinci yanıt: "Kaydetmeden kapat".
        await navigator.confirmQuestion()
        await spin(0.3)
        !panel.isOpen ? pass("Kaydetmeden kapat: panel kapandı") : fail("Kaydetmeden kapat paneli kapatmadı")
        panel.show()
        await spin(0.3)
        navigator.route == .home && navigator.profileEditor == nil
            ? pass("yeniden açılınca ana sayfa, yazılanlar silinmiş")
            : fail("yeniden açılış: ekran=\(navigator.route) ad='\(navigator.profileEditor?.draft.name ?? "-")'")
    }

    /// Kapanınca formdaki şifre silinir; yeniden açılınca ana sayfadan başlanır (kaydedilmemiş yazı varsa form kalır).
    private func checkSecretsAndLastScreen() async {
        let navigator = panel.navigator
        if !panel.isOpen { panel.show(); await spin(0.3) }
        // Form açıkken kapanış (Kaydetmeden kapat dışında, ör. süreç içi hide): şifre silinir, model yerinde kalır.
        navigator.showProfileEditor(for: navigator.vpn.entries.first?.id)
        await spin(0.1)
        navigator.profileEditor?.password = "gizli-deneme"
        let model = navigator.profileEditor
        panel.hide()
        await spin(0.2)
        model?.password == "" ? pass("kapanınca profil formunun şifresi silindi") : fail("kapanınca şifre silinmedi")
        panel.show()
        await spin(0.3)
        navigator.route == .home ? pass("yeniden açılınca ana sayfa (temiz form atıldı)") : fail("yeniden açılış ekranı \(navigator.route)")
        navigator.showProfileEditor(for: nil)
        await spin(0.1)
        navigator.profileEditor?.draft.name = "Yarım profil"
        panel.hide()
        await spin(0.2)
        panel.show()
        await spin(0.3)
        navigator.route == .profileEditor && navigator.profileEditor?.draft.name == "Yarım profil"
            ? pass("kaydedilmemiş yazı varken yeniden açılınca form yerinde")
            : fail("yazılı form kayboldu: ekran=\(navigator.route)")
        navigator.back()
        if navigator.question != nil { await navigator.confirmQuestion() }
        await spin(0.1)

        // Sunucu formundaki şifre ve ayrıntı ekranı.
        navigator.showServerEditor(for: nil)
        navigator.serverEditor?.startManually()
        navigator.serverEditor?.password = "gizli-deneme"
        let server = navigator.serverEditor
        panel.hide()
        await spin(0.2)
        server?.password == "" ? pass("kapanınca sunucu formunun şifresi silindi") : fail("sunucu şifresi silinmedi")
        panel.show()
        await spin(0.3)
        navigator.back()
        // Kaydedilmemiş yazı yok (şifre silindi, alanlar boş): geri doğrudan çıkar ya da soru sorar; soruysa onaylanır.
        if navigator.question != nil { await navigator.confirmQuestion() }
        await spin(0.1)
        if let second = navigator.ssh.entries.last {
            navigator.select(.server(second.id))
            await spin(0.1)
            panel.hide()
            await spin(0.2)
            panel.show()
            await spin(0.3)
            navigator.route == .home ? pass("yeniden açılınca ayrıntı değil ana sayfa") : fail("ana sayfa yerine: \(navigator.route)")
        }
        panel.hide()
        await spin(0.2)
    }

    /// Esc tuşu olayı doğrudan pencereye gider (gerçek klavye yolu: `PanelWindow.sendEvent`).
    static func sendEscape(to window: NSWindow) {
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53
        ) else { return }
        window.sendEvent(event)
    }

    private static func firstTextField(in root: NSView?) -> NSTextField? {
        guard let root else { return nil }
        if let field = root as? NSTextField, field.isEditable { return field }
        for sub in root.subviews { if let found = firstTextField(in: sub) { return found } }
        return nil
    }

    private static func buttons(in root: NSView?) -> [NSButton] {
        guard let root else { return [] }
        var found: [NSButton] = []
        if let button = root as? NSButton, !button.title.isEmpty { found.append(button) }
        for sub in root.subviews { found += buttons(in: sub) }
        return found
    }

    // MARK: Tıklama

    private func clickAndMeasure(in window: NSWindow, expectTitle: String, expectSwitch: String, phase: String) async {
        guard let point = Self.locateCardSwitch(in: window) else {
            fail("\(phase): soldaki anahtar bulunamadı")
            return
        }
        let before = model.cardText.title
        let start = Date()
        Self.click(at: point, in: window)
        var seen: TimeInterval?
        var switchAtSeen = "?"
        var samples: [String] = []
        var nextSample = 0.05
        while Date().timeIntervalSince(start) < 1.5 {
            let elapsed = Date().timeIntervalSince(start)
            if elapsed >= nextSample {
                samples.append("\(Int(nextSample * 1000))ms:\(Self.switchValue(in: window))/\(model.cardText.title)")
                nextSample += nextSample < 0.4 ? 0.15 : 0.4
            }
            if model.cardText.title == expectTitle, seen == nil {
                seen = elapsed
                switchAtSeen = Self.switchValue(in: window)
            }
            if seen != nil, elapsed > 0.5 { break }
            await spin(0.005)
        }
        log("      örnekler: \(samples.joined(separator: ", "))")
        if let seen, seen <= Self.budget {
            pass("\(phase): '\(before)' → '\(expectTitle)' \(Int(seen * 1000)) ms")
            if switchAtSeen == expectSwitch { pass("\(phase): anahtar hemen \(expectSwitch)") }
            else { fail("\(phase): anahtar \(switchAtSeen), beklenen \(expectSwitch)") }
        } else if let seen {
            fail("\(phase): '\(expectTitle)' \(Int(seen * 1000)) ms sonra geldi (sınır \(Int(Self.budget * 1000)) ms)")
        } else {
            fail("\(phase): tek tıktan 1,5 sn sonra kart hâlâ '\(model.cardText.title)' (anahtar: \(Self.switchValue(in: window)))")
        }
    }

    /// Fare düğmesi bırakma olayı kuyruğa, basma olayı doğrudan pencereye: AppKit denetimlerinin izleme döngüsü
    /// bırakmayı kuyruktan okur, SwiftUI hareketleri iki olayı da pencereden alır. Sürükleme olayı yoktur.
    static func click(at point: NSPoint, in window: NSWindow) {
        func event(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
            )
        }
        guard let down = event(.leftMouseDown), let up = event(.leftMouseUp) else { return }
        NSApp.postEvent(up, atStart: false)
        window.sendEvent(down)
    }

    // MARK: Erişilebilirlik ağacı

    /// Kart anahtarının pencere koordinatındaki merkezi: önce görünümün bildirdiği çerçeve (`AutomationFrames`),
    /// yoksa hiyerarşideki ilk `NSSwitch` (eski `Toggle`).
    static func locateCardSwitch(in window: NSWindow) -> NSPoint? {
        if let frame = AutomationFrames.shared.frames[AutomationFrames.vpnSwitch], let host = window.contentView {
            // Kök görünüm pencerenin içeriğini baştan sona doldurur; çerçeve sol üst köken, AppKit sol alt köken.
            let local = NSPoint(x: frame.midX, y: frame.midY)
            let flipped = host.isFlipped ? local : NSPoint(x: local.x, y: host.bounds.height - local.y)
            return host.convert(flipped, to: nil)
        }
        guard let control = firstSwitch(in: window.contentView) else { return nil }
        return control.convert(NSPoint(x: control.bounds.midX, y: control.bounds.midY), to: nil)
    }

    static func switchValue(in window: NSWindow) -> String {
        if let value = AutomationFrames.shared.values[AutomationFrames.vpnSwitch] { return value }
        guard let control = firstSwitch(in: window.contentView) else { return "?" }
        return control.state == .on ? "açık" : "kapalı"
    }

    private static func firstSwitch(in root: NSView?) -> NSSwitch? {
        guard let root else { return nil }
        if let control = root as? NSSwitch { return control }
        for sub in root.subviews { if let found = firstSwitch(in: sub) { return found } }
        return nil
    }

    static func accessibilityFrame(label: String, in window: NSWindow) -> NSRect? {
        find(label: label, in: window.contentView)?.accessibilityFrame()
    }

    static func accessibilityValue(label: String, in window: NSWindow) -> String? {
        find(label: label, in: window.contentView)?.accessibilityValue() as? String
    }

    /// Erişilebilirlik ağacında etiketi verilen ilk öğe (SwiftUI öğeleri `NSAccessibilityProtocol` uygular).
    static func find(label: String, in root: Any?) -> NSAccessibilityProtocol? {
        guard let root else { return nil }
        var queue: [Any] = [root]
        var visited = 0
        while !queue.isEmpty, visited < 5000 {
            let next = queue.removeFirst()
            visited += 1
            guard let element = next as? NSAccessibilityProtocol else { continue }
            if element.accessibilityLabel() == label { return element }
            if let children = element.accessibilityChildren() { queue.append(contentsOf: children) }
        }
        return nil
    }

    static func dump(_ root: Any?) -> [String] {
        guard let root else { return [] }
        var queue: [(Any, Int)] = [(root, 0)]
        var lines: [String] = []
        while !queue.isEmpty, lines.count < 400 {
            let (next, depth) = queue.removeFirst()
            guard let element = next as? NSAccessibilityProtocol else { lines.append("\(depth):?\(type(of: next))"); continue }
            lines.append("\(depth):\(element.accessibilityRole()?.rawValue ?? "-"):\(element.accessibilityLabel() ?? "")")
            for child in element.accessibilityChildren() ?? [] { queue.append((child, depth + 1)) }
        }
        return lines
    }

    static func views(_ root: NSView?, depth: Int = 0) -> [String] {
        guard let root else { return [] }
        var out = ["\(depth):\(type(of: root))\(NSStringFromRect(root.frame))"]
        for sub in root.subviews { out += views(sub, depth: depth + 1) }
        return out
    }

    // MARK: Yardımcılar

    private func describe(_ responder: NSResponder?) -> String {
        guard let responder else { return "yok" }
        return String(describing: type(of: responder))
    }

    private func spin(_ seconds: TimeInterval) async {
        try? await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
    }

    private func waitUntil(_ seconds: TimeInterval, _ condition: () -> Bool) async -> Bool {
        let start = Date()
        while Date().timeIntervalSince(start) < seconds {
            if condition() { return true }
            await spin(0.01)
        }
        return condition()
    }

    private func pass(_ text: String) { log("ok    \(text)") }
    private func fail(_ text: String) { failures += 1; log("HATA  \(text)") }
    private func log(_ text: String) { print(text); fflush(stdout) }

    private func finish(_ error: String?) {
        if let error { fail(error) }
        log(failures == 0 ? "SONUÇ: geçti" : "SONUÇ: \(failures) hata")
        exit(failures == 0 ? 0 : 1)
    }
}
