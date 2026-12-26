import CryptoKit
import Foundation

/// Sunucu listesi, sunucu penceresi ve ayarlardaki metinler ile görünüm kuralları. Arayüzden bağımsızdır.
public enum SSHPresentation {
    // MARK: Kip

    public static func modeLabel(_ mode: SSHMode) -> String {
        switch mode {
        case .prompt: return "Şifreli"
        case .passwordless: return "Şifresiz"
        }
    }

    public static func modeSentence(_ mode: SSHMode) -> String {
        switch mode {
        case .prompt: return "Terminal her girişte şifreyi sorar"
        case .passwordless: return "Bu Mac'teki her program şifre sormadan bağlanabilir"
        }
    }

    /// Pencere açıkken kayıtlı kip başka yerden (menü) değiştiyse formun yeni hâli ve kullanıcıya gösterilecek ileti.
    public struct ModeRefresh: Equatable, Sendable {
        public let mode: SSHMode
        public let notice: String
    }

    /// Kaydetmeden önce: kullanıcı kipe dokunmadıysa (`edited == opened`) ve kayıtlı kip pencere açıldığından beri
    /// değiştiyse form kayıtlı kipe çekilir; kayıt yapılmaz, kullanıcı yeni hâli görüp yeniden kaydeder. Böylece pencere
    /// eski kipi geri yazmaz. Kullanıcı kipi kendisi değiştirdiyse seçimi geçerlidir; yeni ya da silinmiş kayıtta nil.
    public static func modeRefresh(opened: SSHMode, stored: SSHMode?, edited: SSHMode) -> ModeRefresh? {
        guard let stored, stored != opened, edited == opened else { return nil }
        return ModeRefresh(
            mode: stored,
            notice: "Bu sunucunun kipi pencere açıkken \(modeLabel(stored)) olarak değiştirildi. Form güncellendi; kontrol edip yeniden kaydedin."
        )
    }

