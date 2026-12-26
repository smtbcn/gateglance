import Foundation

/// Yapıştırılan metinden sunucu formunun doldurulması ve ilk bağlanışta parmak izi kararı. Saf mantık.
public struct SSHPasteForm: Equatable, Sendable {
    public var alias = ""
    public var host = ""
    public var port = "22"
    public var username = ""
    public var password = ""
    public var privateKey: String?
    public var passphrase = ""
    public var identityFile: String?
    public var fingerprints: [String] = []
    public var isPuTTYKey = false
    /// Ayrıştırıcının tahmin ettiği alanlar: "Kontrol edin".
    public var uncertain: Set<SSHField> = []
    /// Metinde bulunamayan, kullanıcıya yalnız sorulacak alanlar (sıralı).
    public var missing: [SSHField] = []

    public init() {}
}

public enum SSHPaste {
    public static let puttyMessage = "PuTTY biçimi desteklenmiyor; PuTTYgen'de “Export OpenSSH key” ile kaydedip yeniden verin."

    /// `taken`: küçük harfle kullanılan kısa adlar (öneri çakışmasın).
    public static func form(from pasted: PastedServer, taken: Set<String>) -> SSHPasteForm {
        var form = SSHPasteForm()
        var uncertain: Set<SSHField> = []
        func take(_ value: PastedValue<String>?, _ field: SSHField, into keyPath: WritableKeyPath<SSHPasteForm, String>) {
            guard let value, !value.value.isEmpty else { return }
            form[keyPath: keyPath] = value.value
            if !value.isCertain { uncertain.insert(field) }
        }
        take(pasted.host, .host, into: \.host)
        take(pasted.username, .username, into: \.username)
        take(pasted.password, .password, into: \.password)
        take(pasted.keyPassphrase, .passphrase, into: \.passphrase)
        take(pasted.alias, .alias, into: \.alias)
        if let port = pasted.port {
            form.port = String(port.value)
            if !port.isCertain { uncertain.insert(.port) }
        }
        form.privateKey = pasted.privateKey
        form.identityFile = pasted.identityFile
        form.fingerprints = pasted.fingerprints
        form.isPuTTYKey = pasted.isPuTTYKey
        if form.alias.isEmpty { form.alias = suggestAlias(host: form.host, taken: taken) }
        form.uncertain = uncertain
        if form.host.isEmpty { form.missing.append(.host) }
        if form.username.isEmpty { form.missing.append(.username) }
        if form.password.isEmpty, form.privateKey == nil, form.identityFile == nil, !form.isPuTTYKey { form.missing.append(.password) }
        return form
    }

    /// Adres yalnız sayılardan oluşuyorsa (IP) `sunucu-10-0-0-5`; ad ise ilk etiketi. Boş adreste boş.
    public static func suggestAlias(host: String, taken: Set<String>) -> String {
        let trimmed = host.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return "" }
        var base: String
        let isNumeric = trimmed.allSatisfy { $0.isNumber || $0 == "." || $0 == ":" }
        if isNumeric {
            base = "sunucu-" + trimmed.replacingOccurrences(of: ".", with: "-").replacingOccurrences(of: ":", with: "-")
        } else {
            base = String(trimmed.split(separator: ".").first ?? Substring(trimmed))
        }
        base = String(base.unicodeScalars.map { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "_-".unicodeScalars.contains($0)) ? Character($0) : "-" })
        if base.hasPrefix("-") { base = "s" + base }
        base = String(base.prefix(56))
        var candidate = base
        var counter = 2
        while taken.contains(candidate.lowercased()) || SSHServerValidator.aliasIssue(candidate) != nil, counter < 1000 {
            candidate = base + "-\(counter)"
            counter += 1
        }
        return candidate
    }

    // MARK: İlk bağlanış

    public enum FirstConnect: Equatable, Sendable {
        /// Metindeki parmak izi sunucunun gösterdiğiyle eşleşti: onay istenmez, yalnız eşleşen anahtarlar kaydedilir.
        case autoApproved([SSHHostKey])
        /// Metinde parmak izi yok: tek onay.
        case needsApproval
        /// Metinde parmak izi var ama sunucunun hiçbir anahtarıyla eşleşmedi: kaydedilemez.
        case mismatch
    }

    public static func firstConnect(scanned: [SSHHostKey], pasted: [String]) -> FirstConnect {
        guard !pasted.isEmpty else { return .needsApproval }
        let wanted = Set(pasted.map(normalized))
        let matched = scanned.filter { wanted.contains(normalized($0.fingerprint)) }
        return matched.isEmpty ? .mismatch : .autoApproved(matched)
    }

    private static func normalized(_ fingerprint: String) -> String {
        fingerprint.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "=", with: "")
    }

    /// Ekranda tek gösterilecek anahtar: ed25519 varsa o, yoksa ilki. Diğerleri "Ayrıntı"da.
    public static func primary(_ keys: [SSHHostKey]) -> SSHHostKey? {
        keys.first { $0.type == "ssh-ed25519" } ?? keys.first
    }

    public static func primary(_ keys: [SSHHostKeyDisplay]) -> SSHHostKeyDisplay? {
        keys.first { $0.type == "ssh-ed25519" } ?? keys.first
    }
}
