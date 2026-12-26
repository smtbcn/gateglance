import AppKit
import GateGlanceCore
import SwiftUI

/// `--snapshot` için SSH tarafının durumları: sunucu grubu, sunucu penceresi, terminal bağlantısı ayarı ve sürüm onayı.
/// Hepsi yerel taklitlerle çizilir; gerçek hizmete, `~/.ssh` dosyalarına ve ağa dokunulmaz.
extension SnapshotMode {
    /// Gerçek (taklit olmayan) hizmet görünümünü çizmek için: hiçbir şey yapmaz.
    private struct RealSSHStub: SSHServerService {
        var isSimulated: Bool { false }
        func servers() async throws -> [SSHServerEntry] { [] }
        func saveServer(_ server: SSHServer, credentials: SSHCredentialChanges) async throws {}
        func deleteServer(id: UUID) async throws {}
        func setMode(id: UUID, mode: SSHMode) async throws {}
        func setAccess(id: UUID, enabled: Bool) async throws {}
        func loginSecret(id: UUID) async throws -> SSHLoginSecret { SSHLoginSecret() }
    }

    static func sshModel(
        _ entries: [SSHServerEntry], simulated: Bool = true, states: [UUID: SSHSessionState] = [:],
        connector: SSHConnectorStatus? = .installed, bypass: Set<UUID> = [], loadError: String? = nil,
        rowNotices: [UUID: String] = [:], busy: Set<UUID> = [], connectorError: String? = nil,
        connectorPending: SSHModel.ConnectorAction? = nil, sessionError: String? = nil,
        tryResults: [UUID: SSHTryResult] = [:], trying: Set<UUID> = []
    ) -> SSHModel {
        let servers: SSHServerService = simulated ? FakeSSHServerService(seed: []) : RealSSHStub()
        // Ayarlar penceresi açılınca durum hizmetten yeniden okunur; hizmet istenen durumu döndürmezse görüntü yanlış olur.
        // `connector == nil` (denetleniyor): hizmet yanıt vermez, durum nil kalır.
        let sessions = PreviewSSHSessionService(connector: connector ?? .notInstalled, statusDelay: connector == nil ? .seconds(3600) : nil)
        let allStates = states.isEmpty ? defaultStates(entries) : states
        return SSHModel(
            servers: servers, sessions: sessions, entries: entries, states: allStates,
            connector: connector, bypass: bypass, loadError: loadError, rowNotices: rowNotices, busy: busy,
            connectorError: connectorError, connectorPending: connectorPending, sessionError: sessionError,
            tryResults: tryResults, trying: trying
        )
    }

    /// Örnekte Şifresiz ve hazır sunucular bağlı görünür (taklit hizmetle aynı kural).
    private static func defaultStates(_ entries: [SSHServerEntry]) -> [UUID: SSHSessionState] {
        var result: [UUID: SSHSessionState] = [:]
        for entry in entries where entry.server.mode == .passwordless && entry.server.accessEnabled && entry.canLogIn && !entry.server.hostKeys.isEmpty {
            result[entry.id] = .open
        }
        return result
    }

    private static func entry(
        _ alias: String, mode: SSHMode = .prompt, access: Bool = true, keys: Bool = true,
        password: Bool = false, key: Bool = false, passphrase: Bool = false, vpn: UUID? = nil, host: String? = nil
    ) -> SSHServerEntry {
        SSHServerEntry(
            server: SSHServer(
                alias: alias, host: host ?? "\(alias).example.com", username: "deneme", mode: mode, accessEnabled: access,
                hostKeys: keys ? [PreviewSSHSamples.ed25519] : [], vpnProfileID: vpn
            ),
            hasPassword: password, hasPrivateKey: key, hasPassphrase: passphrase
        )
    }

    // MARK: Giriş

