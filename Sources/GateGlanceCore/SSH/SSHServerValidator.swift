import Darwin
import Foundation

/// SSH sunucu kaydının girdi kuralları. Yardımcı, sahte hizmet ve arayüz aynı kuralı kullanır.
/// Değerler `ssh_config` ayar dosyasına ve askpass yanıtına yazılacağı için dar bir kümeyle sınırlıdır.
public enum SSHServerValidator {
    public static let maxAliasBytes = 64
    public static let maxHostLength = ProfileValidator.maxHostLength
    public static let maxUsernameBytes = 64
    public static let maxHostKeys = 16
    public static let maxHostKeyLineLength = 8192
    public static let maxPrivateKeyBytes = 64 * 1024
    /// OpenSSH `readpass.c` `ssh_askpass()`: yanıt `char buf[1024]` içine en çok `sizeof(buf) - 1` = 1023 bayt
    /// okunur, fazlası sessizce kesilir. Askpass şifreden sonra satır sonu yazdığı için şifre en çok 1022 bayttır.
    public static let maxPasswordBytes = 1022
    /// Anahtar parolası askpass'a gitmez, anahtar uygulamada açılır; sınır şifreyle aynı tutulur.
    public static let maxPassphraseBytes = 1022
    /// Kısa ad olarak kullanılamayan adlar (harf farkı gözetmeden karşılaştırılır).
    public static let reservedAliases: Set<String> = ["localhost"]

    /// Desteklenen sunucu anahtarı türleri (OpenSSH 10 istemcisinin kabul ettikleri; DSA yok).
    public static let hostKeyTypes: Set<String> = [
        "ssh-ed25519", "ssh-rsa", "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521",
    ]

    // MARK: Bütün kayıt

    /// Sırsız alanların hataları; boşsa kayıt geçerlidir.
    public static func validate(_ server: SSHServer) -> [SSHField: String] {
        var errors: [SSHField: String] = [:]
        if let issue = aliasIssue(server.alias) { errors[.alias] = issue }
        if let issue = hostIssue(server.host) { errors[.host] = issue }
        if let issue = portIssue(server.port) { errors[.port] = issue }
        if let issue = usernameIssue(server.username) { errors[.username] = issue }
        if let issue = hostKeysIssue(server.hostKeys) { errors[.hostKeys] = issue }
        return errors
    }

    /// Yeni verilen sırların hataları (`.keep` ve `.remove` denetlenmez).
    public static func validate(_ changes: SSHCredentialChanges) -> [SSHField: String] {
        var errors: [SSHField: String] = [:]
        if case .set(let secret) = changes.password, let issue = passwordIssue(secret) { errors[.password] = issue }
        if case .set(let secret) = changes.privateKey, let issue = privateKeyIssue(secret) { errors[.privateKey] = issue }
        if case .set(let secret) = changes.passphrase, let issue = passphraseIssue(secret) { errors[.passphrase] = issue }
        return errors
    }

    // MARK: Alanlar

    /// `[A-Za-z0-9_][A-Za-z0-9._-]*`, en çok 64 bayt, `..` yok, ayrılmış ad değil.
    public static func aliasIssue(_ value: String) -> String? {
        let bytes = Array(value.utf8)
        if bytes.isEmpty { return "Kısa ad boş olamaz." }
        if bytes.count > maxAliasBytes { return "Kısa ad en fazla \(maxAliasBytes) karakter olabilir." }
        guard isLetterOrDigit(bytes[0]) || bytes[0] == UInt8(ascii: "_") else {
            return "Kısa ad harf, rakam ya da alt çizgiyle başlamalı."
        }
        let allowed = bytes.allSatisfy { isLetterOrDigit($0) || $0 == UInt8(ascii: "_") || $0 == UInt8(ascii: ".") || $0 == UInt8(ascii: "-") }
        guard allowed else { return "Kısa adda yalnız harf, rakam, nokta, tire ve alt çizgi olabilir." }
        if value.contains("..") { return "Kısa adda “..” olamaz." }
        if reservedAliases.contains(value.lowercased()) { return "“\(value)” kısa ad olarak kullanılamaz." }
        return nil
    }

