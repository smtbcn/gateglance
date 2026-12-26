import Foundation

// GEÇİCİ TASLAK: gerçek ayrıştırıcıyı başka ajan yazıyor (klon-yapistir). Aynı imzayla yerine konur; bu dosya o gelince
// onun sürümüyle değiştirilir. Burada yalnız arayüz ve modelin çalışması için en küçük davranış vardır.

public struct PastedValue<T: Equatable & Sendable>: Equatable, Sendable {
    public var value: T
    /// false: ayrıştırıcı tahmin etti; arayüz "Kontrol edin" der.
    public var isCertain: Bool

    public init(_ value: T, isCertain: Bool = true) {
        self.value = value
        self.isCertain = isCertain
    }
}

public struct PastedServer: Equatable, Sendable {
    public var alias: PastedValue<String>?
    public var host: PastedValue<String>?
    public var port: PastedValue<Int>?
    public var username: PastedValue<String>?
    public var password: PastedValue<String>?
    public var keyPassphrase: PastedValue<String>?
    public var privateKey: String?
    public var identityFile: String?
    public var fingerprints: [String] = []
    public var isPuTTYKey = false

    public init() {}
}

public struct PastedVPN: Equatable, Sendable {
    public var name: PastedValue<String>?
    public var host: PastedValue<String>?
    public var port: PastedValue<Int>?
    public var username: PastedValue<String>?
    public var password: PastedValue<String>?
    public var realm: PastedValue<String>?
    public var trustedCertificates: [String] = []

    public init() {}
}

public enum ConnectionPasteParser {
    public static func server(from text: String) -> PastedServer {
        var result = PastedServer()
        var rest = text
        if let range = text.range(of: "-----BEGIN "), let end = text.range(of: "PRIVATE KEY-----", range: range.upperBound..<text.endIndex),
           let close = text.range(of: "-----END ", range: end.upperBound..<text.endIndex),
           let last = text.range(of: "PRIVATE KEY-----", range: close.upperBound..<text.endIndex) {
            result.privateKey = String(text[range.lowerBound..<last.upperBound]) + "\n"
            rest.removeSubrange(range.lowerBound..<last.upperBound)
        }
        if text.hasPrefix("PuTTY-User-Key-File") { result.isPuTTYKey = true }
        result.fingerprints = fingerprints(in: rest)
        var loose: [String] = []
        for rawLine in rest.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.contains("SHA256:") { continue }
            if let (key, value) = labelled(line) {
                switch key {
                case "host", "sunucu", "ip", "adres", "address", "hostname": result.host = PastedValue(value)
                case "port": result.port = Int(value).map { PastedValue($0) }
                case "user", "username", "kullanıcı", "kullanici", "kullanıcı adı", "login": result.username = PastedValue(value)
                case "password", "pass", "şifre", "sifre", "parola": result.password = PastedValue(value)
                default: break
                }
                continue
            }
            loose += line.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\t" }).map(String.init)
        }
        var tokens = loose
        if tokens.first == "ssh" { tokens.removeFirst() }
        var index = 0
        var positional: [String] = []
        while index < tokens.count {
            if tokens[index] == "-p", index + 1 < tokens.count { result.port = Int(tokens[index + 1]).map { PastedValue($0) }; index += 2; continue }
            positional.append(tokens[index])
            index += 1
        }
        if let first = positional.first, first.contains("@") {
            let parts = first.split(separator: "@", maxSplits: 1).map(String.init)
            result.username = PastedValue(parts[0])
            result.host = PastedValue(parts[1])
            positional.removeFirst()
        } else if result.host == nil, let first = positional.first {
            result.host = PastedValue(first)
            positional.removeFirst()
        }
        if result.username == nil, !positional.isEmpty { result.username = PastedValue(positional.removeFirst(), isCertain: false) }
        if result.password == nil, result.privateKey == nil, !positional.isEmpty { result.password = PastedValue(positional.removeFirst(), isCertain: false) }
        return result
    }

    public static func vpn(from text: String) -> PastedVPN {
        var result = PastedVPN()
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard let (key, value) = labelled(line) else { continue }
            switch key {
            case "host", "sunucu", "adres", "gateway": result.host = PastedValue(value)
            case "port": result.port = Int(value).map { PastedValue($0) }
            case "user", "kullanıcı", "kullanici": result.username = PastedValue(value)
            case "password", "şifre", "sifre", "parola": result.password = PastedValue(value)
            case "realm": result.realm = PastedValue(value)
            default: break
            }
        }
        result.trustedCertificates = text.split(whereSeparator: { !$0.isHexDigit }).map(String.init).filter { $0.count == 64 }
        return result
    }

    private static func labelled(_ line: String) -> (String, String)? {
        guard let colon = line.firstIndex(where: { $0 == ":" || $0 == "=" }) else { return nil }
        let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
        let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty, !value.isEmpty, key.count <= 16 else { return nil }
        return (key, value)
    }

    private static func fingerprints(in text: String) -> [String] {
        var result: [String] = []
        var remaining = text[...]
        while let range = remaining.range(of: "SHA256:") {
            let tail = remaining[range.upperBound...]
            let body = tail.prefix { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "+" || $0 == "/") }
            if body.count >= 43 { result.append("SHA256:" + body.prefix(43)) }
            remaining = tail.dropFirst(body.count)
        }
        return result
    }
}