    static func writeSSHSnapshots(
        directory: URL, suffix: String, appearance: NSAppearance, background: Color, settings: Settings, loginItem: LoginItem
    ) {
        func out(_ name: String) -> URL { directory.appendingPathComponent("\(name)-\(suffix).png") }
        let service = FakeVPNService(scenario: .success, timings: .zero)
        let profiles = sampleEntries(count: 2)
        let off = VPNModel(service: service, entries: profiles, status: .off)

        writePanels(off: off, profiles: profiles, service: service, appearance: appearance, background: background, out: out)
        writeVersionApproval(profiles: profiles, appearance: appearance, background: background, out: out)
        writeEditors(profiles: profiles, appearance: appearance, background: background, out: out)
        writeAddFlow(profiles: profiles, appearance: appearance, background: background, out: out)

        // Ayarlar: terminal bağlantısı durumları.
        let vpn = VPNModel(service: service, entries: profiles, status: .off, helperInfo: HelperInfo(vaultKey: .secureEnclave), helperInstalled: true)
        // Her durum için model durumu ve beklenen başlık; görüntü yazıldıktan sonra (pencere durumu yeniden okuduktan sonra) denetlenir.
        let settingsCases: [(String, SSHModel, SSHConnectorStatus?, String)] = [
            ("ayarlar-baglayici-kurulu-degil", sshModel([], connector: .notInstalled), .notInstalled, "Kurulu değil"),
            ("ayarlar-baglayici-kurulu", sshModel([], connector: .installed), .installed, "Kurulu"),
            ("ayarlar-baglayici-bozuk", sshModel([], connector: .damaged), .damaged, "Bozuk"),
            ("ayarlar-baglayici-okunamadi", sshModel([], connector: .unreadable), .unreadable, "Okunamadı"),
            ("ayarlar-baglayici-denetleniyor", sshModel([], connector: nil), nil, "Denetleniyor…"),
            ("ayarlar-baglayici-kur-onayi", sshModel([], connector: .notInstalled, connectorPending: .install), .notInstalled, "Kurulu değil"),
            ("ayarlar-baglayici-yeniden-kur-onayi", sshModel([], connector: .damaged, connectorPending: .install), .damaged, "Bozuk"),
            ("ayarlar-baglayici-kaldir-onayi", sshModel([], connector: .installed, connectorPending: .remove), .installed, "Kurulu"),
            ("ayarlar-baglayici-hata", sshModel([], connector: .notInstalled, connectorError: SSHPresentation.failureText(SSHConnectorSample.failure, action: .installConnector)), .notInstalled, "Kurulu değil"),
        ]
        for (name, ssh, expected, title) in settingsCases {
            write(SettingsView(settings: settings, loginItem: loginItem, model: vpn, ssh: ssh).background(background), appearance: appearance, to: out(name))
            let shown = SSHPresentation.connectorText(ssh.connector).title
            if ssh.connector != expected || shown != title {
                failures.append("\(name)-\(suffix): model durumu \(String(describing: ssh.connector)), görünen başlık “\(shown)”; beklenen \(String(describing: expected)), “\(title)”")
            }
        }
    }

    // MARK: Panel

    private static func writePanels(
        off: VPNModel, profiles: [ProfileEntry], service: FakeVPNService, appearance: NSAppearance, background: Color,
        out: (String) -> URL
    ) {
        let officeID = profiles[0].id
        let samples = PreviewSSHSamples.entries()

        let ten: [SSHServerEntry] = [
            samples[0], samples[1],
            entry("web-1", mode: .passwordless, password: true), entry("web-2", mode: .passwordless, key: true, passphrase: true),
            entry("veritabani"), entry("yedek", access: false), entry("test-ortami", mode: .passwordless, password: true),
            entry("derleme"), entry("izleme", mode: .passwordless, key: true), entry("arsiv", access: false),
        ]
        let mixed: [SSHServerEntry] = [
            entry("vpn-kapali", mode: .passwordless, password: true, vpn: officeID),
            entry("atlanabilir"),
            entry("giris-hatasi", mode: .passwordless, password: true),
            entry("anahtar-degisti", mode: .passwordless, key: true),
            entry("baglaniyor", mode: .passwordless, password: true),
            entry("ulasilamadi", mode: .passwordless, password: true),
        ]
        let mixedTwo: [SSHServerEntry] = [
            entry("anahtar-yok", mode: .passwordless, keys: false, password: true),
            entry("bilgi-yok", mode: .passwordless),
            entry("sifreli-vpn", vpn: officeID),
            entry("sunucu-kapatti", mode: .passwordless, password: true),
            entry("genel-hata", mode: .passwordless, password: true),
            entry("cok-uzun-bir-sunucu-kisa-adi-ornegi-2026", mode: .passwordless, password: true),
        ]
        let closed: [SSHServerEntry] = [
            entry("erisim-kapali-1", mode: .passwordless, access: false, password: true),
            entry("erisim-kapali-2", access: false),
            samples[0], samples[1],
        ]
        let withNotices = [samples[0], samples[1], entry("onay-bekleyen", mode: .passwordless, password: true)]

        func panel(_ name: String, vpn: VPNModel? = nil, ssh: SSHModel) {
            write(PanelView(model: vpn ?? off, ssh: ssh, actions: PanelActions()).background(background), appearance: appearance, to: out("panel-\(name)"))
        }

        panel("sunucu-grubu", ssh: sshModel(samples))
        panel("sunucu-10", ssh: sshModel(ten))
        panel("sunucu-erisim-kapali", ssh: sshModel(closed))
        panel("sunucu-uyarilar", ssh: sshModel(
            mixed,
            states: [
                mixed[2].id: .failed(.wrongCredentials), mixed[3].id: .failed(.hostKeyChanged),
                mixed[4].id: .opening, mixed[5].id: .failed(.unreachable),
            ],
            bypass: [mixed[1].id]
        ))
        panel("sunucu-uyarilar-2", ssh: sshModel(
            mixedTwo,
            states: [
                mixedTwo[3].id: .failed(.serverRefused), mixedTwo[4].id: .failed(.other("Ayrıntı")),
                mixedTwo[5].id: .open,
            ]
        ))
        panel("sunucu-bos", ssh: sshModel([]))
        panel("sunucu-liste-hatasi", ssh: sshModel([], loadError: SSHPresentation.failureText(SSHServiceError.helperUnavailable, action: .load)))
        panel("sunucu-oturum-hatasi", ssh: sshModel(samples, sessionError: "Terminal bağlantı hizmeti başlatılamadı."))
        panel("sunucu-satir-hatasi", ssh: sshModel(
            withNotices,
            rowNotices: [samples[1].id: SSHPresentation.failureText(SSHServiceError.authorizationRequired, action: .setMode)],
            busy: [withNotices[2].id]
        ))
        // Satırdan Şifresiz yapma engeli ve VPN açıkken durum.
        let blockedEntry = entry("sifre-yok", password: false)
        panel("sunucu-sifresiz-engeli", ssh: sshModel(
            [blockedEntry, samples[1]],
            rowNotices: [blockedEntry.id: SSHPresentation.passwordlessBlocker(blockedEntry) ?? ""]
        ))

        let connected = VPNModel(
            service: service, entries: profiles, status: TunnelStatus(state: .on(since: sampleSince), profileID: officeID),
            traffic: sampleTraffic, now: sampleNow
        )
        let withVPN = [entry("ofis-icinde", mode: .passwordless, password: true, vpn: officeID), entry("ofis-sifreli", vpn: officeID), samples[1]]
        panel("sunucu-vpn-bagli", vpn: connected, ssh: sshModel(withVPN))
    }

