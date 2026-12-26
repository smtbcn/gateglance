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
}

/// openfortivpn 1.24 satırlarını olaya çevirir. Biçimlerin bir kısmı kesin bilinmiyor
/// (özellikle parmak izinin geçtiği satırlar ve doğrulama kodu istemi), bu yüzden eşleştirme gevşektir.
public enum LogParser {
    public static func parse(_ line: String) -> LogEvent? {
        let text = stripPrefix(line)
        if text.isEmpty { return nil }

        if text.hasPrefix("Gateway certificate validation failed") {
            return .certificateValidationFailed(digest: findDigest(in: text))
        }
        if text.hasPrefix("Could not authenticate to gateway") { return .authenticationFailed }
        if text.hasPrefix("Tunnel is up and running") { return .tunnelUp }
        if text.hasPrefix("Closed connection to gateway") { return .closedConnection }
        if text.hasPrefix("Authenticated") { return .authenticated }
        if text.hasPrefix("Connected to gateway") { return .connectedToGateway }

        let lowered = text.lowercased()
        if lowered.contains("two-factor") || lowered.contains("two factor")
            || lowered.contains("one-time password") || lowered.contains("verification code") {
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
