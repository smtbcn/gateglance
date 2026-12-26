import Foundation

// "Sunucuları içe aktar" penceresinin saf mantığı: `ssh -G` çıktısının ayrıştırılması, ad önerisi, known_hosts kararı,
// satır durumları. Dosyaya, sürece ya da ağa dokunmaz; okuma işlerini `SSHImportService` yapar (GateGlanceSSH).

/// `~/.ssh/config`teki bir Host adı ve `ssh -G` ile çözülmüş değerleri.
public struct SSHImportCandidate: Equatable, Sendable, Identifiable {
    public var name: String
    public var host: String
    public var port: Int
    public var user: String
    /// Seçilen özel anahtar dosyası (var olan ilk `IdentityFile`, yoksa varsayılan `id_*`); yoksa nil. İçeriği okunmadı.
    public var identityFile: String?
    public var hostKeyAlias: String?
    /// Genişletilmiş `UserKnownHostsFile` yolları.
    public var knownHostsFiles: [String]
    /// Doluysa seçilemez; neden Türkçe.
    public var unsupportedReason: String?

    public var id: String { name }

    public init(
        name: String, host: String, port: Int = 22, user: String, identityFile: String? = nil, hostKeyAlias: String? = nil,
        knownHostsFiles: [String] = [], unsupportedReason: String? = nil
    ) {
        self.name = name
        self.host = host
        self.port = port
        self.user = user
        self.identityFile = identityFile
        self.hostKeyAlias = hostKeyAlias
        self.knownHostsFiles = knownHostsFiles
        self.unsupportedReason = unsupportedReason
    }

    /// "kullanıcı@adres" (port 22 değilse ":port").
    public var target: String { "\(user)@\(host)" + (port == 22 ? "" : ":\(port)") }
}

/// Okuma sonucu: adaylar ve (varsa) neden boş kaldığı.
public struct SSHImportListing: Equatable, Sendable {
    public var candidates: [SSHImportCandidate]
    /// `~/.ssh/config` yok ya da okunamadı (Türkçe).
    public var problem: String?

    public init(candidates: [SSHImportCandidate] = [], problem: String? = nil) {
        self.candidates = candidates
        self.problem = problem
    }
}

/// ~/.ssh içinde bulunan özel anahtar adayı (yalnız ad; içerik okunmaz).
public struct SSHKeyFileInfo: Equatable, Sendable, Identifiable {
    public var name: String
    public var path: String
    public var id: String { path }

    public init(name: String, path: String) {
        self.name = name
        self.path = path
    }
}

/// Sunucunun gösterdiği anahtarlar ve known_hosts ile karşılaştırması.
public struct SSHHostKeyInspection: Equatable, Sendable {
    public var scanned: [SSHHostKey]
    public var verdict: SSHKnownHostsVerdict

    public init(scanned: [SSHHostKey], verdict: SSHKnownHostsVerdict) {
        self.scanned = scanned
        self.verdict = verdict
    }
}

/// Gerçek ev klasörünü okuyan (GateGlanceSSH) ya da taklit eden hizmet. Ev klasörü enjekte edilir; arayüz hiçbir yolu
/// kendisi kurmaz.
public protocol SSHImportService: Sendable {
    /// Seçim penceresinin açılacağı klasör (`~/.ssh`); taklitte nil.
    var sshDirectory: String? { get }
    /// `~/.ssh/config` ve Include'ları okunur, adlar `ssh -G` ile çözülür. Yalnız kullanıcı eylemiyle çağrılır.
    func listCandidates() async -> SSHImportListing
    /// Yalnız Host adları (çözmeden): kısa ad çakışması uyarısı için.
    func configHostNames() async -> Set<String>
    /// Sunucuyu tarar (`ssh-keyscan`) ve known_hosts ile karşılaştırır. Kaydetmez.
    func inspectHostKeys(_ candidate: SSHImportCandidate) async throws -> SSHHostKeyInspection
    /// Özel anahtar dosyasının içeriği (yalnız "Ekle" ile). Düz dosya, en çok `SSHKeyFile.maxBytes`.
    func readKey(path: String) throws -> Data
    /// ~/.ssh içindeki özel anahtar adayları: eşi `.pub` olanlar ve `id_*`. İçerik okunmaz.
    func keyFiles() async -> [SSHKeyFileInfo]
}