    // MARK: Sürüm onayı

    private static func writeVersionApproval(profiles: [ProfileEntry], appearance: NSAppearance, background: Color, out: (String) -> URL) {
        let ssh = sshModel(PreviewSSHSamples.entries())
        func card(_ name: String, entries: [ProfileEntry], status: TunnelState, notice: CardNotice? = nil, registration: VersionRegistration = .idle,
                  installed: Bool = true, registrar: HelperRegistering? = PreviewHelperRegistrar()) {
            let model = VPNModel(
                service: RealStub(), entries: entries, status: TunnelStatus(state: status, profileID: entries.first?.id),
                helperInstalled: installed, registrar: registrar, registration: registration
            )
            model.notice = notice
            write(PanelView(model: model, ssh: ssh, actions: PanelActions()).background(background), appearance: appearance, to: out("panel-\(name)"))
        }
        // Yardımcı kurulu ama bağlantı kurulamıyor: reddedilen sürüm ile çalışmayan yardımcı ayırt edilemez.
        card("surum-onayi", entries: [], status: .failed(.helperMissing), notice: .service(.helperUnavailable))
        card("surum-onayi-profilli", entries: profiles, status: .failed(.helperMissing))
        card("surum-onayi-uyari", entries: profiles, status: .off, notice: .service(.helperUnavailable))
        card("surum-onay-bekliyor", entries: [], status: .failed(.helperMissing), notice: .service(.helperUnavailable), registration: .working)
        card("surum-onay-hata", entries: [], status: .failed(.helperMissing), notice: .service(.helperUnavailable),
             registration: .failed(VPNModel.registrationFailureText(VPNServiceError.authorizationRequired)))
        card("surum-onayi-istemci-yok", entries: [], status: .failed(.helperMissing), notice: .service(.helperUnavailable), registrar: nil)
        card("yardimci-yok-kurulu-degil", entries: [], status: .failed(.helperMissing), notice: .service(.helperUnavailable), installed: false)
    }

    // MARK: Sunucu penceresi