    /// Kısa ad kuralı doğrulayıcıdadır; burada yalnız örnek komutun düzgün görünmesi için kaba bir denetim vardır.
    public static func exampleCommand(alias: String) -> String {
        let trimmed = alias.trimmingCharacters(in: .whitespaces)
        let safe = !trimmed.isEmpty && trimmed.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || "._-".unicodeScalars.contains(scalar))
        }
        return "ssh " + (safe ? trimmed : "kısa-ad")
    }

    // MARK: Satır durumu

    public enum Tone: Equatable, Sendable {
        case neutral, good, warning, danger
    }

    /// Sunucunun girmek için gereken VPN bakımından durumu.
    public enum VPNNeed: Equatable, Sendable {
        /// Profil seçilmemiş.
        case none
        case satisfied
        case missing
    }

    /// Sunucunun seçili VPN profili silinmişse (kimlik `available` içinde yoksa) seçim yok sayılır: "Yok".
    public static func resolvedVPN(_ id: UUID?, available: [UUID]) -> UUID? {
        guard let id, available.contains(id) else { return nil }
        return id
    }

    /// Var olmayan profil için "VPN kapalı" denmez; yalnız var olan ve açık olmayan profil eksik sayılır.
    public static func vpnNeed(required: UUID?, available: [UUID], active: UUID?, activeIsOn: Bool) -> VPNNeed {
        guard let required = resolvedVPN(required, available: available) else { return .none }
        return active == required && activeIsOn ? .satisfied : .missing
    }

    public struct RowStatus: Equatable, Sendable {
        public var text: String
        public var tone: Tone
        /// Araç ipucu ve VoiceOver için tam cümle.
        public var help: String?

        public init(text: String, tone: Tone = .neutral, help: String? = nil) {
            self.text = text
            self.tone = tone
            self.help = help
        }
    }

    /// Panel satırının alt satırı. Tek bir durum seçilir; en önemlisi önce gelir.
    public static func rowStatus(
        entry: SSHServerEntry, session: SSHSessionState?, vpn: VPNNeed = .none, bypassWarning: Bool = false
    ) -> RowStatus {
        let server = entry.server
        guard server.accessEnabled else {
            return RowStatus(text: "Erişim kapalı", help: "Bu sunucuya terminalden bağlanılamaz.")
        }
        switch server.mode {
        case .prompt:
            if bypassWarning {
                return RowStatus(
                    text: "Şifreli · Anahtarla atlanabilir", tone: .warning,
                    help: "Bu adrese giren bir anahtar dosyası bulundu; terminal şifre sormadan girebilir."
                )
            }
            if vpn == .missing { return RowStatus(text: "Şifreli · VPN kapalı", help: vpnHelp) }
            return RowStatus(text: "Şifreli")
        case .passwordless:
            if server.hostKeys.isEmpty {
                return RowStatus(text: "Şifresiz · Anahtar onaysız", tone: .warning, help: SSHSessionFailure.hostKeyMissing.message)
            }
            if !entry.canLogIn {
                return RowStatus(text: "Şifresiz · Giriş bilgisi yok", tone: .warning, help: SSHServiceError.secretMissing.message)
            }
            switch session ?? .closed {
            case .open:
                return RowStatus(text: connectedText, tone: .good)
            case .opening:
                return RowStatus(text: "Şifresiz · Bağlanıyor…")
            case .failed(let failure):
                if failure == .unreachable, vpn == .missing { return RowStatus(text: "Şifresiz · VPN kapalı", help: vpnHelp) }
                return RowStatus(
                    text: "Şifresiz · " + shortFailure(failure),
                    tone: failure == .hostKeyChanged ? .danger : .warning, help: failure.message
                )
            case .closed:
                if vpn == .missing { return RowStatus(text: "Şifresiz · VPN kapalı", help: vpnHelp) }
                return RowStatus(text: readyText)
            }
        }
    }

    /// Şifresiz, giriş bilgisi tamam, bağlantı henüz yok: sorun yok, ilk girişte bağlanır.
    private static let readyText = "Hazır"
    private static let connectedText = "Şifresiz · Bağlı"
    /// Şifreli sunucunun ana sayfadaki satırı (başka söylenecek durum yokken).
    public static let promptHomeSentence = "Terminalde girerken şifre sorar"

    /// Ana sayfadaki sunucu satırının durum metni. Satırın (`rowStatus`) durumuna kullanım bilgisini ekler; mod öneki
    /// ("Şifresiz · ") yazılmaz. Kullanım ölçülemediyse (`usage` nil ya da oturum sayısı nil) sayı uydurulmaz.
    /// `lastEntry`: bu sunucuya en son girilen an; yalnız "Hazır" satırında kullanılır.
    public static func homeStatus(
        entry: SSHServerEntry, session: SSHSessionState?, vpn: VPNNeed = .none, bypassWarning: Bool = false,
        usage: ServerUsage? = nil, lastEntry: Date? = nil, now: Date = Date(), calendar: Calendar = .current
    ) -> String {
        let server = entry.server
        guard server.accessEnabled else { return "Kapalı" }
        let row = rowStatus(entry: entry, session: session, vpn: vpn, bypassWarning: bypassWarning)
        switch server.mode {
        case .prompt:
            return row.text == modeLabel(.prompt) ? promptHomeSentence : withoutModePrefix(row.text, mode: .prompt)
        case .passwordless:
            switch row.text {
            case connectedText:
                guard let sessions = usage?.sessions else { return "Bağlı" }
                return sessions >= 1 ? "Kullanılıyor · \(sessions) oturum" : "Bağlı · boşta"
            case readyText:
                guard let lastEntry else { return readyText }
                return "\(readyText) · son giriş " + ClockText.short(lastEntry, now: now, calendar: calendar)
            default:
                return withoutModePrefix(row.text, mode: .passwordless)
            }
        }
    }

    /// Ana sayfada sunucunun sağında yazan programlar: en çok ikisi, fazlası "+N". Boşsa nil.
    public static func homePrograms(_ usage: ServerUsage?) -> String? {
        guard let programs = usage?.programs, !programs.isEmpty else { return nil }
        let shown = programs.prefix(2).joined(separator: ", ")
        return programs.count > 2 ? shown + " +\(programs.count - 2)" : shown
    }

    private static func withoutModePrefix(_ text: String, mode: SSHMode) -> String {
        let prefix = modeLabel(mode) + " · "
        return text.hasPrefix(prefix) ? String(text.dropFirst(prefix.count)) : text
    }

    private static let vpnHelp = "Bu sunucuya girmek için seçilen VPN açık değil."

    public static func shortFailure(_ failure: SSHSessionFailure) -> String {
        switch failure {
        case .unreachable: return "Ulaşılamadı"
        case .wrongCredentials: return "Giriş reddedildi"
        case .hostKeyChanged: return "Anahtar değişti"
        case .hostKeyMissing: return "Anahtar onaysız"
        case .serverRefused: return "Sunucu kapattı"
        case .other: return "Hata"
        }
    }

    // MARK: Şifresiz için ön koşul

    /// Şifresiz kipe geçmeden önce eksik olan şey; yoksa nil. Hizmet de aynı kuralı denetler, bu yalnız hızlı ve açık bir ileti içindir.
    public static func passwordlessBlocker(_ entry: SSHServerEntry) -> String? {
        if !entry.canLogIn { return "Şifresiz için önce şifre ya da özel anahtar kaydedin." }
        if entry.server.hostKeys.isEmpty { return "Şifresiz için önce sunucu anahtarını onaylayın." }
        return nil
    }

    // MARK: Hata metinleri

    public enum Action: Sendable {
        case load, start, save, delete, setMode, setAccess, scanHostKey, installConnector, removeConnector
    }

    /// Kısa Türkçe hata metni. Türe göre ayrılır; ham hata metni ya da sır içermez.
    public static func failureText(_ error: Error, action: Action) -> String {
        if let service = error as? SSHServiceError {
            switch service {
            case .authorizationRequired: return "Sistem onayı alınamadı; değişiklik yapılmadı."
            case .helperUnavailable:
                return action == .load ? "Sunucular okunamadı. Yardımcıya ulaşılamadı." : "Yardımcıya ulaşılamadı."
            default: return service.message
            }
        }
        switch action {
        case .load: return "Sunucular okunamadı."
        case .start: return "Terminal bağlantı hizmeti başlatılamadı."
        case .save: return "Sunucu kaydedilemedi."
        case .delete: return "Sunucu silinemedi."
        case .setMode: return "Kip değiştirilemedi."
        case .setAccess: return "Erişim değiştirilemedi."
        case .scanHostKey: return "Sunucunun anahtarı alınamadı. Adresi, portu ve VPN'i kontrol edin."
        case .installConnector: return "Bağlantı kurulamadı. ~/.ssh/config dosyası yazılabilir mi?"
        case .removeConnector: return "Bağlantı kaldırılamadı. ~/.ssh/config dosyası yazılabilir mi?"
        }
    }

    // MARK: Terminal bağlantısı (ayarlar)

    public struct ConnectorText: Equatable, Sendable {
        public var title: String
        public var detail: String
        public var tone: Tone
    }

    public static func connectorText(_ status: SSHConnectorStatus?) -> ConnectorText {
        switch status {
        case nil:
            return ConnectorText(title: "Denetleniyor…", detail: "", tone: .neutral)
        case .notInstalled?:
            return ConnectorText(
                title: "Kurulu değil",
                detail: "Kurulmadan terminalde kısa adlar çalışmaz. Kurunca \(exampleCommand(alias: "sunucu1")) yazmak yeter.",
                tone: .warning
            )
        case .installed?:
            return ConnectorText(title: "Kurulu", detail: "Terminalde kayıtlı kısa adlarla bağlanabilirsiniz.", tone: .good)
        case .damaged?:
            return ConnectorText(
                title: "Bozuk",
                detail: "GateGlance satırları değiştirilmiş, eksik ya da eski bir uygulama yolunu gösteriyor. Yeniden kurun ya da kaldırın.",
                tone: .warning
            )
        case .notAtStart?:
            return ConnectorText(
                title: "Yerinde değil",
                detail: "GateGlance satırları dosyanın başında değil; kullanıcı ayarları onları ezebilir. Kaldır ile silip yeniden kurun.",
                tone: .warning
            )
        case .unreadable?:
            return ConnectorText(
                title: "Okunamadı",
                detail: "~/.ssh/config dosyası okunamadı. Dosyanın izinlerini kontrol edin.",
                tone: .warning
            )
        case .unsupported(let reason)?:
            return ConnectorText(title: "Kurulamaz", detail: reason, tone: .warning)
        }
    }

    public static let installConfirmation =
        "~/.ssh/config dosyasının başına birkaç satır eklenir. Önce dosyanın yedeği alınır. Kayıtlı olmayan adlar etkilenmez."
    public static let removeConfirmation =
        "Yalnız GateGlance'in eklediği satırlar silinir. Dosyanın geri kalanına dokunulmaz."

    // MARK: Yardımcı sürümü

    /// Yardımcı kurulu ama bağlantı kurulamadığında kartta yazan açıklama. Reddedilen bağlantı ile çalışmayan yardımcı
    /// uygulamadan ayırt edilemez; iki olasılık da söylenir.
    public static let helperUnreachableDetail =
        "Yardımcı çalışmıyor olabilir ya da uygulamanın bu sürümü henüz onaylanmadı."
}

