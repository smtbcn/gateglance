import Foundation

public enum ProfileField: String, CaseIterable, Hashable, Sendable {
    case name, host, port, username, password, trustedCerts, realm, probeAddress
}

public struct FieldError: Error, Equatable, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }
}

/// Düzenleme penceresindeki ham metin alanları.
public struct ProfileDraft: Equatable, Sendable {
    public var name: String
    public var host: String
    public var port: String
    public var username: String
    /// Satır, virgül ya da noktalı virgülle ayrılmış parmak izleri.
    public var trustedCerts: String
    public var realm: String
    public var probeAddress: String

    public init(
        name: String = "", host: String = "", port: String = "443", username: String = "",
        trustedCerts: String = "", realm: String = "", probeAddress: String = ""
    ) {
        self.name = name
        self.host = host
        self.port = port
        self.username = username
        self.trustedCerts = trustedCerts
        self.realm = realm
        self.probeAddress = probeAddress
    }

    public init(profile: VPNProfile) {
        self.init(
            name: profile.name, host: profile.host, port: String(profile.port), username: profile.username,
            trustedCerts: profile.trustedCerts.joined(separator: "\n"),
            realm: profile.realm ?? "", probeAddress: profile.probeAddress ?? ""
        )
    }
}

public struct ProfileValidation: Equatable, Sendable {
    public var profile: VPNProfile?
    public var errors: [ProfileField: String]
    public var isValid: Bool { profile != nil && errors.isEmpty }
}

/// ANALIZ 2. bölümdeki girdi kuralları. Hem kayıtta hem bağlantı anında çalıştırılır.
public enum ProfileValidator {
    // Sınırlar openfortivpn 1.24.2 `src/config.h` tampon boylarıdır (USERNAME_SIZE, REALM_SIZE,
    // GATEWAY_HOST_SIZE, PASSWORD_SIZE). Bu boydan uzun değerler sessizce kesilir; bu yüzden reddedilir.
    // Kullanıcı adı, realm ve şifre bayt cinsindendir (ASCII dışı harfler birden çok bayt tutar).
    public static let maxNameLength = 64
    public static let maxHostLength = 253
    public static let maxUsernameBytes = 64
    public static let maxRealmBytes = 63
    public static let maxPasswordBytes = 256
    public static let maxFingerprints = 8

    // MARK: Bütün profil

    public static func validate(_ draft: ProfileDraft, id: UUID = UUID()) -> ProfileValidation {
        var errors: [ProfileField: String] = [:]
        func take<T>(_ field: ProfileField, _ result: Result<T, FieldError>) -> T? {
            switch result {
            case .success(let value): return value
            case .failure(let error):
                errors[field] = error.message
                return nil
            }
        }

        let name = take(.name, validateName(draft.name))
        let host = take(.host, validateHost(draft.host))
        let port = take(.port, validatePort(draft.port))
        let username = take(.username, validateUsername(draft.username))
        let certs = take(.trustedCerts, validateFingerprints(draft.trustedCerts))
        let realm = take(.realm, validateRealm(draft.realm))
        let probe = take(.probeAddress, validateProbeAddress(draft.probeAddress))

        guard errors.isEmpty, let name, let host, let port, let username, let certs, let realm, let probe else {
            return ProfileValidation(profile: nil, errors: errors)
        }
        let profile = VPNProfile(
            id: id, name: name, host: host, port: port, username: username,
            trustedCerts: certs, realm: realm, probeAddress: probe
        )
        return ProfileValidation(profile: profile, errors: [:])
    }

    /// Hazır bir profili yeniden denetler (bağlantı anı).
    public static func validate(_ profile: VPNProfile) -> ProfileValidation {
        validate(ProfileDraft(profile: profile), id: profile.id)
    }

    // MARK: Alanlar

    public static func validateName(_ value: String) -> Result<String, FieldError> {
        if let issue = textIssue(value, label: "Ad", limit: .characters(maxNameLength), allowHash: true) { return .failure(issue) }
        return .success(value)
    }