    private static func writeEditors(profiles: [ProfileEntry], appearance: NSAppearance, background: Color, out: (String) -> URL) {
        let samples = PreviewSSHSamples.entries()
        let ssh = sshModel(samples)
        let choices = profiles.map { SSHEditorModel.VPNChoice(id: $0.id, name: $0.profile.name) }

        func editor(_ name: String, entry: SSHServerEntry?, _ configure: (SSHEditorModel) -> Void = { _ in }) {
            let model = SSHEditorModel(ssh: ssh, entry: entry, vpnProfiles: choices)
            // Yeni sunucuda pencere seçim adımıyla açılır; form görüntüleri doğrudan forma geçer.
            if entry == nil { model.startManually() }
            configure(model)
            write(ServerEditorView(model: model, ssh: ssh, maxContentHeight: nil).background(background), appearance: appearance, to: out("sunucu-\(name)"))
        }
        func filled(_ model: SSHEditorModel) {
            model.form = SSHFormDraft(alias: "sunucu3", host: "sunucu3.example.com", port: "22", username: "deneme")
        }

        editor("bos", entry: nil)
        editor("kayitli", entry: samples[0])
        editor("sifreli-kayitli", entry: samples[1])
        editor("anahtarli", entry: entry("anahtarli", mode: .passwordless, key: true, passphrase: true, vpn: profiles[0].id)) { _ in }
        editor("kaldirilacak", entry: entry("anahtarli", mode: .passwordless, key: true, passphrase: true)) { model in
            model.toggleRemove(.passphrase)
        }
        editor("yeni-anahtar-secildi", entry: nil) { model in
            filled(model)
            model.selectAuthKind(.privateKey)
            model.loadedKey = SSHEditorModel.LoadedKey(fileName: "anahtar-dosyasi", secret: Secret("ornek"))
        }
        editor("hatali", entry: nil) { model in
            model.form = SSHFormDraft(alias: "sunucu 1", host: "", port: "99999", username: "")
            model.mode = .passwordless
            model.errors = [
                .alias: "Kısa ad yalnız harf, rakam, nokta, alt çizgi ve tire içerebilir.",
                .host: "Adres boş olamaz.",
                .port: SSHFormDraft.portMessage,
                .username: "Kullanıcı adı boş olamaz.",
                .password: SSHServiceError.secretMissing.message,
                .hostKeys: "Şifresiz kip için sunucu anahtarını onaylayın.",
            ]
        }
        editor("form-hatasi", entry: samples[0]) { model in
            model.formError = SSHPresentation.failureText(SSHServiceError.authorizationRequired, action: .save)
        }
        editor("onay-gerekli", entry: samples[1]) { model in
            model.mode = .passwordless
            model.form.host = "yeni-adres.example.com"
        }
        editor("anahtar-aliniyor", entry: nil) { model in
            filled(model)
            model.scan = .scanning
            model.step = .fingerprint
        }
        editor("anahtar-onayi", entry: nil) { model in
            filled(model)
            let keys = PreviewSSHSamples.scannedKeys
            model.scan = .done(keys, SSHHostKeyComparison.compare(stored: [], scanned: keys))
            model.step = .fingerprint
        }
        editor("anahtar-ayni", entry: samples[0]) { model in
            let keys = PreviewSSHSamples.scannedKeys
            model.scan = .done(keys, SSHHostKeyComparison.compare(stored: samples[0].server.hostKeys, scanned: keys))
            model.step = .fingerprint
        }
        editor("anahtar-degisti", entry: samples[1]) { model in
            let keys = PreviewSSHSamples.scannedKeys
            model.scan = .done(keys, SSHHostKeyComparison.compare(stored: samples[1].server.hostKeys, scanned: keys))
            model.step = .fingerprint
        }
        editor("anahtar-hata", entry: nil) { model in
            filled(model)
            model.scan = .failed(SSHPresentation.failureText(SSHServiceError.helperUnavailable, action: .scanHostKey))
            model.step = .fingerprint
        }
        editor("anahtar-hata-ulasilamadi", entry: nil) { model in
            filled(model)
            model.scan = .failed(SSHPresentation.failureText(SSHConnectorSample.failure, action: .scanHostKey))
            model.step = .fingerprint
        }
    }
}

/// Anlık görüntülerde "bilinmeyen hata" metinlerini üretmek için.
enum SSHConnectorSample {
    struct Failure: Error {}
    static let failure = Failure()
}

extension SnapshotMode {
    /// Gerçek pencerede form uzunsa kayar: sınırlı yükseklikte `fittingSize` sınıra eşit olmalı, düğmeler dahil.
    static func verifyEditorSizing() {
        let samples = PreviewSSHSamples.entries()
        let model = SSHEditorModel(ssh: sshModel(samples), entry: samples[0])
        for limit in [CGFloat(400), 600, 2000] {
            let controller = NSHostingController(rootView: ServerEditorView(model: model, ssh: sshModel(samples), maxContentHeight: limit))
            controller.sizingOptions = [.preferredContentSize]
            let size = controller.view.fittingSize
            print("Sunucu penceresi: sınır=\(Int(limit)) boyut=\(Int(size.width))x\(Int(size.height))")
        }
    }
}