    /// Ad, IPv4 ya da IPv6. `-` ile başlamaz; boşluk, denetim karakteri, `%` ve tırnak içermez.
    public static func hostIssue(_ value: String) -> String? {
        if value.isEmpty { return "Adres boş olamaz." }
        if value.hasPrefix("-") { return "Adres “-” ile başlayamaz." }
        let scalars = value.unicodeScalars
        if scalars.contains(where: { $0.properties.isWhitespace || $0.value < 0x20 || $0.value == 0x7F || $0 == "%" || $0 == "\"" || $0 == "'" || $0 == "`" }) {
            return "Adreste boşluk, denetim karakteri, “%” ya da tırnak olamaz."
        }
        if scalars.count > maxHostLength { return "Adres en fazla \(maxHostLength) karakter olabilir." }
        if value.contains(":") {
            let hexOrSeparator = scalars.allSatisfy { isHex($0) || $0 == ":" || $0 == "." }
            guard hexOrSeparator, isValidIPv6(value) else { return "Geçersiz IPv6 adresi." }
            return nil
        }
        if case .failure(let error) = ProfileValidator.validateHost(value) { return error.message }
        return nil
    }

    public static func portIssue(_ value: Int) -> String? {
        (1...65535).contains(value) ? nil : "Port 1 ile 65535 arasında olmalı."
    }