    public static func validateUsername(_ value: String) -> Result<String, FieldError> {
        if let issue = textIssue(value, label: "Kullanıcı adı", limit: .bytes(maxUsernameBytes), allowHash: false) {
            return .failure(issue)
        }
        return .success(value)
    }

    /// Boş olabilir; boşsa `nil` döner.
    public static func validateRealm(_ value: String) -> Result<String?, FieldError> {
        if value.isEmpty { return .success(nil) }
        if let issue = textIssue(value, label: "Realm", limit: .bytes(maxRealmBytes), allowHash: false) { return .failure(issue) }
        return .success(value)
    }

    public static func validateHost(_ value: String) -> Result<String, FieldError> {
        if value.isEmpty { return .failure(FieldError("Adres boş olamaz.")) }
        if value.unicodeScalars.count > maxHostLength { return .failure(FieldError("Adres en fazla \(maxHostLength) karakter olabilir.")) }
        if value.hasPrefix("-") { return .failure(FieldError("Adres “-” ile başlayamaz.")) }
        let allowed = value.unicodeScalars.allSatisfy { isASCIILetterOrDigit($0) || $0 == "." || $0 == "-" }
        guard allowed else {
            return .failure(FieldError("Adreste yalnız harf, rakam, nokta ve tire olabilir (ASCII). Boşluk, ek karakter ve benzer görünen harfler kabul edilmez."))
        }
        // Yalnız rakam ve noktadan oluşuyorsa IPv4 olmalı.
        if value.unicodeScalars.allSatisfy({ ($0 >= "0" && $0 <= "9") || $0 == "." }) {
            return isValidIPv4(value) ? .success(value) : .failure(FieldError("Geçersiz IPv4 adresi."))
        }
        let labels = value.split(separator: ".", omittingEmptySubsequences: false)
        for label in labels {
            if label.isEmpty { return .failure(FieldError("Adreste boş bölüm olamaz (baş, son ya da ardışık nokta).")) }
            if label.count > 63 { return .failure(FieldError("Adresin her bölümü en fazla 63 karakter olabilir.")) }
            if label.hasPrefix("-") || label.hasSuffix("-") { return .failure(FieldError("Adres bölümleri tire ile başlayıp bitemez.")) }
        }
        if let last = labels.last, last.unicodeScalars.allSatisfy({ $0 >= "0" && $0 <= "9" }) {
            return .failure(FieldError("Adresin son bölümü yalnız rakamdan oluşamaz."))
        }
        return .success(value)
    }

    public static func validatePort(_ value: String) -> Result<Int, FieldError> {
        let digitsOnly = !value.isEmpty && value.unicodeScalars.allSatisfy { $0 >= "0" && $0 <= "9" }
        guard digitsOnly, value.count <= 5, let port = Int(value), (1...65535).contains(port) else {
            return .failure(FieldError("Port 1 ile 65535 arasında bir sayı olmalı."))
        }
        return .success(port)
    }

