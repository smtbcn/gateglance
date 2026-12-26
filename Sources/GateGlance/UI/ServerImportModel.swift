import Foundation
import GateGlanceCore

/// "Sunucuları içe aktar" ekranının durumu. `~/.ssh` yalnız ekran açılınca (kullanıcı eylemi) okunur; parmak izi taraması
/// yalnız kutucuğu işaretlenen satır için yapılır; anahtar içeriği yalnız "Ekle" ile okunur ve doğrudan kasaya gider.
/// Şifre ve parola yalnız bu nesnede ve ekran açıkken durur.
@MainActor
final class SSHImportModel: ObservableObject {
    enum Step: Equatable { case loading, list, result }

    enum Availability: Equatable {
        case selectable
        case unsupported(String)
        /// Sunucu kimliği uyuşmuyor ya da iptal edilmiş: işaretlenemez, kutu kapalı kalır, uyarı satırda durur.
        case blocked(String)
        case added
    }

    struct Row: Identifiable {
        var candidate: SSHImportCandidate
        var availability: Availability
        var selected = false
        var alias: String
        var key: SSHImportKeyState = .notChecked
        var password = ""
        var passphrase = ""
        /// Anahtar parolalı çıktı: parola yazılıp yeniden "Ekle"ye basılır.
        var needsPassphrase = false
        var error: String?
        var addedID: UUID?
        var id: String { candidate.name }

        /// Şifresiz kipte anahtar bulunamadıysa şifre sorulur.
        func needsPassword(mode: SSHMode) -> Bool { mode == .passwordless && candidate.identityFile == nil }

        /// İşaretli satırda eklemeyi bekleten şey (tek cümle); nil: eklenebilir.
        func waiting(mode: SSHMode) -> String? {
            guard selected, availability == .selectable else { return nil }
            switch key {
            case .scanning, .notChecked: return "\(candidate.name) için sunucu kimliği alınıyor."
            case .needsApproval: return "\(candidate.name) için kimlik onayı bekleniyor."
            case .failed: return "\(candidate.name) sunucusuna ulaşılamadı."
            case .mismatch, .revoked: return nil
            case .verified, .approved: break
            }
            if needsPassword(mode: mode), password.isEmpty { return "\(candidate.name) için şifre bekleniyor." }
            return nil
        }
    }

    private let ssh: SSHModel
    private let importer: SSHImportService?
    private var scans: [String: Task<Void, Never>] = [:]
    private var configNames: Set<String> = []

    @Published private(set) var step: Step = .loading
    @Published var rows: [Row] = []
    @Published var mode: SSHMode = .passwordless
    @Published private(set) var problem: String?
    @Published private(set) var adding = false
    /// Ekleme sırasında eklenemeyen satırların nedenleri (sonuç adımında).
    @Published private(set) var failures: [(name: String, reason: String)] = []

    var close: () -> Void = {}

    init(ssh: SSHModel) {
        self.ssh = ssh
        importer = ssh.importer
    }

    /// Anlık görüntü için hazır durum.
    init(ssh: SSHModel, step: Step, rows: [Row], mode: SSHMode = .passwordless, problem: String? = nil, failures: [(name: String, reason: String)] = []) {
        self.ssh = ssh
        self.failures = failures
        importer = ssh.importer
        self.step = step
        self.rows = rows
        self.mode = mode
        self.problem = problem
    }

    var selectedCount: Int { rows.filter { $0.selected && $0.availability == .selectable }.count }
    /// "Ekle (N)": yalnız gerçekten eklenebilenler (kimliği doğrulanmış ve şifresi tamam).
    var addableCount: Int { rows.filter { $0.selected && $0.availability == .selectable && $0.waiting(mode: mode) == nil }.count }
    /// Eklemeyi bekleten ilk şey (düğmenin yanında tek cümle). Eklenebilen varken de eksik satır varsa söylenir.
    var waitingSentence: String? { rows.compactMap { $0.waiting(mode: mode) }.first }
    var addedIDs: [UUID] { rows.compactMap(\.addedID) }
    var hasUnsavedChanges: Bool { step == .list && selectedCount > 0 }
    /// Ekleme sürüyor ya da sonuç adımında; sunucu anahtarı değişince ekran bölünmez.
    var hasWorkInProgress: Bool { adding || step == .result }

