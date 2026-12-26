import AppKit
import GateGlanceCore
import SwiftUI

/// Sunucu formunun durumu. Şifre, parola ve anahtar yalnız bu nesnede ve yalnız form açıkken durur;
/// kayıtta `Secret`'a alınıp alanlar boşaltılır.
@MainActor
final class SSHEditorModel: ObservableObject {
    struct VPNChoice: Identifiable, Equatable {
        var id: UUID
        var name: String
    }

    /// Sunucunun hangi adres ve port için anahtarının onaylandığı.
    struct Endpoint: Equatable {
        var host: String
        var port: Int?
    }

    enum ScanState: Equatable {
        case idle
        case scanning
        case done([SSHHostKey], SSHHostKeyComparison)
        case failed(String)
    }

    struct LoadedKey {
        var fileName: String
        var secret: Secret
    }

    /// Formun adımı. Yeni sunucuda: seçim → form → (parmak izi) → sonuç. Var olan sunucuda doğrudan form.
    enum Step: Equatable {
        case choose, form, fingerprint, result
    }

    let id: UUID
    let isNew: Bool
    let original: SSHServerEntry?
    let vpnProfiles: [VPNChoice]
    private let ssh: SSHModel

    @Published var form: SSHFormDraft
    @Published var mode: SSHMode
    @Published var vpnProfileID: UUID?
    @Published private(set) var authKind: SSHAuthKind
    @Published var password = ""
    @Published var passphrase = ""
    @Published var loadedKey: LoadedKey?
    @Published private(set) var removePassword = false
    @Published private(set) var removePrivateKey = false
    @Published private(set) var removePassphrase = false
    @Published var scan: ScanState = .idle
    @Published var errors: [SSHField: String] = [:]
    @Published var formError: String?
    /// Kayıt yerine form yenilendiğinde gösterilen ileti (ör. kip form açıkken menüden değişti).
    @Published var formNotice: String?
    @Published private(set) var saving = false

    @Published var step: Step
    /// Yapıştırma kutusu; metin yapışınca (tek hamlede birden çok karakter) ayrıştırılır ve kutu boşaltılıp kaybolur.
    /// Elle yazılan metin Return ya da "Devam" ile işlenir; yazarken form değişmez.
    @Published var pasteText = "" {
        didSet { if pasteText.count - oldValue.count > 1 { applyPaste() } }
    }
    /// Yapıştır kartı seçildi ve pano boştu: yapıştırma kutusu görünür.
    @Published private(set) var pasteChosen = false
    /// Yapıştırılan bilgilerden doldurulmuş özet görünümü (metin kutusu yok; yalnız eksikler sorulur).
    @Published private(set) var pastedSummary = false
    /// Ayrıştırıcının tahmin ettiği alanlar: "Kontrol edin".
    @Published private(set) var uncertain: Set<SSHField> = []
    /// Metinde bulunamayıp sorulacak alanlar.
    @Published private(set) var asking: Set<SSHField> = []
    @Published var advancedOpen = false
    /// ~/.ssh içindeki özel anahtar adayları (ad; içerik okunmaz).
    @Published private(set) var keyCandidates: [SSHKeyFileInfo] = []
    /// Seçilen `.pub` dosyasının eşi (özel anahtar) varsa yolu.
    @Published var publicKeyPeer: String?
    /// ~/.ssh/config'teki Host adları (kısa ad çakışması uyarısı için).
    @Published private(set) var configNames: Set<String> = []
    /// Parmak izi adımının reddi (ör. metindeki iz sunucununkiyle uyuşmadı); doluysa kaydedilemez.
    @Published private(set) var fingerprintRefusal: String?
    @Published private(set) var savedID: UUID?
    /// Parmak izi onayından sonra kayıt kendiliğinden sürer (yeni sunucu); "Yeniden al"da yalnız forma dönülür.
    private var savesAfterApproval = false
    private var pastedFingerprints: [String] = []
    private var puttyKey = false
    private var openedForm: SSHFormDraft