// MARK: Sunucu anahtarı

public enum SSHHostKeyFormat {
    /// "ssh-ed25519 AAAA... yorum" satırından "tür base64" çifti. Ad ve yorum atılır.
    public static func normalize(_ line: String) -> String? {
        let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
        // known_hosts satırı ("ad tür anahtar") da kabul edilir: türü "ssh-", "ecdsa-" ya da "sk-" ile başlayan alan bulunur.
        for index in parts.indices where index + 1 < parts.count {
            let type = parts[index]
            if type.hasPrefix("ssh-") || type.hasPrefix("ecdsa-") || type.hasPrefix("sk-") {
                return "\(type) \(parts[index + 1])"
            }
        }
        return nil
    }

    public static func type(_ line: String) -> String {
        normalize(line).map { String($0.prefix { $0 != " " }) } ?? "bilinmeyen"
    }

    /// OpenSSH'in gösterdiği "SHA256:..." izi: anahtar gövdesinin SHA-256 özeti, dolgusuz base64.
    public static func fingerprint(_ line: String) -> String? {
        guard let normalized = normalize(line), let encoded = normalized.split(separator: " ").last,
              let blob = Data(base64Encoded: String(encoded)), !blob.isEmpty else { return nil }
        let digest = Data(SHA256.hash(data: blob)).base64EncodedString()
        return "SHA256:" + digest.replacingOccurrences(of: "=", with: "")
    }
}

