import Foundation
import GateGlanceCore
import Security

/// root'a ait `client.json`: hangi istemci yardımcıyı çağırabilir.
public struct ClientPolicyRecord: Codable, Equatable, Sendable {
    /// `identifier "…" [and anchor apple generic and certificate leaf[subject.OU] = "…"] and cdhash H"…"`.
    public var requirement: String
    /// Çağırabilen kullanıcı numarası.
    public var uid: UInt32
    /// Kayıtlı uygulama sürümünün derleme numarası; istemci bundan düşük olamaz.
    public var build: Int

    public init(requirement: String, uid: UInt32, build: Int) {
        self.requirement = requirement
        self.uid = uid
        self.build = build
    }
}

public enum ClientDecision: Equatable, Sendable {
    case allowed
    case denied(ClientDenial)
}

public enum ClientDenial: Equatable, Sendable {
    case invalidRequirement
    case codeNotFound
    case requirementFailed
    case buildTooLow
    case uidMismatch
}

public enum ClientPolicy {
    /// Dosya yok, bozuk ya da izinsizse nil: herkes reddedilir.
    public static func load(from url: URL, owner: uid_t = 0) -> ClientPolicyRecord? {
        guard let data = try? FileSecurity.readPrivateFile(url, owner: owner),
              let record = try? JSONDecoder().decode(ClientPolicyRecord.self, from: data) else { return nil }
        return record
    }

    public static func write(_ record: ClientPolicyRecord, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try FileSecurity.writeAtomically(try encoder.encode(record), to: url)
    }

    /// Çalışan süreci (pid) kayıtlı şarta ve derleme numarasına karşı denetler. Canlı XPC bağlantısı ayrıca
    /// `setCodeSigningRequirement` ile (denetim jetonuna bağlı) zorlanır; bu işlev aynı şartı süreç üzerinde ölçer.
    public static func evaluate(pid: Int32, uid: UInt32, against record: ClientPolicyRecord) -> ClientDecision {
        guard record.uid == uid else { return .denied(.uidMismatch) }
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(record.requirement as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return .denied(.invalidRequirement) }

        var guest: SecCode?
        let attributes = [kSecGuestAttributePid: Int(pid)] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &guest) == errSecSuccess, let guest else {
            return .denied(.codeNotFound)
        }
        guard SecCodeCheckValidity(guest, [], requirement) == errSecSuccess else { return .denied(.requirementFailed) }

        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(guest, [], &staticCode) == errSecSuccess, let staticCode,
              let build = BundleSigning.build(of: staticCode), build >= record.build else {
            return .denied(.buildTooLow)
        }
        return .allowed
    }
}

/// Gelen XPC bağlantısını kabul etmeden önce hazırlar. Üretimde `ClientPolicyEnforcer`; testlerde yerine başkası verilir.
public protocol ConnectionPolicy: Sendable {
    func prepare(_ connection: NSXPCConnection) -> Bool
}

/// Her bağlantıda `client.json` yeniden okunur: dosya yok/bozuksa herkes reddedilir. Şart önce
/// `SecRequirementCreateWithString` ile doğrulanır (geçersiz metin `setCodeSigningRequirement`'ta istisna fırlatır),
/// sonra kullanıcı numarası ve derleme numarası denetlenir ve şart bağlantıya yazılır.
public struct ClientPolicyEnforcer: ConnectionPolicy {
    private let file: URL
    private let owner: uid_t

    public init(file: URL, owner: uid_t = 0) {
        self.file = file
        self.owner = owner
    }

    public func prepare(_ connection: NSXPCConnection) -> Bool {
        guard let record = ClientPolicy.load(from: file, owner: owner),
              SigningRequirement.isValid(record.requirement),
              connection.effectiveUserIdentifier == record.uid,
              ClientPolicy.evaluate(pid: connection.processIdentifier, uid: UInt32(connection.effectiveUserIdentifier), against: record) == .allowed
        else { return false }
        // Asıl zorlama: şart bağlantıya yazılır ve her mesajda denetim jetonuna göre doğrulanır (pid yarışı yok).
        connection.setCodeSigningRequirement(record.requirement)
        return true
    }
}

/// Kod imzasından okunanlar.
enum BundleSigning {
    /// `CFBundleVersion` (Info.plist imzayla mühürlüdür). Sayı değilse nil.
    static func build(of code: SecStaticCode) -> Int? {
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let dictionary = information as? [String: Any],
              let plist = dictionary[kSecCodeInfoPList as String] as? [String: Any] else { return nil }
        if let text = plist["CFBundleVersion"] as? String { return Int(text) }
        return (plist["CFBundleVersion"] as? NSNumber)?.intValue
    }

    static func cdhash(of code: SecStaticCode) -> String? {
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let dictionary = information as? [String: Any], let unique = dictionary[kSecCodeInfoUnique as String] as? Data else {
            return nil
        }
        return unique.map { String(format: "%02x", $0) }.joined()
    }

    static func teamIdentifier(of code: SecStaticCode) -> String? {
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let dictionary = information as? [String: Any] else { return nil }
        return dictionary[kSecCodeInfoTeamIdentifier as String] as? String
    }

    static func identifier(of code: SecStaticCode) -> String? {
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let dictionary = information as? [String: Any] else { return nil }
        return dictionary[kSecCodeInfoIdentifier as String] as? String
    }

    /// Bu sürecin kendi ekip kimliği; ad-hoc imzada nil.
    static func selfTeamIdentifier() -> String? {
        var current: SecCode?
        guard SecCodeCopySelf([], &current) == errSecSuccess, let current else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(current, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        return teamIdentifier(of: staticCode)
    }
}
