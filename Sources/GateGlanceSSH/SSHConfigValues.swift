import Foundation

/// ssh_config'e yazılacak bir değer reddedildi. Değerin kendisi iletiye konmaz.
public enum SSHConfigValueError: Error, Equatable, Sendable {
    case alias
    case host
    case user
    case port
    case path(String)
    case hostKey
}

/// ssh_config değerlerini yazmadan önce denetler ve gerektiğinde tırnaklar.
///
/// ssh_config'te `%` belirteç açar (`%h`, `%n`...), bazı yönergelerde `${...}` ortam değişkeni açılır, `Include` glob
/// uygular, `Match exec` ve `ProxyCommand` kabuktan geçer, satır sonu yeni yönerge başlatır. Bu yüzden ad, adres ve
/// kullanıcı dar bir karakter kümesiyle sınırlanır; yollarda yalnız boşluk (çift tırnakla) ve `%` (`%%` ile) kabul edilir.
public enum SSHConfigValues {
    /// Kısa ad: `[A-Za-z0-9_][A-Za-z0-9._-]*`, en çok 64. Dosya adı olarak da kullanılır (`<ad>.conf`).
    public static func isValidAlias(_ alias: String) -> Bool {
        let bytes = Array(alias.utf8)
        guard !bytes.isEmpty, bytes.count <= 64 else { return false }
        for (index, byte) in bytes.enumerated() {
            if isAlphanumeric(byte) || byte == UInt8(ascii: "_") { continue }
            if index > 0, byte == UInt8(ascii: ".") || byte == UInt8(ascii: "-") { continue }
            return false
        }
        return true
    }

    /// Ana bilgisayar adı ya da IPv4/IPv6 adresi. `%` (IPv6 bölge kimliği dahil), boşluk ve tırnak kabul edilmez.
    public static func isValidHost(_ host: String) -> Bool {
        let bytes = Array(host.utf8)
        guard !bytes.isEmpty, bytes.count <= 253, bytes.first != UInt8(ascii: "-") else { return false }
        if bytes.contains(UInt8(ascii: ":")) {
            return bytes.allSatisfy { isHexDigit($0) || $0 == UInt8(ascii: ":") || $0 == UInt8(ascii: ".") }
        }
        return bytes.allSatisfy { isAlphanumeric($0) || $0 == UInt8(ascii: ".") || $0 == UInt8(ascii: "-") }
            && bytes.first != UInt8(ascii: ".")
    }

    /// Uzak kullanıcı adı: `[A-Za-z0-9_][A-Za-z0-9._-]*`, en çok 64.
    public static func isValidUser(_ user: String) -> Bool {
        let bytes = Array(user.utf8)
        guard !bytes.isEmpty, bytes.count <= 64 else { return false }
        for (index, byte) in bytes.enumerated() {
            if isAlphanumeric(byte) || byte == UInt8(ascii: "_") { continue }
            if index > 0, byte == UInt8(ascii: ".") || byte == UInt8(ascii: "-") { continue }
            return false
        }
        return true
    }

    public static func isValidPort(_ port: Int) -> Bool { (1...65535).contains(port) }

    /// Mutlak yol; denetim karakteri, tırnak, ters bölü, `$`, ters tırnak, glob karakterleri ve `#` içeremez.
    public static func validatePath(_ path: String) throws {
        guard path.hasPrefix("/"), path.utf8.count < 1024 else { throw SSHConfigValueError.path("yol mutlak değil ya da çok uzun") }
        for scalar in path.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F { throw SSHConfigValueError.path("yolda denetim karakteri var") }
            if "\"'\\$`*?[]{}#".unicodeScalars.contains(scalar) {
                throw SSHConfigValueError.path("yolda izin verilmeyen karakter var")
            }
        }
    }

    /// Belirteç açan yönergeler için `%` → `%%`.
    static func escapePercent(_ text: String) -> String {
        text.replacingOccurrences(of: "%", with: "%%")
    }

    /// ssh_config argümanı olarak yol: denetlenir, `%` kaçırılır, boşluk varsa çift tırnağa alınır.
    public static func quotedPath(_ path: String) throws -> String {
        try validatePath(path)
        let escaped = escapePercent(path)
        return escaped.contains(" ") ? "\"\(escaped)\"" : escaped
    }

    /// Kabuktan geçen komut içinde yol (`Match exec`, `ProxyCommand`): tek tırnak; `%` kaçırılır.
    public static func shellQuotedPath(_ path: String) throws -> String {
        try validatePath(path)
        return "'\(escapePercent(path))'"
    }

    /// Onaylı sunucu anahtarı satırı: "tür base64". Tür bilinen listede olmalı, base64 çözülmeli ve çözülen
    /// verinin ilk alanı türle aynı olmalı.
    public static func parseHostKey(_ line: String) throws -> (type: String, blob: Data) {
        let parts = line.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count == 2, line.utf8.count < 16384 else { throw SSHConfigValueError.hostKey }
        let type = String(parts[0])
        let encoded = String(parts[1])
        guard allowedHostKeyTypes.contains(type),
              encoded.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) && $0.isASCII || "+/=".unicodeScalars.contains($0) }),
              let blob = Data(base64Encoded: encoded), blob.count >= 4 else { throw SSHConfigValueError.hostKey }
        let length = blob.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
        guard length > 0, blob.count >= 4 + length, String(data: blob.subdata(in: 4..<(4 + length)), encoding: .utf8) == type else {
            throw SSHConfigValueError.hostKey
        }
        return (type, blob)
    }

    public static let allowedHostKeyTypes: Set<String> = [
        "ssh-ed25519", "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521", "ssh-rsa",
        "sk-ssh-ed25519@openssh.com", "sk-ecdsa-sha2-nistp256@openssh.com",
    ]

    private static func isAlphanumeric(_ byte: UInt8) -> Bool {
        (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
    }

    private static func isHexDigit(_ byte: UInt8) -> Bool {
        (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x46) || (byte >= 0x61 && byte <= 0x66)
    }
}
