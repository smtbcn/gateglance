import AppKit
import GateGlanceCore
import SwiftUI

/// Sunucu penceresinin durumu. Şifre, parola ve anahtar yalnız bu nesnede ve yalnız pencere açıkken durur;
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
    /// Kayıt yerine form yenilendiğinde gösterilen ileti (ör. kip pencere açıkken menüden değişti).
    @Published var formNotice: String?
    @Published var confirmingDelete = false
    @Published private(set) var saving = false

    var close: () -> Void = {}
    /// Özel anahtar dosyası seçici. Pencere yöneticisi gerçek `NSOpenPanel`'i takar; anlık görüntüde hiç çağrılmaz.
    var pickKeyFile: () async -> URL? = { nil }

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
        form = entry.map { SSHFormDraft(server: $0.server) } ?? SSHFormDraft()
        mode = entry?.server.mode ?? .prompt
        openedMode = entry?.server.mode ?? .prompt
        vpnProfileID = SSHPresentation.resolvedVPN(entry?.server.vpnProfileID, available: vpnProfiles.map(\.id))
        authKind = entry.map { $0.hasPrivateKey && !$0.hasPassword ? .privateKey : .password } ?? .password
    }

    /// Seçici ve kayıt için geçerli VPN seçimi: profil silinmişse "Yok".
    var selectedVPN: UUID? { SSHPresentation.resolvedVPN(vpnProfileID, available: vpnProfiles.map(\.id)) }

    var title: String { isNew ? "Sunucu ekle" : "Sunucuyu düzenle" }

    // MARK: Kayıtlı sırlar

    /// Listedeki güncel kayıt; liste yenilenmediyse ya da kayıt silindiyse pencere açılırkenki.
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

    /// Dosya seçici; içerik kasaya gider, yol saklanmaz.
    func chooseKeyFile() {
        Task {
            guard let url = await pickKeyFile() else { return }
            errors[.privateKey] = nil
            let data: Data
            do {
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                data = try handle.read(upToCount: SSHKeyFile.maxBytes + 1) ?? Data()
            } catch {
                errors[.privateKey] = "Dosya okunamadı."
                return
            }
            let check = SSHKeyFile.check(data)
            if let message = check.message {
                errors[.privateKey] = message
                return
            }
            loadedKey = LoadedKey(fileName: url.lastPathComponent, secret: Secret(data: data))
            removePrivateKey = false
        }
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
                    scan = .done(keys, SSHHostKeyComparison.compare(stored: known, scanned: keys))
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
        var found = SSHFormChecks.errors(
            mode: mode, hasHostKeys: !hostKeys.isEmpty,
            canLogIn: SSHCredentialPlanner.canLogIn(stored: stored, changes: credentials),
            authKind: authKind, portValid: port != nil
        )
        if let note = scanNote { found[.hostKeys] = found[.hostKeys] ?? note }
        let draft = draftServer()
        if let draft { found.merge(localErrors(draft, credentials)) { first, _ in first } }
        guard found.isEmpty, let server = draft else {
            errors = found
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
                close()
            } catch {
                restore(credentials)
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

    func delete() {
        guard !saving else { return }
        saving = true
        formError = nil
        Task {
            defer { saving = false }
            do {
                try await ssh.delete(id)
                clearSecrets()
                close()
            } catch {
                formError = SSHPresentation.failureText(error, action: .delete)
            }
        }
    }

    /// Pencere kapanırken çağrılır.
    func clearSecrets() {
        password = ""
        passphrase = ""
        loadedKey = nil
        scanTask?.cancel()
    }

    func clearError(_ field: SSHField) {
        errors[field] = nil
    }
}