    /// Harf, rakam, nokta, tire, alt çizgi ve `@`; `-` ile başlamaz. `ssh_config` içinde tırnak, `%`, `$`, `#`
    /// ve ters bölü anlam taşır; hiçbiri bu kümede yok.
    public static func usernameIssue(_ value: String) -> String? {
        let bytes = Array(value.utf8)
        if bytes.isEmpty { return "Kullanıcı adı boş olamaz." }
        if bytes.count > maxUsernameBytes { return "Kullanıcı adı en fazla \(maxUsernameBytes) karakter olabilir." }
        if bytes[0] == UInt8(ascii: "-") { return "Kullanıcı adı “-” ile başlayamaz." }
        let allowed = bytes.allSatisfy {
            isLetterOrDigit($0) || $0 == UInt8(ascii: ".") || $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: "_") || $0 == UInt8(ascii: "@")
        }
        guard allowed else { return "Kullanıcı adında yalnız harf, rakam, nokta, tire, alt çizgi ve @ olabilir." }
        return nil
    }

    public static func hostKeysIssue(_ lines: [String]) -> String? {
        if lines.count > maxHostKeys { return "En fazla \(maxHostKeys) sunucu anahtarı eklenebilir." }
        for line in lines {
            if let issue = hostKeyIssue(line) { return issue }
        }
        if Set(lines).count != lines.count { return "Aynı sunucu anahtarı iki kez eklenmiş." }
        return nil
    }

    /// Tek satır, tam olarak "tür base64" (ad ve yorum yok). Base64 içindeki ilk alan dış türle aynı olmalı,
    /// anahtarın geri kalanı türüne uygun yapıda olmalı.
    public static func hostKeyIssue(_ line: String) -> String? {
        if line.utf8.count > maxHostKeyLineLength { return "Sunucu anahtarı satırı çok uzun." }
        let parts = line.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty,
              line.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value < 0x7F || $0 == " " }) else {
            return "Sunucu anahtarı “tür base64” biçiminde, tek satır olmalı."
        }
        let type = String(parts[0])
        let encoded = String(parts[1])
        guard hostKeyTypes.contains(type) else { return "Sunucu anahtarı türü desteklenmiyor." }
        guard let blob = Data(base64Encoded: encoded), blob.base64EncodedString() == encoded else {
            return "Sunucu anahtarı geçerli base64 değil."
        }
        guard isWellFormedKeyBlob(blob, type: type) else { return "Sunucu anahtarının içeriği türüyle uyuşmuyor." }
        return nil
    }

    // MARK: Sırlar

    public static func passwordIssue(_ secret: Secret) -> String? {
        lineSecretIssue(secret, label: "Şifre", limit: maxPasswordBytes)
    }

    public static func passphraseIssue(_ secret: Secret) -> String? {
        lineSecretIssue(secret, label: "Anahtar parolası", limit: maxPassphraseBytes)
    }

    /// OpenSSH ya da PEM özel anahtarı: ilk satır BEGIN, son satır aynı türün END satırı. En çok 64 KB,
    /// yalnız metin (NUL ve ASCII dışı bayt yok). Sonda boşluk ve satır sonu olabilir, başta olamaz.
    public static func privateKeyIssue(_ secret: Secret) -> String? {
        if secret.isEmpty { return "Özel anahtar boş olamaz." }
        if secret.byteCount > maxPrivateKeyBytes { return "Özel anahtar en fazla 64 KB olabilir." }
        return secret.withUnsafeBytes { raw -> String? in
            let bytes = raw.assumingMemoryBound(to: UInt8.self)
            let textOnly = bytes.allSatisfy { ($0 >= 0x20 && $0 < 0x7F) || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }
            guard textOnly else { return "Özel anahtarda NUL ya da metin dışı karakter olamaz." }
            var end = bytes.count
            while end > 0, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[end - 1]) { end -= 1 }
            let body = UnsafeBufferPointer(rebasing: bytes[0..<end])
            for kind in privateKeyKinds {
                let begin = Array("-----BEGIN \(kind)-----".utf8)
                let finish = Array("-----END \(kind)-----".utf8)
                guard body.count > begin.count + finish.count, body.starts(with: begin), body.reversed().starts(with: finish.reversed()) else {
                    continue
                }
                let afterBegin = body[begin.count]
                let beforeEnd = body[body.count - finish.count - 1]
                if (afterBegin == 0x0A || afterBegin == 0x0D) && beforeEnd == 0x0A { return nil }
            }
            return "Özel anahtar OpenSSH ya da PEM biçiminde olmalı (BEGIN ve END satırları)."
        }
    }

    /// OpenSSH'ın okuyabildiği özel anahtar başlıkları.
    static let privateKeyKinds = [
        "OPENSSH PRIVATE KEY", "RSA PRIVATE KEY", "EC PRIVATE KEY", "PRIVATE KEY", "ENCRYPTED PRIVATE KEY",
    ]

    // MARK: Yardımcılar

    private static func lineSecretIssue(_ secret: Secret, label: String, limit: Int) -> String? {
        if secret.isEmpty { return "\(label) boş olamaz." }
        if secret.contains(byte: 0x00) || secret.contains(byte: 0x0A) || secret.contains(byte: 0x0D) {
            return "\(label) satır sonu ya da NUL karakteri içeremez."
        }
        if secret.byteCount > limit { return "\(label) en fazla \(limit) bayt olabilir." }
        return nil
    }

    private static func isLetterOrDigit(_ byte: UInt8) -> Bool {
        (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z")) || (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z"))
            || (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9"))
    }

    private static func isHex(_ scalar: Unicode.Scalar) -> Bool {
        (scalar >= "0" && scalar <= "9") || (scalar >= "a" && scalar <= "f") || (scalar >= "A" && scalar <= "F")
    }

    private static func isValidIPv6(_ value: String) -> Bool {
        var address = in6_addr()
        return value.withCString { inet_pton(AF_INET6, $0, &address) } == 1
    }

    /// SSH tel biçimindeki anahtarı (uint32 uzunluk + bayt dizileri) alanlarına ayırır; artık bayt varsa nil.
    static func sshStrings(_ blob: Data) -> [Data]? {
        let bytes = [UInt8](blob)
        var fields: [Data] = []
        var index = 0
        while index < bytes.count {
            guard bytes.count - index >= 4 else { return nil }
            let length = Int(bytes[index]) << 24 | Int(bytes[index + 1]) << 16 | Int(bytes[index + 2]) << 8 | Int(bytes[index + 3])
            index += 4
            guard length <= bytes.count - index else { return nil }
            fields.append(Data(bytes[index..<(index + length)]))
            index += length
        }
        return fields
    }

    private static func isWellFormedKeyBlob(_ blob: Data, type: String) -> Bool {
        guard let fields = sshStrings(blob), let inner = fields.first, inner == Data(type.utf8) else { return false }
        switch type {
        case "ssh-ed25519":
            return fields.count == 2 && fields[1].count == 32
        case "ssh-rsa":
            // e ve n; OpenSSH 1024 bitten kısa RSA anahtarını kabul etmez.
            return fields.count == 3 && !fields[1].isEmpty && (128...2049).contains(fields[2].count)
        default:
            // ecdsa-sha2-nistpNNN: eğri adı ve sıkıştırılmamış nokta (0x04 + iki koordinat).
            let curve = String(type.dropFirst("ecdsa-sha2-".count))
            let pointLengths = ["nistp256": 65, "nistp384": 97, "nistp521": 133]
            guard fields.count == 3, fields[1] == Data(curve.utf8), let expected = pointLengths[curve] else { return false }
            return fields[2].count == expected && fields[2].first == 0x04
        }
    }
}
