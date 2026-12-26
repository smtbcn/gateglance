import Foundation
import GateGlanceCore
import Security

/// root'a ait `client.json`: hangi istemci yardımcıyı çağırabilir.
public struct ClientPolicyRecord: Codable, Equatable, Sendable {
    /// `identifier "…" [and anchor apple generic and certificate leaf[subject.OU] = "…"] and cdhash H"…"`.
    public var requirement: String
    /// Çağırabilen kullanıcı numarası.
    public var uid: UInt32
    /// Kayıtlı uygulama sürümünün derleme numarası. Yalnız sürüm tanıtmada eski derlemeyi reddetmek için kullanılır
    /// (`VersionRegistrar`); bağlantı denetiminde kullanılmaz: şart cdhash içerdiği için eski derleme zaten reddedilir.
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
    /// `client.json` yok, bozuk ya da izinleri yanlış.
    case missingRecord
    case invalidRequirement
    /// Şart tek bir derlemenin cdhash'ine sabitlenmemiş.
    case requirementNotPinned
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

    /// Bağlantının kabul kararı: kayıt var, şart geçerli ve cdhash'e sabitlenmiş, bağlanan kullanıcı kayıttaki.
    /// Süreç ölçülmez (pid, diskteki kod, derleme numarası): istemcinin kodu iletinin denetim belirtecine bağlı
    /// `setCodeSigningRequirement` ile denetlenir. Pid ile ölçüm hem yarışa açıktı hem de ikilisinin yerine FIFO konan
    /// bir süreç `SecCodeCopyGuestWithAttributes`'ı sonsuza dek bekletip sırayla çalışan kabul yolunu kilitliyordu.
    public static func decide(_ record: ClientPolicyRecord?, effectiveUID: uid_t) -> ClientDecision {
        guard let record else { return .denied(.missingRecord) }
        guard SigningRequirement.isValid(record.requirement) else { return .denied(.invalidRequirement) }
        guard SigningRequirement.isPinned(record.requirement) else { return .denied(.requirementNotPinned) }
        guard record.uid == UInt32(effectiveUID) else { return .denied(.uidMismatch) }
        return .allowed
    }
}

/// Gelen XPC bağlantısını kabul etmeden önce hazırlar. Üretimde `ClientPolicyEnforcer`; testlerde yerine başkası verilir.
public protocol ConnectionPolicy: Sendable {
    func prepare(_ connection: NSXPCConnection) -> Bool
}

/// Her bağlantıda `client.json` yeniden okunur: dosya yok/bozuksa herkes reddedilir. Karar `ClientPolicy.decide` ile
/// verilir (geçerli metin: `setCodeSigningRequirement` geçersiz metinde istisna fırlatır), sonra şart bağlantıya yazılır.
public struct ClientPolicyEnforcer: ConnectionPolicy {
    private let file: URL
    private let owner: uid_t

    public init(file: URL, owner: uid_t = 0) {
        self.file = file
        self.owner = owner
    }

    public func prepare(_ connection: NSXPCConnection) -> Bool {
        let record = ClientPolicy.load(from: file, owner: owner)
        guard ClientPolicy.decide(record, effectiveUID: connection.effectiveUserIdentifier) == .allowed, let record else { return false }
        // Zorlama: şart bağlantıya yazılır ve her iletide denetim belirtecine göre doğrulanır (pid yarışı yok).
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