// MARK: ssh -G çıktısı

public enum SSHResolvedConfig {
    /// `ssh -G <ad>` çıktısından aday kurar. `identityExists`: dosya var mı (yalnız `stat`).
    public static func candidate(
        name: String, output: String, home: String, identityExists: (String) -> Bool
    ) -> SSHImportCandidate {
        var host = "", user = "", port = 22
        var identities: [String] = []
        var knownHosts: [String] = []
        var alias: String?
        var proxy = false
        for raw in output.split(whereSeparator: \.isNewline) {
            let line = String(raw)
            guard let space = line.firstIndex(of: " ") else { continue }
            let key = line[..<space].lowercased()
            let value = String(line[line.index(after: space)...]).trimmingCharacters(in: .whitespaces)
            switch key {
            case "hostname": host = value
            case "user": user = value
            case "port": port = Int(value) ?? 22
            case "identityfile":
                if value.lowercased() != "none", let path = expand(value, home: home) { identities.append(path) }
            case "userknownhostsfile":
                knownHosts += value.split(separator: " ").compactMap { expand(String($0), home: home) }
            case "hostkeyalias": alias = value.isEmpty || value.lowercased() == "none" ? nil : value
            case "proxyjump", "proxycommand": if !value.isEmpty, value.lowercased() != "none" { proxy = true }
            default: break
            }
        }
        var candidate = SSHImportCandidate(
            name: name, host: host, port: port, user: user, identityFile: chooseIdentity(identities, home: home, exists: identityExists),
            hostKeyAlias: alias, knownHostsFiles: knownHosts
        )
        if proxy {
            candidate.unsupportedReason = "ProxyJump ya da ProxyCommand kullanıyor; desteklenmiyor."
        } else if SSHServerValidator.hostIssue(host) != nil {
            candidate.unsupportedReason = "Adresi desteklenmiyor."
        } else if SSHServerValidator.usernameIssue(user) != nil {
            candidate.unsupportedReason = "Kullanıcı adı desteklenmiyor."
        } else if SSHServerValidator.portIssue(port) != nil {
            candidate.unsupportedReason = "Port geçersiz."
        }
        return candidate
    }

    /// `~` ve `%d` açılır; başka belirteç içeren yol atlanır (nil). Göreli yol atlanır.
    static func expand(_ value: String, home: String) -> String? {
        var text = value
        if text == "~" { text = home } else if text.hasPrefix("~/") { text = home + text.dropFirst() }
        text = text.replacingOccurrences(of: "%d", with: home)
        guard !text.contains("%"), text.hasPrefix("/") else { return nil }
        return text
    }

    /// Var olan ilk dosya; yoksa varsayılan anahtarlardan var olan ilki.
    public static func chooseIdentity(_ listed: [String], home: String, exists: (String) -> Bool) -> String? {
        if let found = listed.first(where: exists) { return found }
        return ["id_ed25519", "id_ecdsa", "id_rsa"].map { home + "/.ssh/" + $0 }.first(where: exists)
    }
}

// MARK: Ad önerisi

public enum SSHImportAlias {
    /// `gg-<ad>`; kural ihlalinde karakterler düzeltilir, `taken` (küçük harf) ile çakışırsa `-2`, `-3`...
    public static func suggest(for name: String, taken: Set<String>) -> String {
        var body = ""
        for scalar in name.unicodeScalars {
            if scalar.isASCII, CharacterSet.alphanumerics.contains(scalar) || "._-".unicodeScalars.contains(scalar) {
                body.unicodeScalars.append(scalar)
            } else {
                body += "-"
            }
        }
        body = body.replacingOccurrences(of: "..", with: ".-")
        var base = "gg-" + body
        if base.utf8.count > 56 { base = String(base.prefix(56)) }
        var candidate = base
        var counter = 2
        while taken.contains(candidate.lowercased()) || SSHServerValidator.aliasIssue(candidate) != nil {
            candidate = base + "-\(counter)"
            counter += 1
            if counter > 999 { break }
        }
        return candidate
    }