    // MARK: Okuma

    func load() async {
        step = .loading
        guard let importer else {
            problem = "Bu kipte ssh ayarı okunamaz."
            step = .list
            return
        }
        let listing = await importer.listCandidates()
        configNames = Set(listing.candidates.map(\.name))
        let existing = ssh.entries.map(\.server)
        var taken = Set(existing.map { $0.alias.lowercased() }).union(configNames.map { $0.lowercased() })
        rows = listing.candidates.map { candidate in
            let availability: Availability
            if let reason = candidate.unsupportedReason {
                availability = .unsupported(reason)
            } else if SSHImportAlias.isAdded(candidate, among: existing) {
                availability = .added
            } else {
                availability = .selectable
            }
            let alias = SSHImportAlias.suggest(for: candidate.name, taken: taken)
            if availability == .selectable { taken.insert(alias.lowercased()) }
            return Row(candidate: candidate, availability: availability, alias: alias)
        }
        problem = rows.isEmpty ? (listing.problem ?? "~/.ssh/config içinde sunucu bulunamadı.") : nil
        step = .list
    }

    // MARK: Seçim ve parmak izi

    func setSelected(_ name: String, _ selected: Bool) {
        guard let index = rows.firstIndex(where: { $0.id == name }), rows[index].availability == .selectable else { return }
        rows[index].selected = selected
        rows[index].error = nil
        scans[name]?.cancel()
        scans[name] = nil
        guard selected else {
            rows[index].key = .notChecked
            rows[index].password = ""
            rows[index].passphrase = ""
            return
        }
        scan(name)
    }

    private func scan(_ name: String) {
        guard let importer, let index = rows.firstIndex(where: { $0.id == name }) else { return }
        let candidate = rows[index].candidate
        rows[index].key = .scanning
        scans[name] = Task {
            let state: SSHImportKeyState
            do {
                state = SSHImportKeyState(try await importer.inspectHostKeys(candidate))
            } catch {
                state = .failed(SSHPresentation.failureText(error, action: .scanHostKey))
            }
            guard !Task.isCancelled, let now = rows.firstIndex(where: { $0.id == name }), rows[now].selected else { return }
            rows[now].key = state
            // Kaydedilemeyen satır: işaret kalkar, kutu kapanır, uyarı satırda durur.
            switch state {
            case .mismatch:
                rows[now].availability = .blocked("Bu sunucunun kimliği, bu Mac'in hatırladığından farklı. Sunucu değişmiş ya da biri araya girmiş olabilir; kaydedilmez.")
                rows[now].selected = false
            case .revoked:
                rows[now].availability = .blocked("Bu sunucunun anahtarı iptal edilmiş; kaydedilmez.")
                rows[now].selected = false
            default: break
            }
        }
    }

    func retryScan(_ name: String) { scan(name) }

    func setAlias(_ name: String, _ value: String) {
        guard let index = rows.firstIndex(where: { $0.id == name }) else { return }
        rows[index].alias = value
        rows[index].error = nil
    }

    func setPassword(_ name: String, _ value: String) {
        guard let index = rows.firstIndex(where: { $0.id == name }) else { return }
        rows[index].password = value
        rows[index].error = nil
    }

    func setPassphrase(_ name: String, _ value: String) {
        guard let index = rows.firstIndex(where: { $0.id == name }) else { return }
        rows[index].passphrase = value
        rows[index].error = nil
    }

