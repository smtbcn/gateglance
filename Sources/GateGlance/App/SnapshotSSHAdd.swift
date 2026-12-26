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
        let choices = profiles.map { SSHEditorModel.VPNChoice(id: $0.id, name: $0.profile.name) }
        let samples = PreviewSSHSamples.entries()

        func editor(ssh: SSHModel, paste: String? = nil) -> SSHEditorModel {
            let model = SSHEditorModel(ssh: ssh, entry: nil, vpnProfiles: choices)
            if let paste {
                model.readPasteboard = { paste }
                model.pasteFromPasteboard()
            }
            return model
        }
        func draw(_ name: String, _ model: SSHEditorModel, ssh: SSHModel) {
            write(ServerEditorView(model: model, ssh: ssh, maxContentHeight: nil).background(background), appearance: appearance, to: out(name))
        }
        func size(_ name: String, _ model: SSHEditorModel, ssh: SSHModel) {
            let controller = NSHostingController(rootView: ServerEditorView(model: model, ssh: ssh, maxContentHeight: nil))
            controller.sizingOptions = [.preferredContentSize]
            let fitting = controller.view.fittingSize
            if fitting.height > 560 { failures.append("\(name): pencere yüksekliği \(Int(fitting.height)) > 560") }
        }

        // Seçim adımı.
        let chooserSSH = sshModel([])
        let chooser = editor(ssh: chooserSSH)
        draw("sunucu-ekle-secim", chooser, ssh: chooserSSH)
        size("sunucu-ekle-secim", chooser, ssh: chooserSSH)

        let typingSSH = sshModel([])
        let typing = editor(ssh: typingSSH)
        typing.choosePaste()
        draw("sunucu-ekle-secim-yapistir", typing, ssh: typingSSH)

        // Yapıştır: tam bilgi, eksik bilgi.
        let fullSSH = sshModel([])
        let full = editor(ssh: fullSSH, paste: "IP: 10.20.30.40\nKullanıcı: deneme\nŞifre: gizli-sifre")
        draw("sunucu-ekle-yapistir-ozet", full, ssh: fullSSH)
        size("sunucu-ekle-yapistir-ozet", full, ssh: fullSSH)

        let partialSSH = sshModel([])
        let partial = editor(ssh: partialSSH, paste: "Sunucu: sunucu3.example.com")
        draw("sunucu-ekle-yapistir-eksik", partial, ssh: partialSSH)

        // Elle: boş form, anahtarlı form, açık anahtar uyarısı, Gelişmiş açık.
        let manualSSH = sshModel([])
        let manual = editor(ssh: manualSSH)
        manual.startManually()
        manual.form = SSHFormDraft(alias: "sunucu3", host: "sunucu3.example.com", port: "22", username: "deneme")
        draw("sunucu-ekle-form", manual, ssh: manualSSH)
        size("sunucu-ekle-form", manual, ssh: manualSSH)

        manual.advancedOpen = true
        draw("sunucu-ekle-form-gelismis", manual, ssh: manualSSH)

        let keyed = editor(ssh: manualSSH)
        keyed.startManually()
        keyed.form = SSHFormDraft(alias: "sunucu3", host: "sunucu3.example.com", port: "22", username: "deneme")
        keyed.selectAuthKind(.privateKey)
        keyed.loadedKey = SSHEditorModel.LoadedKey(fileName: "id_ed25519", secret: Secret("ornek"))
        draw("sunucu-ekle-form-anahtar", keyed, ssh: manualSSH)

        let publicKey = editor(ssh: manualSSH)
        publicKey.startManually()
        publicKey.form = SSHFormDraft(alias: "sunucu3", host: "sunucu3.example.com", port: "22", username: "deneme")
        publicKey.selectAuthKind(.privateKey)
        publicKey.errors[.privateKey] = SSHKeyFileCheck.publicKey.message
        publicKey.publicKeyPeer = "/ornek/.ssh/id_ed25519"
        draw("sunucu-ekle-form-acik-anahtar", publicKey, ssh: manualSSH)

        let shadow = editor(ssh: manualSSH)
        shadow.startManually()
        shadow.form = SSHFormDraft(alias: "web-1", host: "web.example.com", port: "22", username: "deneme")
        shadow.formNotice = nil
        draw("sunucu-ekle-form-ad-uyarisi", shadow, ssh: manualSSH)

        // Parmak izi: ilk bağlanış, gerçek akışla (yapıştır → Devam → tara).
        let flowSSH = sshModel([])
        let flow = editor(ssh: flowSSH, paste: "IP: 10.20.30.40\nKullanıcı: deneme\nŞifre: gizli-sifre")
        flow.save()
        spin(1.2)
        draw("sunucu-ekle-parmak-izi", flow, ssh: flowSSH)
        size("sunucu-ekle-parmak-izi", flow, ssh: flowSSH)
        if flow.step != .fingerprint { failures.append("parmak izi adımı açılmadı: \(flow.step)") }

        // Onaydan sonra kayıt, deneme ve sonuç adımı.
        flow.approveFingerprint()
        spin(1.5)
        draw("sunucu-ekle-sonuc", flow, ssh: flowSSH)
        size("sunucu-ekle-sonuc", flow, ssh: flowSSH)
        if flow.step != .result { failures.append("sonuç adımı açılmadı: \(flow.step)") }

        // Metindeki parmak izi sunucununkiyle uyuşmuyor: kaydedilmez.
        let refusedSSH = sshModel([])
        let refused = editor(ssh: refusedSSH, paste: "IP: 10.20.30.41\nKullanıcı: deneme\nŞifre: gizli-sifre\n\(wrongFingerprint)")
        refused.save()
        spin(1.2)
        draw("sunucu-ekle-parmak-izi-uyusmuyor", refused, ssh: refusedSSH)
        if refused.fingerprintRefusal == nil { failures.append("uyuşmayan parmak izi reddedilmedi") }

        // Metindeki parmak izi sunucununkiyle aynı: soru sorulmadan kaydedilir.
        let matchSSH = sshModel([])
        let known = PreviewSSHSamples.scannedKeys[0].fingerprint
        let matched = editor(ssh: matchSSH, paste: "IP: 10.20.30.42\nKullanıcı: deneme\nŞifre: gizli-sifre\n\(known)")
        matched.save()
        spin(1.6)
        if matched.step != .result { failures.append("eşleşen parmak izinde soru çıktı: \(matched.step)") }

        // Parmak izi: alınıyor ve hata (var olan sunucu: değişmiş anahtar eskisi gibi).
        let changedSSH = sshModel(samples)
        let changed = SSHEditorModel(ssh: changedSSH, entry: samples[1], vpnProfiles: choices)
        let keys = PreviewSSHSamples.scannedKeys
        changed.scan = .done(keys, SSHHostKeyComparison.compare(stored: samples[1].server.hostKeys, scanned: keys))
        changed.step = .fingerprint
        draw("sunucu-ekle-parmak-izi-degisti", changed, ssh: changedSSH)

        writeImportStates(appearance: appearance, background: background, out: out)
        writeResultStates(appearance: appearance, background: background, out: out)
    }

    // MARK: İçe aktarma

    private static func writeImportStates(appearance: NSAppearance, background: Color, out: (String) -> URL) {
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
            write(ServerImportView(model: model, ssh: ssh, maxListHeight: nil).background(background), appearance: appearance, to: out(name))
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

    private static func writeResultStates(appearance: NSAppearance, background: Color, out: (String) -> URL) {
        let entry = PreviewSSHSamples.entries()[0]
        let second = PreviewSSHSamples.entries()[1]
        func draw(_ name: String, entries: [SSHServerEntry], connector: SSHConnectorStatus, results: [UUID: SSHTryResult], trying: Set<UUID> = [], failures: [(name: String, reason: String)] = [], connectorError: String? = nil) {
            let ssh = sshModel(entries, connector: connector, connectorError: connectorError, tryResults: results, trying: trying)
            write(
                ServerResultView(ssh: ssh, ids: entries.map(\.id), failures: failures, back: {}, done: {}).background(background),
                appearance: appearance, to: out(name)
            )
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