    /// Zaten eklenmiş mi: aynı adres, port ve kullanıcı.
    public static func isAdded(_ candidate: SSHImportCandidate, among servers: [SSHServer]) -> Bool {
        servers.contains {
            $0.host.lowercased() == candidate.host.lowercased() && $0.port == candidate.port && $0.username == candidate.user
        }
    }
}

// MARK: known_hosts kararı

/// `ssh-keygen -F` çıktısındaki bir known_hosts satırı.
public struct SSHKnownHostsEntry: Equatable, Sendable {
    public enum Marker: Equatable, Sendable { case none, revoked, certAuthority }
    public var marker: Marker
    /// "tür base64"
    public var key: String

    public init(marker: Marker, key: String) {
        self.marker = marker
        self.key = key
    }
}

public enum SSHKnownHostsVerdict: Equatable, Sendable {
    /// Aynı türde tam eşleşme: yalnız eşleşen anahtarlar kaydedilir.
    case matches([SSHHostKey])
    /// known_hosts'ta bu sunucu için satır yok.
    case unknown
    /// Kayıt var ama sunucunun gösterdiğiyle uyuşmuyor.
    case mismatch(known: [String])
    /// Sunucunun gösterdiği anahtar `@revoked` işaretli.
    case revoked
}

public enum SSHKnownHosts {
    /// known_hosts'ta aranacak ad: port 22 dışında `[ad]:port`. `HostKeyAlias` varsa ad yerine o.
    public static func lookupName(host: String, port: Int, alias: String?) -> String {
        let name = alias ?? host
        return port == 22 ? name : "[\(name)]:\(port)"
    }

    /// `ssh-keygen -F <ad> -f <dosya>` çıktısı: "# Host ... found: line N" yorumları atlanır; satırlar
    /// "[@işaret] ad(lar) tür base64 [yorum]" biçimindedir (karma adlar dahil).
    public static func parseFound(_ output: String) -> [SSHKnownHostsEntry] {
        var result: [SSHKnownHostsEntry] = []
        for raw in output.split(whereSeparator: \.isNewline) {
            var fields = raw.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard !fields.isEmpty, !fields[0].hasPrefix("#") else { continue }
            var marker = SSHKnownHostsEntry.Marker.none
            if fields[0] == "@revoked" { marker = .revoked; fields.removeFirst() }
            else if fields[0] == "@cert-authority" { marker = .certAuthority; fields.removeFirst() }
            else if fields[0].hasPrefix("@") { continue }
            guard fields.count >= 3, let key = SSHHostKeyFormat.normalize(fields[1] + " " + fields[2]) else { continue }
            result.append(SSHKnownHostsEntry(marker: marker, key: key))
        }
        return result
    }

    public static func decide(scanned: [SSHHostKey], known: [SSHKnownHostsEntry]) -> SSHKnownHostsVerdict {
        let scannedLines = scanned.compactMap { SSHHostKeyFormat.normalize($0.line) }
        if known.contains(where: { $0.marker == .revoked && scannedLines.contains($0.key) }) { return .revoked }
        let plain = known.filter { $0.marker == .none }.map(\.key)
        guard !plain.isEmpty else { return .unknown }
        let plainSet = Set(plain)
        var matched: [SSHHostKey] = []
        for key in scanned {
            guard let line = SSHHostKeyFormat.normalize(key.line) else { continue }
            if plainSet.contains(line) { matched.append(key) }
        }
        // Sunucunun gösterdiği bir türde kayıtlı anahtar var ama farklıysa uyuşmaz: kısmi eşleşme güven vermez.
        let scannedTypes = Set(scanned.map(\.type))
        let conflicting = scanned.contains { key in
            guard let line = SSHHostKeyFormat.normalize(key.line) else { return false }
            return plain.contains { SSHHostKeyFormat.type($0) == key.type } && !plainSet.contains(line)
        }
        if matched.isEmpty || conflicting || scannedTypes.isEmpty { return .mismatch(known: plain) }
        return .matches(matched)
    }
}

/// Bir satırın parmak izi durumu (arayüz tek bir değer görür).
public enum SSHImportKeyState: Equatable, Sendable {
    case notChecked
    case scanning
    /// known_hosts ile aynı: onay gerekmez.
    case verified([SSHHostKey])
    /// known_hosts'ta yok: kullanıcının elle onayı gerekir.
    case needsApproval([SSHHostKey])
    case approved([SSHHostKey])
    case mismatch(known: [SSHHostKeyDisplay], scanned: [SSHHostKeyDisplay])
    case revoked
    case failed(String)

