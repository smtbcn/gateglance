import Darwin
import Foundation
import Security

/// gg-ssh'in beklenen imza özetleri (cdhash, 40 haneli küçük harf onaltılık). Boşsa askpass kapalıdır.
public struct GGSSHCodeIdentity: Sendable, Equatable {
    public let cdhashes: [String]

    public static let unavailable = GGSSHCodeIdentity(validated: [])
    /// `build.sh`'in uygulamanın Info.plist'ine yazdığı anahtar.
    public static let infoPlistKey = "GGSSHCDHashes"

    /// Geçersiz biçimdeki özetler atılır.
    public init(cdhashes: [String]) {
        self.init(validated: cdhashes.map { $0.lowercased() }.filter(Self.isCDHash))
    }

    private init(validated: [String]) {
        cdhashes = validated
    }

    public var isAvailable: Bool { !cdhashes.isEmpty }

    static func isCDHash(_ text: String) -> Bool {
        text.utf8.count == 40 && text.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
    }

    /// `cdhash H"…" or cdhash H"…"`. Özet yoksa nil.
    var requirementText: String? {
        guard isAvailable else { return nil }
        return cdhashes.map { "cdhash H\"\($0)\"" }.joined(separator: " or ")
    }

    /// Çalışan uygulamanın imzayla mühürlü Info.plist'inden okur. Diskteki paket kullanıcıya ait ve değiştirilebilir:
    /// değer yalnız imzası geçerli ve özeti çalışan kodla aynı olan statik koddan alınır. Okunamazsa `unavailable`.
    public static func fromOwnSignature() -> GGSSHCodeIdentity {
        var current: SecCode?
        guard SecCodeCopySelf([], &current) == errSecSuccess, let current else { return .unavailable }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(current, [], &staticCode) == errSecSuccess, let staticCode else { return .unavailable }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let dictionary = information as? [String: Any],
              let unique = dictionary[kSecCodeInfoUnique as String] as? Data, unique.count == 20,
              let plist = dictionary[kSecCodeInfoPList as String] as? [String: Any]
        else { return .unavailable }
        // Info.plist imzanın içinde mühürlüdür: statik kodun imzası geçerli olmalı.
        guard SecStaticCodeCheckValidity(staticCode, [], nil) == errSecSuccess else { return .unavailable }
        // Statik kod çalışan kodun kendisi mi (paket açıldıktan sonra değiştirilmiş olabilir).
        let selfHash = unique.map { String(format: "%02x", $0) }.joined()
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString("cdhash H\"\(selfHash)\"" as CFString, [], &requirement) == errSecSuccess,
              let requirement, SecCodeCheckValidity(current, [], requirement) == errSecSuccess
        else { return .unavailable }
        if let list = plist[infoPlistKey] as? [String] { return GGSSHCodeIdentity(cdhashes: list) }
        if let single = plist[infoPlistKey] as? String { return GGSSHCodeIdentity(cdhashes: [single]) }
        return .unavailable
    }

    /// Diskteki bir ikilinin özeti (testler ve tanı için; güven kararı bununla verilmez).
    public static func cdhash(ofFileAt path: String) -> String? {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &staticCode) == errSecSuccess, let staticCode else {
            return nil
        }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let dictionary = information as? [String: Any], let unique = dictionary[kSecCodeInfoUnique as String] as? Data
        else { return nil }
        return unique.map { String(format: "%02x", $0) }.joined()
    }
}

/// Soketin karşı ucu (bağlantı anında çekirdeğin verdiği bilgi).
struct PeerCredentials: Sendable {
    let token: audit_token_t
    var pid: Int32 { Int32(bitPattern: token.val.5) }
    var effectiveUID: uid_t { token.val.1 }

    /// `LOCAL_PEERTOKEN`: pid ve pid sürümünü taşıyan denetim belirteci; pid yeniden kullanılsa da eski sürece bağlı kalır.
    static func read(from fd: Int32) -> PeerCredentials? {
        var token = audit_token_t()
        var length = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &length) == 0,
              length == socklen_t(MemoryLayout<audit_token_t>.size) else { return nil }
        return PeerCredentials(token: token)
    }
}

/// askpass isteğinin karşı ucunu ve istemini denetler.
enum AskpassVerifier {
    enum PromptKind: Equatable, Sendable {
        case password
        case passphrase
    }

    /// Karşı uç, beklenen özetlerden biriyle imzalı kod mu (denetim belirtecinden; pid yarışı yok).
    static func peerCodeMatches(_ peer: PeerCredentials, identity: GGSSHCodeIdentity) -> Bool {
        guard let text = identity.requirementText else { return false }
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else { return false }
        var token = peer.token
        let tokenData = Data(bytes: &token, count: MemoryLayout<audit_token_t>.size)
        let attributes = [kSecGuestAttributeAudit: tokenData] as CFDictionary
        var guest: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &guest) == errSecSuccess, let guest else { return false }
        return SecCodeCheckValidity(guest, [], requirement) == errSecSuccess
    }

    /// İstemin türü. Sunucu anahtarı onayı, evet/hayır soruları, yeniden deneme ve tanınmayan istemler nil (reddedilir).
    /// `user`, `hosts`: ssh'ın istemin başına yazdığı beklenen kimlik (`kullanıcı@sunucu` ya da `(kullanıcı@sunucu)`).
    /// Yalnız baştaki bu kimlik ret sözcükleri aramasının dışında kalır (adında "allow" geçen kullanıcı gibi); istemin
    /// geri kalanı aranır, başka yerdeki ya da beklenmeyen kimlik aranmaya devam eder.
    static func classify(_ prompt: String, user: String = "", hosts: [String] = []) -> PromptKind? {
        let text = prompt.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 512 else { return nil }
        var searched = Substring(text)
        if !user.isEmpty {
            for host in hosts where !host.isEmpty {
                let identity = (user + "@" + host).lowercased()
                // Parola istemi: "<kimlik>'s password: "
                if searched.hasPrefix(identity + "'") {
                    searched = searched.dropFirst(identity.count)
                    break
                }
                // Klavye etkileşimli istem: "(<kimlik>) Password:"
                if searched.hasPrefix("(" + identity + ")") {
                    searched = searched.dropFirst(identity.count + 2)
                    break
                }
            }
        }
        let refused = ["yes/no", "fingerprint", "continue connecting", "host key", "authenticity", "bad passphrase", "try again", "confirm", "allow"]
        if refused.contains(where: { searched.contains($0) }) { return nil }
        if text.hasPrefix("enter passphrase for"), text.hasSuffix(":") { return .passphrase }
        if text.hasSuffix("password:") { return .password }
        return nil
    }
}