public struct SSHHostKeyDisplay: Equatable, Identifiable, Sendable {
    public var type: String
    public var fingerprint: String
    public var id: String { type + fingerprint }

    public init(type: String, fingerprint: String) {
        self.type = type
        self.fingerprint = fingerprint
    }
}

/// Alınan sunucu anahtarlarının kayıtlılarla karşılaştırılması.
public enum SSHHostKeyComparison: Equatable, Sendable {
    /// Kayıtlı anahtar yok: ilk onay.
    case firstTime(new: [SSHHostKeyDisplay])
    case same(keys: [SSHHostKeyDisplay])
    case changed(old: [SSHHostKeyDisplay], new: [SSHHostKeyDisplay])

    public static func display(stored lines: [String]) -> [SSHHostKeyDisplay] {
        lines.map { SSHHostKeyDisplay(type: SSHHostKeyFormat.type($0), fingerprint: SSHHostKeyFormat.fingerprint($0) ?? "okunamadı") }
    }

    public static func display(scanned keys: [SSHHostKey]) -> [SSHHostKeyDisplay] {
        keys.map { SSHHostKeyDisplay(type: $0.type, fingerprint: $0.fingerprint) }
    }

    /// Küme eşitliği: bir tür eksik ya da fazla ise de "değişti" sayılır; güven yalnız kullanıcı onayıyla verilir.
    public static func compare(stored: [String], scanned: [SSHHostKey]) -> SSHHostKeyComparison {
        let new = display(scanned: scanned)
        guard !stored.isEmpty else { return .firstTime(new: new) }
        let storedSet = Set(stored.compactMap(SSHHostKeyFormat.normalize))
        let scannedSet = Set(scanned.compactMap { SSHHostKeyFormat.normalize($0.line) })
        if storedSet == scannedSet { return .same(keys: new) }
        return .changed(old: display(stored: stored), new: new)
    }