    public init(_ inspection: SSHHostKeyInspection) {
        switch inspection.verdict {
        case .matches(let keys): self = .verified(keys)
        case .unknown: self = .needsApproval(inspection.scanned)
        case .mismatch(let known):
            self = .mismatch(known: SSHHostKeyComparison.display(stored: known), scanned: SSHHostKeyComparison.display(scanned: inspection.scanned))
        case .revoked: self = .revoked
        }
    }

    /// Kaydedilecek anahtarlar; kaydedilemezse nil.
    public var savableKeys: [SSHHostKey]? {
        switch self {
        case .verified(let keys), .approved(let keys): return keys
        default: return nil
        }
    }
}

// MARK: Sunucu adı çakışması

extension SSHServerValidator {
    /// Elle girilen kısa ad `~/.ssh/config`teki bir Host adıyla aynıysa uyarı (engellemez). Büyük/küçük harf gözetilmez.
    public static func configShadowWarning(alias: String, configHosts: Set<String>) -> String? {
        let name = alias.trimmingCharacters(in: .whitespaces).lowercased()
        guard !name.isEmpty, configHosts.contains(where: { $0.lowercased() == name }) else { return nil }
        return "Bu ad ssh ayarınızda var; GateGlance açıkken onun yerine geçer."
    }
}

// MARK: Anahtar dosyası

extension SSHKeyFile {
    /// OpenSSH biçimli anahtar parolayla korunuyor mu (şifre adı "none" değil). Başka biçimlerde false.
    public static func isPassphraseProtected(_ data: Data) -> Bool {
        let text = String(decoding: data, as: UTF8.self)
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let begin = lines.firstIndex(of: "-----BEGIN OPENSSH PRIVATE KEY-----"),
              let end = lines[(begin + 1)...].firstIndex(of: "-----END OPENSSH PRIVATE KEY-----") else { return false }
        let body = lines[(begin + 1)..<end].joined()
        let prefix = String(body.prefix(min(body.count, 4096) / 4 * 4))
        guard let raw = Data(base64Encoded: prefix) else { return false }
        var reader = OpenSSHHeader.Reader(bytes: [UInt8](raw))
        guard let magic = reader.take(15), magic == Array("openssh-key-v1\u{0}".utf8), let cipher = reader.string() else { return false }
        return String(decoding: cipher, as: UTF8.self) != "none"
    }
}

// MARK: Deneme sonucu

/// "Bağlantıyı dene" sonucunun tek satırı.
public enum SSHTryResult: Equatable, Sendable {
    case working
    /// Şifreli sunucu: ulaşıldı (anahtar eşleşti ya da kayıtlı anahtar yok).
    case reachable
    case failed(String)

    public var text: String {
        switch self {
        case .working: return "Çalışıyor"
        case .reachable: return "Ulaşılıyor; şifre terminalde sorulacak"
        case .failed(let reason): return reason
        }
    }

    public var isSuccess: Bool { if case .failed = self { return false } else { return true } }

    /// Şifresiz sunucu: ana bağlantının sonucu.
    public init(state: SSHSessionState) {
        switch state {
        case .open: self = .working
        case .failed(let failure): self = .failed(failure.message)
        case .opening, .closed: self = .failed("Bağlantı açılamadı.")
        }
    }

    /// Şifreli sunucu: tarama sonucu ve kayıtlı anahtarlar (boşsa yalnız ulaşılabilirlik denenir).
    public init(scan: Result<[SSHHostKey], Error>, stored: [String]) {
        switch scan {
        case .failure(let error):
            self = .failed(SSHPresentation.failureText(error, action: .scanHostKey))
        case .success(let keys):
            if !stored.isEmpty, case .same = SSHHostKeyComparison.compare(stored: stored, scanned: keys) {
                self = .reachable
            } else if !stored.isEmpty {
                self = .failed(SSHSessionFailure.hostKeyChanged.message)
            } else {
                self = .reachable
            }
        }
    }
}
