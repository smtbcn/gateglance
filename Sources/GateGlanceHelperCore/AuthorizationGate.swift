import Foundation
import GateGlanceCore
import Security

/// Hassas işlemlerin sistem onayını yardımcıda doğrular. Onay yalnız uygulamada sorulsaydı,
/// uygulamanın yerine geçen bir istemci onu atlardı.
public protocol AuthorizationGate: Sendable {
    /// `externalForm`: uygulamanın `AuthorizationMakeExternalForm` ile verdiği 32 bayt.
    /// `prompt`: onay penceresinde görünen, hangi işlemin onaylandığını söyleyen metin.
    /// Hakkın sistemdeki tanımı yoksa ya da beklenenden farklıysa onay sorulmadan `VPNServiceError.setupIncomplete` atar.
    func verify(_ externalForm: Data?, right: String, prompt: String) async throws -> Bool
}

/// Hassas hakkın authorizationdb'deki tanımı. Beklenen değerler yalnız burada durur; kurulum betiği
/// aynı değerleri yazar (`propertyList`), yardımcı hakkı kullanmadan önce tanımı bunlarla karşılaştırır.
public enum SensitiveRightDefinition {
    /// Tanımdaki bir değer. Plist tipleri ayrı tutulur: `false` ile `0`, `"0"` ile `0` aynı sayılmaz.
    public enum Value: Equatable, Sendable {
        case string(String)
        case bool(Bool)
        case integer(Int64)

        init?(plistValue value: Any) {
            if let number = value as? NSNumber {
                if CFGetTypeID(number) == CFBooleanGetTypeID() {
                    self = .bool(number.boolValue)
                } else if CFNumberIsFloatType(number) {
                    return nil
                } else {
                    self = .integer(number.int64Value)
                }
                return
            }
            guard let string = value as? String else { return nil }
            self = .string(string)
        }

        var propertyListValue: Any {
            switch self {
            case .string(let value): return value
            case .bool(let value): return value
            case .integer(let value): return value
            }
        }
    }

    /// Her işlem ayrı onaylanır (`timeout` 0, `shared` false); onayı yalnız yönetici grubundan bir kullanıcı verir
    /// (`class` user, `group` admin); root çağıran da onaysız geçemez (`allow-root` false).
    public static let expected: [String: Value] = [
        "class": .string("user"),
        "group": .string("admin"),
        "shared": .bool(false),
        "timeout": .integer(0),
        "allow-root": .bool(false),
    ]

    /// Sistemin her kullanıcı kuralına kendiliğinden eklediği anahtarlar: yalnız bu (varsayılan) değerlerle kabul edilir.
    static let systemDefaults: [String: Value] = [
        "authenticate-user": .bool(true),
        "session-owner": .bool(false),
    ]

    /// Kuralın sonucunu değiştirmeyen kayıt bilgileri: değerlerine bakılmaz.
    static let metadataKeys: Set<String> = ["comment", "created", "modified", "version"]

    /// authd'nin hakkı yazan programı anlatmak için eklediği alanlar: `identifier` o programın imza kimliği,
    /// `requirement` imza şartının metni (`SecRequirementCopyString`; Security/OSX/authd/rule.c, `rule_copy_to_cfobject`).
    /// Kurulum `/usr/bin/security` ile yazdığı için kurulu hakta ikisi de bulunur (`com.apple.security`). Onayı kimin
    /// vereceğini değiştirmezler; değerleri zorunlu tutulmaz ama yalnız metin olabilirler.
    static let writerKeys: Set<String> = ["identifier", "requirement"]

    /// Kurulum betiğinin `security authorizationdb write` ile yazacağı sözlük.
    public static var propertyList: [String: Any] { expected.mapValues(\.propertyListValue) }

    /// Tanım tam olarak beklenen kuralı mı veriyor? Saf işlev: sözlüğe bakar, sisteme dokunmaz.
    /// Reddedilenler: tanım yok; beklenen anahtarlardan biri eksik (eksik `timeout`/`shared` varsayılana bırakılmaz),
    /// farklı tipte ya da farklı değerde; sistem varsayılanı farklı değerde; yazar alanı (`identifier`, `requirement`)
    /// metin değil; bilinmeyen anahtar (`rule`, `mechanisms`, `entitled`, `default-prompt` gibi kuralı ya da onay
    /// penceresini değiştirebilenler dahil).
    public static func isAcceptable(_ definition: [String: Any]?) -> Bool {
        guard let definition else { return false }
        for (key, value) in expected {
            guard let found = definition[key], Value(plistValue: found) == value else { return false }
        }
        for (key, found) in definition where expected[key] == nil {
            if metadataKeys.contains(key) { continue }
            if writerKeys.contains(key) {
                guard case .string? = Value(plistValue: found) else { return false }
                continue
            }
            if let value = systemDefaults[key] {
                guard Value(plistValue: found) == value else { return false }
                continue
            }
            // Parola deneme sayısı: sistem kendisi ekler (10000); kuralı gevşetmez, yalnız pozitif tam sayı olmalı.
            if key == "tries", case .integer(let count)? = Value(plistValue: found), count > 0 { continue }
            return false
        }
        return true
    }