    /// Kasaya yazılacak satırlar: ad ve yorum olmadan, tekrarsız, sıralı.
    public static func lines(from scanned: [SSHHostKey]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for key in scanned {
            guard let normalized = SSHHostKeyFormat.normalize(key.line), seen.insert(normalized).inserted else { continue }
            result.append(normalized)
        }
        return result
    }
}

// MARK: Özel anahtar dosyası

public enum SSHKeyFileCheck: Equatable, Sendable {
    case ok, publicKey, tooLarge, unsupported, notAKey

    public var message: String? {
        switch self {
        case .ok: return nil
        case .publicKey: return "Bu bir açık anahtar. Özel anahtar dosyasını seçin."
        case .tooLarge: return "Dosya çok büyük; özel anahtar dosyası olmayabilir."
        case .unsupported:
            return "Bu anahtar biçimi ya da türü desteklenmiyor (desteklenen: ed25519, ecdsa, rsa). Şifreli PEM anahtarını `ssh-keygen -p -f <dosya>` ile OpenSSH biçimine çevirip yeniden seçin."
        case .notAKey: return "Bu dosya özel anahtara benzemiyor."
        }
    }
}

public enum SSHKeyFile {
    public static let maxBytes = 64 * 1024
    /// OpenSSH anahtarının bcrypt tur sayısı sınırı (ssh-keygen varsayılanı 16). Bağlantıda anahtarı açan taraf da
    /// aynı sınırı kullanır; üstü kaydedilirken de bağlanırken de "desteklenmiyor" sayılır.
    public static let maxKDFRounds = 1024