    /// Kayıt bitince, silinince ve "Vazgeç"te çağrılır. Panel geçersiz kalmış formun gecikmiş çağrısını kimlikle ayıklar.
    var close: () -> Void = {}
    /// "Sil…" düğmesi: panelin içindeki soru kartını açar.
    var askDelete: () -> Void = {}
    /// Özel anahtar dosyası seçici; verilen klasörde açılır (nil: sistemin seçtiği). Panel gerçek `NSOpenPanel`'i
    /// sayfa olarak takar; anlık görüntüde hiç çağrılmaz.
    var pickKeyFile: (URL?) async -> URL? = { _ in nil }
    /// Panonun metni. Yalnız "Yapıştır" düğmesi çağırır; pano kendiliğinden okunmaz. Anlık görüntüde nil döner.
    var readPasteboard: () -> String? = { nil }
    /// "Bu Mac'ten al": içe aktarma ekranını açar (bu formun yerine geçer).
    var openImport: () -> Void = {}
    var importer: SSHImportService? { ssh.importer }

    /// Formun dayandığı kayıtlı kip; kayıt yerine form yenilenince güncellenir.
    private var openedMode: SSHMode
    private var approved: (endpoint: Endpoint, lines: [String])?
    private var scanTask: Task<Void, Never>?

    init(ssh: SSHModel, entry: SSHServerEntry?, vpnProfiles: [VPNChoice] = []) {
        self.ssh = ssh
        self.vpnProfiles = vpnProfiles
        original = entry
        id = entry?.id ?? UUID()
        isNew = entry == nil
        step = entry == nil ? .choose : .form
        let draft = entry.map { SSHFormDraft(server: $0.server) } ?? SSHFormDraft()
        form = draft
        openedForm = draft
        // Yeni sunucuda varsayılan Şifresiz: bu formun amacı kendiliğinden girişi kurmaktır.
        mode = entry?.server.mode ?? .passwordless
        openedMode = entry?.server.mode ?? .passwordless
        vpnProfileID = SSHPresentation.resolvedVPN(entry?.server.vpnProfileID, available: vpnProfiles.map(\.id))
        authKind = entry.map { $0.hasPrivateKey && !$0.hasPassword ? .privateKey : .password } ?? .password
    }

    /// Seçici ve kayıt için geçerli VPN seçimi: profil silinmişse "Yok".
    var selectedVPN: UUID? { SSHPresentation.resolvedVPN(vpnProfileID, available: vpnProfiles.map(\.id)) }

    var title: String { isNew ? "Sunucu ekle" : "Sunucuyu düzenle" }

    // MARK: Kayıtlı sırlar

    /// Listedeki güncel kayıt; liste yenilenmediyse ya da kayıt silindiyse form açılırkenki.
    private var current: SSHServerEntry? { isNew ? nil : (ssh.entry(id) ?? original) }

    var storedPassword: Bool { original?.hasPassword ?? false }
    var storedPrivateKey: Bool { original?.hasPrivateKey ?? false }
    var storedPassphrase: Bool { original?.hasPassphrase ?? false }

    private var stored: SSHCredentialPlanner.Stored {
        SSHCredentialPlanner.Stored(password: storedPassword, privateKey: storedPrivateKey, passphrase: storedPassphrase)
    }

    func selectAuthKind(_ kind: SSHAuthKind) {
        guard kind != authKind else { return }
        authKind = kind
        // Gizlenen türün yazılmış değeri bellekte kalmasın.
        switch kind {
        case .privateKey:
            password = ""
        case .password:
            passphrase = ""
            loadedKey = nil
        }
        errors[.password] = nil
        errors[.privateKey] = nil
        errors[.passphrase] = nil
    }

    func toggleRemove(_ field: SSHField) {
        switch field {
        case .password:
            removePassword.toggle()
            if removePassword { password = "" }
        case .privateKey:
            removePrivateKey.toggle()
            if removePrivateKey { loadedKey = nil; passphrase = ""; removePassphrase = false }
        case .passphrase:
            removePassphrase.toggle()
            if removePassphrase { passphrase = "" }
        default: break
        }
    }