    /// authorizationdb'den salt okuma (`AuthorizationRightGet`). Tanım yoksa ya da okunamazsa nil.
    public static func current(of right: String) -> [String: Any]? {
        var definition: CFDictionary?
        guard AuthorizationRightGet(right, &definition) == errAuthorizationSuccess, let definition else { return nil }
        return definition as? [String: Any]
    }
}

/// Authorization Services ile doğrular. Onay penceresini yardımcının isteğiyle sistem gösterir: hak `timeout=0`
/// ve `shared=false` olduğu için uygulamada önceden alınmış bir onay burada geçmez, her işlem ayrıca onaylanır.
/// Uygulamanın dış biçimi yalnız pencerenin hangi oturumda açılacağını belirler.
public struct SystemAuthorizationGate: AuthorizationGate {
    private let interactive: Bool
    private var readDefinition: @Sendable (String) -> [String: Any]? = { SensitiveRightDefinition.current(of: $0) }

    /// `interactive: false`: pencere açılmaz, onay gerekiyorsa reddedilir (testler).
    public init(interactive: Bool = true) {
        self.interactive = interactive
    }

    /// Testler: hak tanımını sistem yerine verilen işlevden okuyan kopya.
    func readingDefinition(_ reader: @escaping @Sendable (String) -> [String: Any]?) -> SystemAuthorizationGate {
        var copy = self
        copy.readDefinition = reader
        return copy
    }

    /// Pencere açıkken bekler; çağıran aktörü tıkamasın diye ayrı bir kuyrukta çalışır (bu sırada VPN kapatılabilir).
    /// Hak tanımı formdan önce denetlenir: tanımsız hak sistemin varsayılan kuralına düşer, o yüzden hiç kullanılmaz.
    public func verify(_ externalForm: Data?, right: String, prompt: String) async throws -> Bool {
        let interactive = self.interactive
        let readDefinition = self.readDefinition
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                guard SensitiveRightDefinition.isAcceptable(readDefinition(right)) else {
                    continuation.resume(throwing: VPNServiceError.setupIncomplete)
                    return
                }
                guard let externalForm, externalForm.count == MemoryLayout<AuthorizationExternalForm>.size else {
                    continuation.resume(returning: false)
                    return
                }
                continuation.resume(returning: Self.check(externalForm, right: right, prompt: prompt, interactive: interactive))
            }
        }
    }

    private static func check(_ externalForm: Data, right: String, prompt: String, interactive: Bool) -> Bool {
        var form = AuthorizationExternalForm()
        withUnsafeMutableBytes(of: &form) { target in
            externalForm.withUnsafeBytes { target.copyMemory(from: $0) }
        }
        var reference: AuthorizationRef?
        guard AuthorizationCreateFromExternalForm(&form, &reference) == errAuthorizationSuccess, let reference else { return false }
        defer { AuthorizationFree(reference, []) }

        var flags: AuthorizationFlags = [.extendRights]
        if interactive { flags.insert(.interactionAllowed) }
        var text = Array(prompt.utf8)
        let length = text.count
        return right.withCString { rightName in
            kAuthorizationEnvironmentPrompt.withCString { promptName in
                text.withUnsafeMutableBytes { bytes in
                    var item = AuthorizationItem(name: rightName, valueLength: 0, value: nil, flags: 0)
                    var promptItem = AuthorizationItem(name: promptName, valueLength: length, value: bytes.baseAddress, flags: 0)
                    return withUnsafeMutablePointer(to: &item) { itemPointer in
                        withUnsafeMutablePointer(to: &promptItem) { promptPointer in
                            var rights = AuthorizationRights(count: 1, items: itemPointer)
                            var environment = AuthorizationEnvironment(count: 1, items: promptPointer)
                            return AuthorizationCopyRights(reference, &rights, &environment, flags, nil) == errAuthorizationSuccess
                        }
                    }
                }
            }
        }
    }
}