    /// İçeriğe bakış: tür, şifreleme ve KDF başlıktan okunur (parola gerekmez). Başlıktan anlaşılan desteklenmeyen
    /// biçimler burada reddedilir; PEM gövdesindeki anahtar türü, parolanın doğruluğu ve bütünlük bağlanırken sınanır.
    public static func check(_ data: Data) -> SSHKeyFileCheck {
        if data.count > maxBytes { return .tooLarge }
        let head = String(decoding: data.prefix(64), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if head.hasPrefix("PuTTY-User-Key-File") || head.hasPrefix("---- BEGIN SSH2") { return .unsupported }
        if head.hasPrefix("ssh-") || head.hasPrefix("ecdsa-") || head.hasPrefix("sk-") { return .publicKey }
        let text = String(decoding: data, as: UTF8.self)
        if text.contains("PUBLIC KEY-----") && !text.contains("PRIVATE KEY-----") { return .publicKey }
        guard head.hasPrefix("-----BEGIN"), text.contains("PRIVATE KEY-----") else { return .notAKey }
        guard let label = pemLabel(text) else { return .notAKey }
        switch label {
        case "OPENSSH PRIVATE KEY":
            return OpenSSHHeader.check(text)
        case "RSA PRIVATE KEY", "EC PRIVATE KEY", "PRIVATE KEY":
            return text.contains("Proc-Type: 4,ENCRYPTED") ? .unsupported : .ok
        default:
            // ENCRYPTED PRIVATE KEY, DSA PRIVATE KEY ve tanınmayan türler.
            return .unsupported
        }
    }

    private static func pemLabel(_ text: String) -> String? {
        guard let line = text.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix("-----BEGIN ") }) else { return nil }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasSuffix("-----"), trimmed.count > 16 else { return nil }
        return String(trimmed.dropFirst(11).dropLast(5))
    }

    /// `openssh-key-v1` başlığı: şifre, KDF, tur, anahtar sayısı ve açık anahtar türü.
    enum OpenSSHHeader {
        static let supportedTypes: Set<String> = ["ssh-ed25519", "ssh-rsa", "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521"]
        static let supportedCiphers: Set<String> = [
            "none", "aes128-ctr", "aes192-ctr", "aes256-ctr", "aes128-cbc", "aes192-cbc", "aes256-cbc",
            "aes128-gcm@openssh.com", "aes256-gcm@openssh.com",
        ]

        static func check(_ text: String) -> SSHKeyFileCheck {
            let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            guard let begin = lines.firstIndex(of: "-----BEGIN OPENSSH PRIVATE KEY-----"),
                  let end = lines[(begin + 1)...].firstIndex(of: "-----END OPENSSH PRIVATE KEY-----") else { return .notAKey }
            // Başlık ilk birkaç yüz baytta; yalnız o kısım çözülür.
            let body = lines[(begin + 1)..<end].joined()
            let prefix = String(body.prefix(min(body.count, 24 * 1024) / 4 * 4))
            guard let data = Data(base64Encoded: prefix) else { return .notAKey }
            var reader = Reader(bytes: [UInt8](data))
            guard let magic = reader.take(15), magic == Array("openssh-key-v1\u{0}".utf8),
                  let cipher = reader.string(), let kdf = reader.string(), let options = reader.string(),
                  let count = reader.u32(), let publicKey = reader.string() else { return .notAKey }
            var publicReader = Reader(bytes: publicKey)
            guard let typeBytes = publicReader.string() else { return .notAKey }
            let type = String(decoding: typeBytes, as: UTF8.self)
            guard count == 1, supportedTypes.contains(type) else { return count == 0 ? .notAKey : .unsupported }
            let cipherName = String(decoding: cipher, as: UTF8.self)
            guard supportedCiphers.contains(cipherName) else { return .unsupported }
            let kdfName = String(decoding: kdf, as: UTF8.self)
            if cipherName == "none" { return kdfName == "none" ? .ok : .notAKey }
            // Şifreli ama KDF'siz kabuk bozuktur (bağlanırken de öyle sayılır); başka KDF desteklenmiyor.
            guard kdfName == "bcrypt" else { return kdfName == "none" ? .notAKey : .unsupported }
            var optionReader = Reader(bytes: options)
            guard let salt = optionReader.string(), !salt.isEmpty, let rounds = optionReader.u32(), rounds >= 1 else { return .notAKey }
            return rounds <= UInt32(maxKDFRounds) ? .ok : .unsupported
        }

        struct Reader {
            let bytes: [UInt8]
            var offset = 0

            mutating func take(_ count: Int) -> [UInt8]? {
                guard count >= 0, count <= bytes.count - offset else { return nil }
                defer { offset += count }
                return Array(bytes[offset..<(offset + count)])
            }

            mutating func u32() -> UInt32? {
                guard let raw = take(4) else { return nil }
                return raw.reduce(0) { $0 << 8 | UInt32($1) }
            }

            mutating func string() -> [UInt8]? {
                guard let length = u32(), length <= 16 * 1024 else { return nil }
                return take(Int(length))
            }
        }
    }
}

// MARK: Sunucu penceresi: sırların kaydı

public enum SSHAuthKind: Sendable, CaseIterable {
    case password, privateKey
}

/// Pencerede girilenlerden `SSHCredentialChanges` üretir. Tek bir giriş türü tutulur: yeni bir şifre kaydedilince
/// kayıtlı özel anahtar ve parolası, yeni anahtar kaydedilince kayıtlı şifre kaldırılır; eski anahtarın parolası yeni anahtara geçmez.
public enum SSHCredentialPlanner {
    public struct Stored: Sendable {
        public var password: Bool
        public var privateKey: Bool
        public var passphrase: Bool

        public init(password: Bool, privateKey: Bool, passphrase: Bool) {
            self.password = password
            self.privateKey = privateKey
            self.passphrase = passphrase
        }
    }

    public struct Input: Sendable {
        public var kind: SSHAuthKind
        public var password: Secret?
        public var privateKey: Secret?
        public var passphrase: Secret?
        public var removePassword = false
        public var removePrivateKey = false
        public var removePassphrase = false
        public var stored: Stored

        public init(kind: SSHAuthKind, stored: Stored, password: Secret? = nil, privateKey: Secret? = nil, passphrase: Secret? = nil) {
            self.kind = kind
            self.stored = stored
            self.password = password
            self.privateKey = privateKey
            self.passphrase = passphrase
        }
    }