    /// Bu Mac'in daha önce görmediği sunucunun kimliğini kullanıcı onaylar.
    func approve(_ name: String) {
        guard let index = rows.firstIndex(where: { $0.id == name }), case .needsApproval(let keys) = rows[index].key else { return }
        rows[index].key = .approved(keys)
        rows[index].error = nil
    }

    // MARK: Ekleme

    func addSelected() {
        guard !adding, addableCount > 0 else { return }
        adding = true
        failures = []
        Task {
            defer { adding = false }
            for name in rows.filter({ $0.selected && $0.availability == .selectable && $0.waiting(mode: mode) == nil }).map(\.id) {
                await add(name)
            }
            let added = addedIDs
            // Eklenen varsa sonuç adımı; yoksa hatalar satırlarda kalır.
            if !added.isEmpty {
                failures = rows.filter { $0.selected && $0.availability == .selectable }.compactMap { row in row.error.map { (row.candidate.name, $0) } }
                step = .result
                for id in added { ssh.tryConnection(id) }
            }
        }
    }

    private func add(_ name: String) async {
        guard let index = rows.firstIndex(where: { $0.id == name }) else { return }
        let row = rows[index]
        func fail(_ text: String) { if let now = rows.firstIndex(where: { $0.id == name }) { rows[now].error = text } }
        rows[index].error = nil

        let alias = row.alias.trimmingCharacters(in: .whitespaces)
        if let issue = SSHServerValidator.aliasIssue(alias) { return fail(issue) }
        if rows.contains(where: { $0.id != name && $0.addedID != nil && $0.alias.lowercased() == alias.lowercased() }) {
            return fail(SSHServiceError.aliasInUse.message)
        }
        guard let keys = row.key.savableKeys else {
            switch row.key {
            case .scanning: return fail("Sunucu kimliği alınıyor; bekleyin.")
            case .needsApproval: return fail("Önce sunucu kimliğini onaylayın.")
            case .mismatch, .revoked: return fail("Sunucu kimliği uyuşmuyor; kaydedilemez.")
            default: return fail("Sunucu kimliği alınamadı.")
            }
        }

        var changes = SSHCredentialChanges()
        if mode == .passwordless {
            if let path = row.candidate.identityFile {
                let data: Data
                do { data = try importer?.readKey(path: path) ?? Data() } catch { return fail("Anahtar dosyası okunamadı.") }
                if let message = SSHKeyFile.check(data).message { return fail(message) }
                if SSHKeyFile.isPassphraseProtected(data), row.passphrase.isEmpty {
                    if let now = rows.firstIndex(where: { $0.id == name }) { rows[now].needsPassphrase = true }
                    return fail("Anahtar parolalı. Parolayı yazıp yeniden Ekle'ye basın.")
                }
                changes.privateKey = .set(Secret(data: data))
                if !row.passphrase.isEmpty { changes.passphrase = .set(Secret(row.passphrase)) }
            } else {
                guard !row.password.isEmpty else { return fail("Şifre yazın.") }
                changes.password = .set(Secret(row.password))
            }
        }
        let server = SSHServer(
            alias: alias, host: row.candidate.host, port: row.candidate.port, username: row.candidate.user, mode: mode,
            hostKeys: SSHHostKeyComparison.lines(from: keys)
        )
        do {
            try await ssh.save(server, credentials: changes)
            if let now = rows.firstIndex(where: { $0.id == name }) {
                rows[now].addedID = server.id
                rows[now].availability = .added
                rows[now].password = ""
                rows[now].passphrase = ""
            }
        } catch let error as SSHServiceError {
            fail(error.message)
        } catch {
            fail(SSHPresentation.failureText(error, action: .save))
        }
    }

    /// Sonuç adımından listeye dönüş (eklenemeyen satırları düzeltmek için).
    func backToList() { step = .list }

    func clearSecrets() {
        for index in rows.indices {
            rows[index].password = ""
            rows[index].passphrase = ""
        }
        for task in scans.values { task.cancel() }
        scans = [:]
    }
}
