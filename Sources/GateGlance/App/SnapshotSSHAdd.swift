import AppKit
import GateGlanceCore
import SwiftUI

/// `--snapshot` için sunucu ekleme akışı: seçim, yapıştır, elle form, parmak izi adımları, içe aktarma listesi ve sonuç adımı.
/// Akış modelleri gerçek kodla sürülür (yapıştır, kaydet, parmak izi, dene); hizmetler yerel taklittir, `~/.ssh` okunmaz.
extension SnapshotMode {
    private static func spin(_ seconds: Double) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private static let wrongFingerprint = "SHA256:" + String(repeating: "A", count: 43)

    static func writeAddFlow(profiles: [ProfileEntry], appearance: NSAppearance, background _: Color, out: (String) -> URL) {
        let background = Color.canvas
        let off = VPNModel(service: FakeVPNService(scenario: .success, timings: .zero), entries: profiles, status: .off)
        let samples = PreviewSSHSamples.entries()

        /// Yeni sunucu formu panelin gezgininde açılır; model gezginin kendi modelidir.
        func editor(ssh: SSHModel, paste: String? = nil) -> (PanelNavigator, SSHEditorModel) {
            let navigator = PanelNavigator(vpn: off, ssh: ssh)
            navigator.showServerEditor(for: nil)
            guard let model = navigator.serverEditor else { fatalError("sunucu formu açılmadı") }
            if let paste {
                model.readPasteboard = { paste }
                model.pasteFromPasteboard()
            }
            return (navigator, model)
        }
        func draw(_ name: String, _ navigator: PanelNavigator) {
            write(panelView(navigator: navigator).background(background), appearance: appearance, to: out(name))
        }

        // Seçim adımı.
        let chooserSSH = sshModel([])
        let (chooserNav, chooser) = editor(ssh: chooserSSH)
        draw("sunucu-ekle-secim", chooserNav)

        let typingSSH = sshModel([])
        let (typingNav, typing) = editor(ssh: typingSSH)
        typing.choosePaste()
        draw("sunucu-ekle-secim-yapistir", typingNav)

        // Yapıştır: tam bilgi, eksik bilgi.
        let fullSSH = sshModel([])
        let (fullNav, full) = editor(ssh: fullSSH, paste: "IP: 10.20.30.40\nKullanıcı: deneme\nŞifre: gizli-sifre")
        draw("sunucu-ekle-yapistir-ozet", fullNav)

        let partialSSH = sshModel([])
        let (partialNav, partial) = editor(ssh: partialSSH, paste: "Sunucu: sunucu3.example.com")
        draw("sunucu-ekle-yapistir-eksik", partialNav)

        // Elle: boş form, anahtarlı form, açık anahtar uyarısı, Gelişmiş açık.
        let manualSSH = sshModel([])
        let (manualNav, manual) = editor(ssh: manualSSH)
        manual.startManually()
        manual.form = SSHFormDraft(alias: "sunucu3", host: "sunucu3.example.com", port: "22", username: "deneme")
        draw("sunucu-ekle-form", manualNav)

        manual.advancedOpen = true
        draw("sunucu-ekle-form-gelismis", manualNav)

        let (keyedNav, keyed) = editor(ssh: manualSSH)
        keyed.startManually()
        keyed.form = SSHFormDraft(alias: "sunucu3", host: "sunucu3.example.com", port: "22", username: "deneme")
        keyed.selectAuthKind(.privateKey)
        keyed.loadedKey = SSHEditorModel.LoadedKey(fileName: "id_ed25519", secret: Secret("ornek"))
        draw("sunucu-ekle-form-anahtar", keyedNav)

        let (publicKeyNav, publicKey) = editor(ssh: manualSSH)
        publicKey.startManually()
        publicKey.form = SSHFormDraft(alias: "sunucu3", host: "sunucu3.example.com", port: "22", username: "deneme")
        publicKey.selectAuthKind(.privateKey)
        publicKey.errors[.privateKey] = SSHKeyFileCheck.publicKey.message
        publicKey.publicKeyPeer = "/ornek/.ssh/id_ed25519"
        draw("sunucu-ekle-form-acik-anahtar", publicKeyNav)

        let (shadowNav, shadow) = editor(ssh: manualSSH)
        shadow.startManually()
        shadow.form = SSHFormDraft(alias: "web-1", host: "web.example.com", port: "22", username: "deneme")
        shadow.formNotice = nil
        draw("sunucu-ekle-form-ad-uyarisi", shadowNav)

        // Parmak izi: ilk bağlanış, gerçek akışla (yapıştır → Devam → tara).
        let flowSSH = sshModel([])
        let (flowNav, flow) = editor(ssh: flowSSH, paste: "IP: 10.20.30.40\nKullanıcı: deneme\nŞifre: gizli-sifre")
        flow.save()
        spin(1.2)
        draw("sunucu-ekle-parmak-izi", flowNav)
        if flow.step != .fingerprint { failures.append("parmak izi adımı açılmadı: \(flow.step)") }

        // Onaydan sonra kayıt, deneme ve sonuç adımı.
        flow.approveFingerprint()
        spin(1.5)
        draw("sunucu-ekle-sonuc", flowNav)
        if flow.step != .result { failures.append("sonuç adımı açılmadı: \(flow.step)") }

        // Metindeki parmak izi sunucununkiyle uyuşmuyor: kaydedilmez.
        let refusedSSH = sshModel([])
        let (refusedNav, refused) = editor(ssh: refusedSSH, paste: "IP: 10.20.30.41\nKullanıcı: deneme\nŞifre: gizli-sifre\n\(wrongFingerprint)")
        refused.save()
        spin(1.2)
        draw("sunucu-ekle-parmak-izi-uyusmuyor", refusedNav)
        if refused.fingerprintRefusal == nil { failures.append("uyuşmayan parmak izi reddedilmedi") }

        // Metindeki parmak izi sunucununkiyle aynı: soru sorulmadan kaydedilir.
        let matchSSH = sshModel([])
        let known = PreviewSSHSamples.scannedKeys[0].fingerprint
        let (matchedNav, matched) = editor(ssh: matchSSH, paste: "IP: 10.20.30.42\nKullanıcı: deneme\nŞifre: gizli-sifre\n\(known)")
        matched.save()
        spin(1.6)
        if matched.step != .result { failures.append("eşleşen parmak izinde soru çıktı: \(matched.step)") }

        // Parmak izi: alınıyor ve hata (var olan sunucu: değişmiş anahtar eskisi gibi).
        let changedSSH = sshModel(samples)
        let changedNav = PanelNavigator(vpn: off, ssh: changedSSH)
        changedNav.showServerEditor(for: samples[1].id)
        guard let changed = changedNav.serverEditor else { return }
        let keys = PreviewSSHSamples.scannedKeys
        changed.scan = .done(keys, SSHHostKeyComparison.compare(stored: samples[1].server.hostKeys, scanned: keys))
        changed.step = .fingerprint
        draw("sunucu-ekle-parmak-izi-degisti", changedNav)

        writeImportStates(vpn: off, appearance: appearance, background: background, out: out)
        writeResultStates(vpn: off, appearance: appearance, background: background, out: out)
    }