    /// Dosya seçici: ~/.ssh'de (gizli dosyalar görünür) açılır; içerik kasaya gider, yol saklanmaz.
    func chooseKeyFile() {
        Task {
            guard let url = await pickKeyFile(importer?.sshDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) }) else { return }
            loadKey(from: url)
        }
    }

    /// Forma bırakılan ya da menüden seçilen dosya.
    func loadKey(from url: URL) {
        errors[.privateKey] = nil
        publicKeyPeer = nil
        let data: Data
        do {
            if let importer {
                data = try importer.readKey(path: url.path)
            } else {
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                data = try handle.read(upToCount: SSHKeyFile.maxBytes + 1) ?? Data()
            }
        } catch {
            errors[.privateKey] = "Dosya okunamadı ya da özel anahtar olamayacak kadar büyük."
            return
        }
        if setKey(data, name: url.lastPathComponent) == .publicKey, url.pathExtension == "pub" {
            let peer = String(url.path.dropLast(4))
            var info = stat()
            if stat(peer, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG { publicKeyPeer = peer }
        }
    }

    /// Eşi bulunan `.pub` seçildiyse onun özel anahtarını kullanır.
    func usePeerPrivateKey() {
        guard let peer = publicKeyPeer else { return }
        loadKey(from: URL(fileURLWithPath: peer))
    }

    /// "Yapıştır" düğmesi ya da ⌘V: metin özel anahtarsa kasaya gidecek anahtar olur.
    func pasteKeyText(_ text: String) {
        errors[.privateKey] = nil
        publicKeyPeer = nil
        setKey(Data(text.utf8), name: "yapıştırılan anahtar")
    }

    func pasteKeyFromPasteboard() {
        guard let text = readPasteboard() else { return }
        pasteKeyText(text)
    }

    @discardableResult
    private func setKey(_ data: Data, name: String) -> SSHKeyFileCheck {
        if data.starts(with: Data("PuTTY-User-Key-File".utf8)) {
            errors[.privateKey] = SSHPaste.puttyMessage
            return .unsupported
        }
        let check = SSHKeyFile.check(data)
        if let message = check.message {
            errors[.privateKey] = message
            return check
        }
        authKind = .privateKey
        password = ""
        loadedKey = LoadedKey(fileName: name, secret: Secret(data: data))
        removePrivateKey = false
        if SSHKeyFile.isPassphraseProtected(data) { advancedOpen = true }
        return check
    }

    /// ~/.ssh içindeki anahtar adayları ve config Host adları. Form açılınca (kullanıcı eylemi) okunur.
    func loadHomeHints() async {
        guard let importer else { return }
        configNames = await importer.configHostNames()
        keyCandidates = await importer.keyFiles()
    }

    /// Kısa ad `~/.ssh/config`teki bir Host adıyla aynıysa uyarı (engellemez).
    var aliasWarning: String? { SSHServerValidator.configShadowWarning(alias: form.alias, configHosts: configNames) }

    // MARK: Yapıştırma

    /// Metin ayrıştırılır, alanlar dolar, kutu boşaltılır. Metin hiçbir yere yazılmaz.
    private func applyPaste() {
        let text = pasteText
        pasteText = ""
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let taken = Set(ssh.entries.map { $0.server.alias.lowercased() }).union(configNames.map { $0.lowercased() })
        let pasted = SSHPaste.form(from: ConnectionPasteParser.server(from: text), taken: taken)
        form = SSHFormDraft(alias: pasted.alias, host: pasted.host, port: pasted.port, username: pasted.username)
        uncertain = pasted.uncertain
        asking = Set(pasted.missing)
        pastedFingerprints = pasted.fingerprints
        puttyKey = pasted.isPuTTYKey
        errors = [:]
        if pasted.isPuTTYKey {
            authKind = .privateKey
            errors[.privateKey] = SSHPaste.puttyMessage
        } else if let key = pasted.privateKey {
            setKey(Data(key.utf8), name: "yapıştırılan anahtar")
            if !pasted.passphrase.isEmpty { passphrase = pasted.passphrase }
        } else if let file = pasted.identityFile {
            loadKey(from: URL(fileURLWithPath: file))
        } else {
            authKind = .password
            password = pasted.password
        }
        pastedSummary = true
        step = .form
    }

    /// Yapıştırma kutusu olmadan elle doldurmak için özet görünümünden çıkış.
    func editPastedFields() {
        pastedSummary = false
        asking = []
    }

    /// Kutuya elle yazılan metni işler (Return ya da "Devam").
    func applyTypedPaste() {
        if !pasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { applyPaste() }
    }

    /// "Yapıştır" kartı ya da ⌘V: pano doluysa ekran hemen dolar; boşsa yazmak için kutu açılır.
    func choosePaste() {
        if let text = readPasteboard(), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            pasteText = text
            applyTypedPaste()
        } else {
            pasteChosen = true
        }
    }

    func pasteFromPasteboard() {
        guard let text = readPasteboard() else { return }
        pasteText = text
    }

    func startManually() {
        step = .form
    }

    /// Yeni sunucunun boş formundan seçim adımına dönüş (başlıktaki "Geri").
    func backToChoose() {
        guard isNew, step == .form else { return }
        pastedSummary = false
        pasteChosen = false
        pasteText = ""
        uncertain = []
        asking = []
        step = .choose
    }

    /// Süren bir iş var mı: kayıt, tarama, parmak izi adımı ya da sonuç adımı. Sunucu anahtarı değişince form bunu bölmez.
    var hasWorkInProgress: Bool { saving || scan != .idle || step == .fingerprint || step == .result }

    /// Çıkarken kaydedilmemiş değişiklik var mı (panel kapanırken ve ekran değişirken sorulur).
    var hasUnsavedChanges: Bool {
        if step == .result { return false }
        if step == .choose { return !pasteText.isEmpty }
        if isNew {
            return form != SSHFormDraft() || !password.isEmpty || loadedKey != nil
        }
        return form != openedForm || !password.isEmpty || !passphrase.isEmpty || loadedKey != nil || removePassword || removePrivateKey
            || removePassphrase || mode != openedMode || hostKeysPendingSave
    }

    // MARK: Sunucu anahtarı

    var endpoint: Endpoint {
        Endpoint(host: form.host.trimmingCharacters(in: .whitespaces), port: SSHFormDraft.parsePort(form.port))
    }

    private var originalEndpoint: Endpoint? {
        original.map { Endpoint(host: $0.server.host, port: $0.server.port) }
    }

    /// Geçerli onaylı anahtarlar: yalnız aynı adres ve port için onaylananlar sayılır. Adres ya da port değişirse
    /// eski anahtarlar düşer (başka sunucuya ait olurlar); eski değere dönülürse geri gelir.
    var hostKeys: [String] {
        if let approved, approved.endpoint == endpoint { return approved.lines }
        if let original, originalEndpoint == endpoint { return original.server.hostKeys }
        return []
    }

    /// Geçerli onaylı anahtarlar, gösterim için.
    var hostKeyDisplay: [SSHHostKeyDisplay] { SSHHostKeyComparison.display(stored: hostKeys) }

    /// Onaylanan anahtarlar kayıtlıdan farklı: kaydedilince geçerli olur.
    var hostKeysPendingSave: Bool { hostKeys != (original?.server.hostKeys ?? []) }

    func scanHostKeys() {
        errors[.hostKeys] = nil
        errors[.host] = nil
        errors[.port] = nil
        let target = endpoint
        guard !target.host.isEmpty else { errors[.host] = "Önce adresi yazın."; return }
        guard let port = target.port else { errors[.port] = SSHFormDraft.portMessage; return }
        scanTask?.cancel()
        scan = .scanning
        let known = hostKeys
        scanTask = Task {
            do {
                let keys = try await ssh.scanHostKeys(host: target.host, port: port)
                guard !Task.isCancelled, endpoint == target else { return }
                if keys.isEmpty {
                    scan = .failed("Sunucu anahtar göstermedi.")
                } else {
                    let comparison = SSHHostKeyComparison.compare(stored: known, scanned: keys)
                    scan = .done(keys, comparison)
                    if step == .fingerprint { decideFingerprint(keys, comparison) }
                }
            } catch {
                guard !Task.isCancelled else { return }
                scan = .failed(SSHPresentation.failureText(error, action: .scanHostKey))
            }
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        scan = .idle
        fingerprintRefusal = nil
        if step == .fingerprint { step = .form }
    }

    /// Parmak izi adımını başlatır; kayıt onaydan sonra sürüyorsa `afterSave: true`.
    private func beginFingerprintStep(savesAfterApproval: Bool) {
        self.savesAfterApproval = savesAfterApproval
        fingerprintRefusal = nil
        step = .fingerprint
        scanHostKeys()
    }

    /// "Yeniden al" (var olan sunucu): parmak izi adımı açılır, onaydan sonra forma dönülür.
    func rescanFromForm() { beginFingerprintStep(savesAfterApproval: false) }

    /// İlk bağlanışta metindeki parmak izi sunucununkiyle eşleşirse onay istenmez; eşleşmezse kaydedilmez. Kayıtlıyla aynıysa
    /// soru sorulmaz. Değişmiş anahtar ve metinsiz ilk bağlanış kullanıcıya sorulur.
    private func decideFingerprint(_ keys: [SSHHostKey], _ comparison: SSHHostKeyComparison) {
        switch comparison {
        case .same:
            approveScanned()
            if savesAfterApproval { save() }
        case .firstTime:
            switch SSHPaste.firstConnect(scanned: keys, pasted: pastedFingerprints) {
            case .autoApproved(let matched):
                approved = (endpoint, SSHHostKeyComparison.lines(from: matched))
                scan = .idle
                if savesAfterApproval { save() } else { step = .form }
            case .mismatch:
                fingerprintRefusal = "Metindeki parmak izi sunucunun gösterdiğiyle uyuşmuyor. Sunucu yanlış olabilir; kaydedilmedi."
            case .needsApproval:
                break
            }
        case .changed:
            break
        }
    }

    /// Parmak izi adımındaki "Devam et" (ilk bağlanış) ya da "Yeni anahtarı onayla" (değişmiş).
    func approveFingerprint() {
        approveScanned()
        if savesAfterApproval { save() } else { step = .form }
    }

    /// Alınan anahtarlar kaydedilmek üzere onaylanır; kayıt "Kaydet" ile olur.
    func approveScanned() {
        guard case .done(let keys, _) = scan else { return }
        approved = (endpoint, SSHHostKeyComparison.lines(from: keys))
        scan = .idle
        errors[.hostKeys] = nil
        objectWillChange.send()
    }

    // MARK: Sistem onayı ipucu

    /// Kayıtlı sunucuda bu değişiklik sistem onayı ister mi (`SSHServerChangePolicy`).
    var needsSystemApproval: Bool {
        guard let current, let draft = draftServer() else { return false }
        return SSHServerChangePolicy.requiresApproval(
            existing: current.server, new: draft, keepsSecret: current.hasPassword || current.hasPrivateKey || current.hasPassphrase
        )
    }

    private func draftServer() -> SSHServer? {
        guard let port = SSHFormDraft.parsePort(form.port) else { return nil }
        return SSHServer(
            id: id,
            alias: form.alias.trimmingCharacters(in: .whitespaces),
            host: form.host.trimmingCharacters(in: .whitespaces),
            port: port,
            username: form.username.trimmingCharacters(in: .whitespaces),
            mode: mode,
            // Var olan kayıtta hizmet kayıtlı erişimi korur; yeni kayıtta açık başlar.
            accessEnabled: current?.server.accessEnabled ?? true,
            hostKeys: hostKeys,
            vpnProfileID: selectedVPN
        )
    }

    // MARK: Kayıt ve silme

    private func credentialChanges() -> SSHCredentialChanges {
        var input = SSHCredentialPlanner.Input(
            kind: authKind, stored: stored,
            password: password.isEmpty ? nil : Secret(password),
            privateKey: loadedKey?.secret,
            passphrase: passphrase.isEmpty ? nil : Secret(passphrase)
        )
        input.removePassword = removePassword
        input.removePrivateKey = removePrivateKey
        input.removePassphrase = removePassphrase
        return SSHCredentialPlanner.plan(input)
    }

    func save() {
        guard !saving else { return }
        formError = nil
        formNotice = nil
        errors = [:]
        let credentials = credentialChanges()
        let port = SSHFormDraft.parsePort(form.port)
        // Yeni sunucuda (ya da Şifresiz ve anahtarsızda) parmak izi sonraki adımda sorulur; burada eksik sayılmaz.
        let asksFingerprint = hostKeys.isEmpty && (isNew || mode == .passwordless)
        var found = SSHFormChecks.errors(
            mode: mode, hasHostKeys: !hostKeys.isEmpty || asksFingerprint,
            canLogIn: SSHCredentialPlanner.canLogIn(stored: stored, changes: credentials),
            authKind: authKind, portValid: port != nil
        )
        if let note = scanNote { found[.hostKeys] = found[.hostKeys] ?? note }
        let draft = draftServer()
        if let draft {
            var local = localErrors(draft, credentials)
            // Anahtar sonraki adımda alınacak; hizmetin "anahtar yok" denetimi burada engel sayılmaz.
            if asksFingerprint { local[.hostKeys] = nil }
            found.merge(local) { first, _ in first }
        }
        guard found.isEmpty, let server = draft else {
            errors = found
            // Eksik alan gelişmiş bölümdeyse açılır.
            if found.keys.contains(.port) || found.keys.contains(.passphrase) { advancedOpen = true }
            return
        }
        if asksFingerprint, step != .fingerprint {
            beginFingerprintStep(savesAfterApproval: true)
            return
        }
        saving = true
        // Sır alanları isteğin sürdüğü sırada boşalır; başarısızlıkta Secret'tan geri gelir.
        password = ""
        passphrase = ""
        Task {
            defer { saving = false }
            if !isNew {
                // Pencere açıkken kip menüden değiştiyse eski kipi geri yazma: formu yenile, kullanıcıya söyle.
                await ssh.reload()
                if let refresh = SSHPresentation.modeRefresh(opened: openedMode, stored: ssh.entry(id)?.server.mode, edited: mode) {
                    mode = refresh.mode
                    openedMode = refresh.mode
                    formNotice = refresh.notice
                    restore(credentials)
                    return
                }
            }
            do {
                try await ssh.save(server, credentials: credentials)
                clearSecrets()
                if isNew {
                    savedID = server.id
                    step = .result
                    ssh.tryConnection(server.id)
                } else {
                    close()
                }
            } catch {
                restore(credentials)
                if step == .fingerprint { step = .form }
                show(error)
            }
        }
    }

    /// Hizmetin kaydetmeden önce yaptığı denetimin (`SSHServerRules.check`) aynısı: aynı iletiler, alan yanında.
    /// Kısa ad çakışması yerel listeye göre bakılır; hizmet yine de yazarken yeniden denetler.
    private func localErrors(_ server: SSHServer, _ credentials: SSHCredentialChanges) -> [SSHField: String] {
        let stored = original.map { (server: $0.server, secrets: SSHSecretPresence(password: $0.hasPassword, privateKey: $0.hasPrivateKey, passphrase: $0.hasPassphrase)) }
        do {
            try SSHServerRules.check(server, changes: credentials, stored: stored, others: ssh.entries.map(\.server))
            return [:]
        } catch SSHServiceError.invalid(let fields) {
            return fields
        } catch SSHServiceError.aliasInUse {
            return [.alias: SSHServiceError.aliasInUse.message]
        } catch {
            return [:]
        }
    }

    /// Kaydedilmemiş bir tarama sonucu varken kaydetmek, kullanıcının onay vermediği anahtarı sessizce yok sayar.
    private var scanNote: String? {
        if case .done = scan { return "Alınan anahtarı onaylayın ya da vazgeçin." }
        return nil
    }

    private func restore(_ credentials: SSHCredentialChanges) {
        if case .set(let secret) = credentials.password { password = secret.revealed() }
        if case .set(let secret) = credentials.passphrase { passphrase = secret.revealed() }
    }

    private func show(_ error: Error) {
        guard let service = error as? SSHServiceError else {
            formError = SSHPresentation.failureText(error, action: .save)
            return
        }
        switch service {
        case .invalid(let fields): errors = fields
        case .aliasInUse: errors[.alias] = service.message
        case .secretMissing: errors[authKind == .privateKey ? .privateKey : .password] = service.message
        default: formError = SSHPresentation.failureText(service, action: .save)
        }
    }

    /// Soru kartındaki "Sil" onayı. Başarıda form kapanır ve nil döner; hata varsa kartta gösterilecek metni verir.
    func confirmDelete() async -> String? {
        guard !saving else { return nil }
        saving = true
        formError = nil
        defer { saving = false }
        do {
            try await ssh.delete(id)
            clearSecrets()
            close()
            return nil
        } catch {
            return SSHPresentation.failureText(error, action: .delete)
        }
    }

    /// Formdan çıkarken ve panel kapanırken çağrılır. Süren tarama iptal edilir; takılı kalmaması için adım forma döner.
    func clearSecrets() {
        password = ""
        passphrase = ""
        loadedKey = nil
        scanTask?.cancel()
        if scan == .scanning {
            scan = .idle
            fingerprintRefusal = nil
            if step == .fingerprint { step = .form }
        }
    }

    func clearError(_ field: SSHField) {
        errors[field] = nil
    }
}
