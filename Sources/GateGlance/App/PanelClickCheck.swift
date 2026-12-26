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

/// `GATEGLANCE_SELF_CHECK=panel-click` (yalnız deneme kipinde): paneli açar, kartın anahtarına süreç içinden gerçek
/// `NSEvent` fare olayları yollar (kaydırma yok, tek tık) ve karttaki durumun ne zaman değiştiğini ölçer. Fare ya da
/// ekran ele geçirilmez: olaylar `NSApp.postEvent` ve `NSWindow.sendEvent` ile yalnız bu sürecin penceresine gider.
/// Çıktı satırları `ok`/`HATA` ile başlar; bir HATA varsa süreç 1 ile biter.
@MainActor
final class PanelClickCheck {
    private let model: VPNModel
    private let menuBar: MenuBarController
    private let windows: WindowCoordinator
    private var failures = 0
    /// Tek tıktan sonra kartın "Bağlanıyor…" ya da "Kapanıyor…" göstermesi için üst sınır.
    static let budget: TimeInterval = 0.1

    init(model: VPNModel, menuBar: MenuBarController, windows: WindowCoordinator) {
        self.model = model
        self.menuBar = menuBar
        self.windows = windows
    }

    func run() async {
        log("başlangıç: uygulama etkin=\(NSApp.isActive)")
        guard await waitUntil(3, { !self.model.entries.isEmpty }) else { return finish("profiller yüklenmedi") }
        let rejecting = ProcessInfo.processInfo.environment["GATEGLANCE_FAKE_CONNECT_REJECT"] == "1"

        // 1) Panel, uygulama etkin değilken açılır (menü simgesine ilk tık gibi). Durum öğesinin yerleşmesi beklenir.
        // Durum öğesi menü çubuğuna yerleşmeden panel açılamaz; birkaç kez denenir.
        var attempts = 0
        repeat {
            await spin(0.5)
            menuBar.showPopover()
            await spin(0.35)
            attempts += 1
        } while menuBar.popoverWindow == nil && attempts < 8
        guard let window = menuBar.popoverWindow else { return finish("panel penceresi yok (açık=\(menuBar.isPopoverShown))") }
        log("panel açıldı: pencere anahtar=\(window.isKeyWindow) uygulama etkin=\(NSApp.isActive) ilk yanıtlayan=\(describe(window.firstResponder))")
        if KeyboardFocusVisibility.shared.isKeyboardNavigating { fail("fareyle açılan panelde odak halkası görünür durumda") }
        else { pass("fareyle açılan panelde odak halkası görünmüyor") }

        // 2) Bağlan: tek tık (kaydırma yok). Hizmet yanıtı gecikse de kart hemen "Bağlanıyor…", anahtar açık.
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

        // 3) Kapat: tek tık. Kart hemen "Kapanıyor…", anahtar kapalı.
        await clickAndMeasure(in: window, expectTitle: "Kapanıyor…", expectSwitch: "kapalı", phase: "kapat (panel anahtar=\(window.isKeyWindow))")
        guard await waitUntil(6, { self.model.status.state == .off }) else { return finish("bağlantı kapanmadı: \(model.status.state)") }
        pass("bağlantı kapandı")

        // 4) Panel anahtar değilken: başka bir pencere anahtar olur. Geçici panel bunda kapanırsa "anahtar olmayan açık
        // panel" durumu hiç oluşmaz; açık kalırsa ilk tık yine işlemeli.
        let other = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 40, height: 40), styleMask: [.titled], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        other.makeKeyAndOrderFront(nil)
        await spin(0.3)
        if menuBar.isPopoverShown, let panel = menuBar.popoverWindow {
            log("başka pencere anahtar: panel açık, panel anahtar=\(panel.isKeyWindow)")
            await clickAndMeasure(in: panel, expectTitle: "Bağlanıyor…", expectSwitch: "açık", phase: "bağlan (panel anahtar=\(panel.isKeyWindow))")
            _ = await waitUntil(6, { self.model.status.state.isOn })
            model.disconnect()
            _ = await waitUntil(6, { self.model.status.state == .off })
        } else {
            pass("başka pencere anahtar olunca geçici panel kapandı (anahtar olmayan açık panel oluşmuyor)")
        }
        other.orderOut(nil)

