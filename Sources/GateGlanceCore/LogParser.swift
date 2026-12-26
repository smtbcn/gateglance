import Foundation

/// openfortivpn günlük satırlarından çıkarılan olaylar.
public enum LogEvent: Equatable, Sendable {
    case connectedToGateway
    case authenticated
    case tunnelUp
    case closedConnection
    case authenticationFailed
    /// Aynı satırda parmak izi varsa `digest` doludur; yoksa sonraki satırlarda aranır.
    case certificateValidationFailed(digest: String?)
    case certificateDigest(String)
    case otpRequested
    /// `getaddrinfo:`, `connect:` ya da `SSL_connect:` hatası.
    case unreachable
}

/// openfortivpn 1.24.2 satırlarını olaya çevirir (biçimler kaynak koddan okundu). Günlük stdout'a gider;
/// önekler `ERROR:  `, `WARN:   `, `INFO:   `, `DEBUG:  `. Sertifika hatası birkaç ERROR satırıdır
/// (`--trusted-cert <özet>`, `trusted-cert = <özet>`, `sha256 digest:` altında özet). Doğrulama kodu istemi
/// (`Two-factor authentication token: `) satır sonu olmadan yazılabilir. Eşleştirme yine de gevşek tutulur.
public enum LogParser {
    public static func parse(_ line: String) -> LogEvent? {
        let text = stripPrefix(line)
        if text.isEmpty { return nil }

        if text.hasPrefix("Gateway certificate validation failed") {
            return .certificateValidationFailed(digest: findDigest(in: text))
        }
        if text.hasPrefix("Could not authenticate to gateway") { return .authenticationFailed }
        if text.hasPrefix("getaddrinfo:") || text.hasPrefix("connect:") || text.hasPrefix("SSL_connect:") {
            return .unreachable
        }
        if text.hasPrefix("Tunnel is up and running") { return .tunnelUp }
        if text.hasPrefix("Closed connection to gateway") { return .closedConnection }
        if text.hasPrefix("Authenticated") { return .authenticated }
        if text.hasPrefix("Connected to gateway") { return .connectedToGateway }

        let lowered = text.lowercased()
        if lowered.contains("two-factor") || lowered.contains("two factor")
            || lowered.contains("one-time password") || lowered.contains("verification code")
            || lowered.hasPrefix("no otp specified") || lowered.hasPrefix("no token specified") {
            return .otpRequested
        }
        if let digest = findDigest(in: text) { return .certificateDigest(digest) }
        return nil
    }

    /// `INFO:  ` / `ERROR:  ` gibi önekleri ve baştaki boşlukları atar.
    static func stripPrefix(_ line: String) -> String {
        var text = Substring(line.trimmingCharacters(in: .whitespacesAndNewlines))
        for prefix in ["INFO:", "ERROR:", "WARN:", "DEBUG:"] where text.hasPrefix(prefix) {
            text = text.dropFirst(prefix.count)
            break
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Satırda bağımsız (başka harf/rakamla bitişik olmayan) 64 onaltılık dizi arar; iki nokta ayracı kabul edilir.
    static func findDigest(in text: String) -> String? {
        var tokens: [String] = []
        var token = ""
        for scalar in text.unicodeScalars {
            let part = scalar.isASCII && (scalar.properties.isAlphabetic || (scalar >= "0" && scalar <= "9") || scalar == ":")
            if part {
                token.unicodeScalars.append(scalar)
            } else {
                if !token.isEmpty { tokens.append(token) }
                token = ""
            }
        }
        if !token.isEmpty { tokens.append(token) }
        for candidate in tokens where candidate.count == 64 || candidate.count == 95 {
            if let digest = ProfileValidator.normalizeFingerprint(candidate) { return digest }
        }
        return nil
    }
}