    /// Boş olabilir; doluysa "adres:port" olmalı.
    public static func validateProbeAddress(_ value: String) -> Result<String?, FieldError> {
        if value.isEmpty { return .success(nil) }
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return .failure(FieldError("Denetim adresi “adres:port” biçiminde olmalı.")) }
        if case .failure(let error) = validateHost(String(parts[0])) { return .failure(error) }
        if case .failure(let error) = validatePort(String(parts[1])) { return .failure(error) }
        return .success(value)
    }

    /// Parmak izi metnini (satır, virgül ya da noktalı virgülle ayrılmış) denetler. Boş olabilir.
    public static func validateFingerprints(_ text: String) -> Result<[String], FieldError> {
        var result: [String] = []
        let separators = CharacterSet(charactersIn: "\n\r,;")
        for piece in text.components(separatedBy: separators) {
            if piece.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            guard let fingerprint = normalizeFingerprint(piece) else {
                return .failure(FieldError("Parmak izi 64 onaltılık karakter olmalı. İki nokta ve boşluk kullanılabilir."))
            }
            if !result.contains(fingerprint) { result.append(fingerprint) }
        }
        if result.count > maxFingerprints {
            return .failure(FieldError("En fazla \(maxFingerprints) parmak izi eklenebilir."))
        }
        return .success(result)
    }

    /// İki nokta ve boşlukları atar, küçük harfe çevirir; 64 onaltılık değilse `nil`.
    public static func normalizeFingerprint(_ value: String) -> String? {
        guard value.unicodeScalars.count <= 200 else { return nil }
        let stripped = value.unicodeScalars.filter { $0 != ":" && !$0.properties.isWhitespace }
        guard stripped.count == 64, stripped.allSatisfy({ isASCIIHex($0) }) else { return nil }
        return String(String.UnicodeScalarView(stripped)).lowercased()
    }

    // MARK: Şifre

    public static func validatePassword(_ secret: Secret) -> FieldError? {
        if secret.isEmpty { return FieldError("Şifre boş olamaz.") }
        if secret.contains(byte: 0x0A) || secret.contains(byte: 0x0D) || secret.contains(byte: 0x00) {
            return FieldError("Şifre satır sonu ya da NUL karakteri içeremez.")
        }
        if secret.byteCount > maxPasswordBytes { return FieldError("Şifre en fazla \(maxPasswordBytes) bayt olabilir.") }
        return nil
    }

    // MARK: Yardımcılar

    /// Kullanıcı adı, realm ve ad için ortak denetim. Boş değer ayrı ele alınır.
    private enum Limit {
        case characters(Int)
        case bytes(Int)
    }

    private static func textIssue(_ value: String, label: String, limit: Limit, allowHash: Bool) -> FieldError? {
        if value.isEmpty { return FieldError("\(label) boş olamaz.") }
        let scalars = value.unicodeScalars
        switch limit {
        case .characters(let max):
            if scalars.count > max { return FieldError("\(label) en fazla \(max) karakter olabilir.") }
        case .bytes(let max):
            if value.utf8.count > max {
                return FieldError("\(label) en fazla \(max) bayt olabilir (ASCII dışı harfler birden çok bayt tutar).")
            }
        }
        if let first = scalars.first, first.properties.isWhitespace { return FieldError("\(label) boşlukla başlayamaz.") }
        if let last = scalars.last, last.properties.isWhitespace { return FieldError("\(label) boşlukla bitemez.") }
        if scalars.contains(where: isForbiddenScalar) { return FieldError("\(label) satır sonu ya da denetim karakteri içeremez.") }
        if !allowHash, scalars.contains("#") { return FieldError("\(label) “#” içeremez.") }
        if value.hasPrefix("-") { return FieldError("\(label) “-” ile başlayamaz.") }
        return nil
    }

    private static func isForbiddenScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .lineSeparator, .paragraphSeparator, .format, .surrogate, .unassigned:
            return true
        default:
            return false
        }
    }

    private static func isASCIILetterOrDigit(_ scalar: Unicode.Scalar) -> Bool {
        (scalar >= "a" && scalar <= "z") || (scalar >= "A" && scalar <= "Z") || (scalar >= "0" && scalar <= "9")
    }

    private static func isASCIIHex(_ scalar: Unicode.Scalar) -> Bool {
        (scalar >= "0" && scalar <= "9") || (scalar >= "a" && scalar <= "f") || (scalar >= "A" && scalar <= "F")
    }

    private static func isValidIPv4(_ value: String) -> Bool {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        for part in parts {
            guard !part.isEmpty, part.count <= 3, let number = Int(part), number <= 255 else { return false }
            if part.count > 1, part.hasPrefix("0") { return false }
        }
        return true
    }
}