    // MARK: İçe aktarma

    private static func writeImportStates(vpn: VPNModel, appearance: NSAppearance, background: Color, out: (String) -> URL) {
        let keys = PreviewSSHSamples.scannedKeys
        let candidates = PreviewSSHImporter.samples
        func row(_ index: Int, selected: Bool, key: SSHImportKeyState = .notChecked, password: String = "", availability: SSHImportModel.Availability = .selectable, error: String? = nil) -> SSHImportModel.Row {
            var row = SSHImportModel.Row(candidate: candidates[index], availability: availability, alias: "gg-\(candidates[index].name)")
            row.selected = selected
            row.key = key
            row.password = password
            row.error = error
            return row
        }
        func draw(_ name: String, rows: [SSHImportModel.Row], mode: SSHMode = .passwordless, step: SSHImportModel.Step = .list, problem: String? = nil) {
            let ssh = sshModel([])
            let model = SSHImportModel(ssh: ssh, step: step, rows: rows, mode: mode, problem: problem)
            write(panelView(navigator: importNavigator(vpn: vpn, ssh: ssh, model: model)).background(background), appearance: appearance, to: out(name))
        }

        draw("ice-aktar-liste", rows: [
            row(0, selected: false), row(1, selected: false), row(2, selected: false),
            row(3, selected: false, availability: .unsupported("ProxyJump kullanıyor; GateGlance henüz desteklemiyor.")),
        ])
        draw("ice-aktar-secili", rows: [
            row(0, selected: true, key: .verified(keys)),
            row(1, selected: true, key: .needsApproval(keys)),
            row(2, selected: true, key: .scanning),
            row(3, selected: false, availability: .unsupported("ProxyJump kullanıyor; GateGlance henüz desteklemiyor.")),
        ])
        let blockedMismatch = "Bu sunucunun kimliği, bu Mac'in hatırladığından farklı. Sunucu değişmiş ya da biri araya girmiş olabilir; kaydedilmez."
        draw("ice-aktar-uyumsuz", rows: [
            row(0, selected: false, key: .mismatch(known: [], scanned: []), availability: .blocked(blockedMismatch)),
            row(1, selected: false, key: .revoked, availability: .blocked("Bu sunucunun anahtarı iptal edilmiş; kaydedilmez.")),
            row(2, selected: true, key: .verified(keys), password: "x"),
        ])
        draw("ice-aktar-hazir", rows: [
            row(0, selected: true, key: .verified(keys)),
            row(1, selected: true, key: .approved(keys)),
            row(2, selected: false),
        ])
        draw("ice-aktar-eklendi", rows: [row(0, selected: false, availability: .added), row(1, selected: false), row(2, selected: false)])
        draw("ice-aktar-bos", rows: [], problem: "~/.ssh/config bulunamadı. Sunucuyu yapıştırarak ya da elle ekleyebilirsiniz.")
    }