    public static func plan(_ input: Input) -> SSHCredentialChanges {
        let stored = input.stored
        func dropIfStored(_ has: Bool) -> SecretChange { has ? .remove : .keep }

        if input.kind == .password, let password = input.password, !password.isEmpty {
            return SSHCredentialChanges(
                password: .set(password), privateKey: dropIfStored(stored.privateKey), passphrase: dropIfStored(stored.passphrase)
            )
        }
        if input.kind == .privateKey, let key = input.privateKey, !key.isEmpty {
            let passphrase: SecretChange
            if let typed = input.passphrase, !typed.isEmpty {
                passphrase = .set(typed)
            } else {
                passphrase = dropIfStored(stored.passphrase)
            }
            return SSHCredentialChanges(password: dropIfStored(stored.password), privateKey: .set(key), passphrase: passphrase)
        }

        let password: SecretChange = input.removePassword && stored.password ? .remove : .keep
        let key: SecretChange = input.removePrivateKey && stored.privateKey ? .remove : .keep
        let passphrase: SecretChange
        if key.isRemove {
            passphrase = dropIfStored(stored.passphrase)
        } else if input.kind == .privateKey, let typed = input.passphrase, !typed.isEmpty {
            passphrase = .set(typed)
        } else if input.removePassphrase && stored.passphrase {
            passphrase = .remove
        } else {
            passphrase = .keep
        }
        return SSHCredentialChanges(password: password, privateKey: key, passphrase: passphrase)
    }

    /// Kayıttan sonra kayıtlı sır kalacak mı (sistem onayı kuralı için).
    public static func keepsSecret(stored: Stored, changes: SSHCredentialChanges) -> Bool {
        func present(_ has: Bool, _ change: SecretChange) -> Bool {
            switch change {
            case .keep: return has
            case .set: return true
            case .remove: return false
            }
        }
        return present(stored.password, changes.password) || present(stored.privateKey, changes.privateKey)
            || present(stored.passphrase, changes.passphrase)
    }

    /// Kayıttan sonra girişe yetecek sır var mı.
    public static func canLogIn(stored: Stored, changes: SSHCredentialChanges) -> Bool {
        func present(_ has: Bool, _ change: SecretChange) -> Bool {
            switch change {
            case .keep: return has
            case .set: return true
            case .remove: return false
            }
        }
        return present(stored.password, changes.password) || present(stored.privateKey, changes.privateKey)
    }
}

extension SecretChange {
    var isRemove: Bool {
        if case .remove = self { return true }
        return false
    }
}

// MARK: Sunucu penceresi: form

/// Penceredeki metin alanları. Doğrulamanın tamamı hizmettedir; burada yalnız `SSHServer` kurmak için gereken ayrıştırma ve
/// kayıttan önce bilinen eksikler vardır.
public struct SSHFormDraft: Equatable, Sendable {
    public var alias = ""
    public var host = ""
    public var port = "22"
    public var username = ""

    public init(alias: String = "", host: String = "", port: String = "22", username: String = "") {
        self.alias = alias
        self.host = host
        self.port = port
        self.username = username
    }

    public init(server: SSHServer) {
        self.init(alias: server.alias, host: server.host, port: String(server.port), username: server.username)
    }

    /// Boşluk dışında bir değişiklik yapmaz; geçersiz karakterleri hizmet reddeder.
    public static func parsePort(_ text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.allSatisfy(\.isASCII), trimmed.allSatisfy(\.isNumber),
              let value = Int(trimmed), (1...65535).contains(value) else { return nil }
        return value
    }

    public static let portMessage = "Port 1 ile 65535 arasında bir sayı olmalı."
}

/// Kayıttan önce bilinen eksikler; hizmet de aynılarını (ve fazlasını) denetler.
public enum SSHFormChecks {
    public static func errors(
        mode: SSHMode, hasHostKeys: Bool, canLogIn: Bool, authKind: SSHAuthKind, portValid: Bool
    ) -> [SSHField: String] {
        var result: [SSHField: String] = [:]
        if !portValid { result[.port] = SSHFormDraft.portMessage }
        if mode == .passwordless {
            if !canLogIn { result[authKind == .privateKey ? .privateKey : .password] = SSHServiceError.secretMissing.message }
            if !hasHostKeys { result[.hostKeys] = "Şifresiz kip için sunucu anahtarını onaylayın." }
        }
        return result
    }
}