        // 5) Klavye: panel yeniden açılır; Tab ile odak halkası görünür olur.
        if !menuBar.isPopoverShown {
            menuBar.showPopover()
            await spin(0.35)
        }
        guard let panel = menuBar.popoverWindow else { return finish("panel yeniden açılmadı") }
        let tab = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: panel.windowNumber, context: nil, characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48
        )
        if let tab { NSApp.postEvent(tab, atStart: false) }
        await spin(0.2)
        KeyboardFocusVisibility.shared.isKeyboardNavigating ? pass("Tab sonrası odak halkası görünür") : fail("Tab sonrası odak halkası görünmedi")
        menuBar.closePopover()
        await spin(0.2)
        await checkWindows()
        finish(nil)
    }

    // MARK: Pencereler, Dock ve kaydedilmemiş form

    private func checkWindows() async {
        NSApp.activationPolicy() == .accessory ? pass("pencere yokken yalnız menü çubuğunda (.accessory)") : fail("başlangıç kipi \(NSApp.activationPolicy().rawValue)")
        windows.showEditor(for: nil)
        await spin(0.4)
        guard let editor = windows.openWindows.first else { return fail("profil penceresi açılmadı") }
        NSApp.activationPolicy() == .regular ? pass("pencere açıkken Dock ve Cmd+Tab'da (.regular)") : fail("pencere açıkken kip \(NSApp.activationPolicy().rawValue)")
        let edit = NSApp.mainMenu?.items.first(where: { $0.submenu?.title == "Düzen" })?.submenu
        edit?.item(withTitle: "Yapıştır")?.keyEquivalent == "v" ? pass("ana menüde Düzen > Yapıştır (⌘V)") : fail("ana menüde ⌘V yok")

        // Ad alanına yaz (alan düzenleyicisine metin eklenir; pano kullanılmaz).
        guard let field = Self.firstTextField(in: editor.contentView) else { return fail("profil penceresinde yazı alanı yok") }
        editor.makeFirstResponder(field)
        await spin(0.1)
        (field.currentEditor() as? NSTextView)?.insertText("Deneme ağı", replacementRange: NSRange(location: NSNotFound, length: 0))
        await spin(0.2)
        let pasteTarget = NSApp.target(forAction: #selector(NSText.paste(_:)), to: nil, from: nil)
        pasteTarget != nil ? pass("odaktaki alan ⌘V için hedef (\(pasteTarget.map { String(describing: type(of: $0)) } ?? "-"))")
            : fail("⌘V hedefi yok (anahtar pencere editör=\(NSApp.keyWindow === editor) ilk yanıtlayan=\(describe(editor.firstResponder)) etkin=\(NSApp.isActive))")

        // Panel açılınca pencere öne gelir, panel anahtar olur ve kullanılabilir.
        menuBar.showPopover()
        await spin(0.35)
        if let panel = menuBar.popoverWindow, panel.isKeyWindow, editor.isVisible {
            pass("menü simgesi: pencere açık ve önde, panel anahtar")
        } else {
            fail("menü simgesi: panel anahtar=\(menuBar.popoverWindow?.isKeyWindow ?? false) pencere görünür=\(editor.isVisible)")
        }
        menuBar.closePopover()
        await spin(0.2)

        // Arkaya gitmek formu silmez.
        editor.orderBack(nil)
        await spin(0.2)
        Self.firstTextField(in: editor.contentView)?.stringValue.contains("Deneme ağı") == true
            ? pass("pencere arkaya gidince yazı duruyor") : fail("pencere arkaya gidince yazı kayboldu")

        // Dock simgesi: pencere öne gelir.
        _ = NSApp.delegate?.applicationShouldHandleReopen?(NSApp, hasVisibleWindows: true)
        await spin(0.3)
        let front = NSApp.orderedWindows.first(where: { $0.isVisible && $0.level == .normal })
        front === editor ? pass("Dock simgesi: pencere öne geldi (anahtar=\(editor.isKeyWindow), etkin=\(NSApp.isActive))")
            : fail("Dock simgesi: öndeki pencere editör değil")

        // Kapatma: kaydedilmemiş yazı var, sorulur; varsayılan güvenli seçenek.
        editor.performClose(nil)
        await spin(0.4)
        guard let sheet = editor.attachedSheet else { return fail("kaydedilmemiş formda kapatma sorulmadı") }
        let buttons = Self.buttons(in: sheet.contentView)
        pass("kapatırken soruldu: \(buttons.map(\.title).joined(separator: " / "))")
        let defaultButton = buttons.first(where: { $0.keyEquivalent == "\r" })
        defaultButton?.title == "Düzenlemeye dön" ? pass("varsayılan (Return) düğme: Düzenlemeye dön")
            : fail("varsayılan düğme güvenli seçenek değil: \(defaultButton?.title ?? "yok")")
        buttons.first(where: { $0.title == "Düzenlemeye dön" })?.performClick(nil)
        await spin(0.4)
        editor.isVisible && editor.attachedSheet == nil ? pass("Düzenlemeye dön: pencere ve yazı kaldı") : fail("Düzenlemeye dön pencereyi kapattı")
        editor.performClose(nil)
        await spin(0.4)
        guard let second = editor.attachedSheet else { return fail("ikinci kapatmada sorulmadı") }
        Self.buttons(in: second.contentView).first(where: { $0.title == "Kaydetmeden kapat" })?.performClick(nil)
        await spin(0.5)
        !editor.isVisible ? pass("Kaydetmeden kapat: pencere kapandı") : fail("pencere kapanmadı")
        NSApp.activationPolicy() == .accessory ? pass("son pencere kapanınca yeniden .accessory") : fail("son pencereden sonra kip \(NSApp.activationPolicy().rawValue)")

        // Değişiklik yoksa sorulmadan kapanır.
        windows.showSettings()
        await spin(0.4)
        if let settings = windows.openWindows.first {
            settings.performClose(nil)
            await spin(0.4)
            !settings.isVisible ? pass("ayarlar penceresi sorulmadan kapandı") : fail("ayarlar penceresi kapanmadı")
        }
        await spin(0.2)
        NSApp.activationPolicy() == .accessory ? pass("ayarlardan sonra yeniden .accessory") : fail("ayarlardan sonra kip \(NSApp.activationPolicy().rawValue)")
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
            fail("\(phase): kart anahtarı bulunamadı")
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
        if let frame = AutomationFrames.shared.frames[AutomationFrames.cardSwitch], let host = window.contentView {
            // Kök görünüm barındıranın güvenli alanı kadar içeride ve yatayda ortalıdır (panel okun altına uzanır).
            let insets = host.safeAreaInsets
            let rootWidth = Metrics.panelWidth
            let left = insets.left + max(0, (host.bounds.width - insets.left - insets.right - rootWidth) / 2)
            let local = NSPoint(x: left + frame.midX, y: insets.top + frame.midY)
            let flipped = host.isFlipped ? local : NSPoint(x: local.x, y: host.bounds.height - local.y)
            return host.convert(flipped, to: nil)
        }
        guard let control = firstSwitch(in: window.contentView) else { return nil }
        return control.convert(NSPoint(x: control.bounds.midX, y: control.bounds.midY), to: nil)
    }

    static func switchValue(in window: NSWindow) -> String {
        if let value = AutomationFrames.shared.values[AutomationFrames.cardSwitch] { return value }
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