    // MARK: Sonuç adımı

    private static func writeResultStates(vpn: VPNModel, appearance: NSAppearance, background: Color, out: (String) -> URL) {
        let entry = PreviewSSHSamples.entries()[0]
        let second = PreviewSSHSamples.entries()[1]
        func draw(_ name: String, entries: [SSHServerEntry], connector: SSHConnectorStatus, results: [UUID: SSHTryResult], trying: Set<UUID> = [], failures: [(name: String, reason: String)] = [], connectorError: String? = nil) {
            let ssh = sshModel(entries, connector: connector, connectorError: connectorError, tryResults: results, trying: trying)
            // Sonuç adımı içe aktarma ekranında da aynıdır; eklenen sunucular satırların `addedID`'sinden gelir.
            let rows = entries.map { entry -> SSHImportModel.Row in
                var row = SSHImportModel.Row(
                    candidate: SSHImportCandidate(name: entry.server.alias, host: entry.server.host, user: entry.server.username),
                    availability: .added, alias: entry.server.alias
                )
                row.addedID = entry.id
                return row
            }
            let model = SSHImportModel(ssh: ssh, step: .result, rows: rows, failures: failures)
            write(panelView(navigator: importNavigator(vpn: vpn, ssh: ssh, model: model)).background(background), appearance: appearance, to: out(name))
        }
        draw("sonuc-calisiyor-kurulu-degil", entries: [entry], connector: .notInstalled, results: [entry.id: .working])
        draw("sonuc-calisiyor-kurulu", entries: [entry], connector: .installed, results: [entry.id: .working])
        draw("sonuc-deneniyor", entries: [entry], connector: .notInstalled, results: [:], trying: [entry.id])
        draw("sonuc-hata", entries: [entry], connector: .notInstalled, results: [entry.id: .failed(SSHSessionFailure.wrongCredentials.message)])
        draw("sonuc-sifreli", entries: [second], connector: .installed, results: [second.id: .reachable])
        draw(
            "sonuc-kismi", entries: [entry, second], connector: .notInstalled,
            results: [entry.id: .working, second.id: .reachable], failures: [(name: "web-yeni", reason: "Parmak izi alınamadı.")]
        )
        draw(
            "sonuc-kurulum-hatasi", entries: [entry], connector: .notInstalled, results: [entry.id: .working],
            connectorError: SSHPresentation.failureText(SSHConnectorSample.failure, action: .installConnector)
        )
    }
}

extension SnapshotMode {
    /// Hazır içe aktarma modeliyle açılmış panel gezgini (anlık görüntü için).
    static func importNavigator(vpn: VPNModel, ssh: SSHModel, model: SSHImportModel) -> PanelNavigator {
        let navigator = PanelNavigator(vpn: vpn, ssh: ssh)
        navigator.showPreparedImporter(model)
        return navigator
    }
}
