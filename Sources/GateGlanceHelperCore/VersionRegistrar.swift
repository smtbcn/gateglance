import Foundation
import GateGlanceCore
import Security

public struct BundleInfo: Equatable, Sendable {
    public var identifier: String
    public var cdhash: String
    public var build: Int
    public var teamID: String?
}

public enum RegistrationError: Error, Equatable, Sendable {
    /// Ad-hoc kurulumda kapalı: ekip kimliği olmadan sürüm tanıtılamaz.
    case disabledForAdHoc
    case invalidBundle
    case buildTooLow
    /// Kayıt başka bir kullanıcıya ait: sahibi dışında kimse üzerine yazamaz.
    case ownerMismatch
    case authorizationFailed
    /// Hassas hakkın sistemdeki tanımı yok ya da beklenenden farklı: onay sorulmadı.
    case setupIncomplete
    case storage
    /// Aynı anda yürüyen paket incelemesi sınırda (takılmış incelemeler yuvayı bitene dek tutar).
    case busy

    var wire: WireError {
        switch self {
        case .disabledForAdHoc: return WireError(code: "disabledForAdHoc", message: "Sürüm tanıtma ad-hoc kurulumda kapalı.")
        case .invalidBundle: return WireError(code: "invalidBundle", message: "Paket imzası beklenen ekip ve kimlikle eşleşmiyor.")
        case .buildTooLow: return WireError(code: "buildTooLow", message: "Derleme numarası kayıtlı sürümden düşük.")
        case .ownerMismatch: return WireError(code: "ownerMismatch", message: "İstemci kaydı başka bir kullanıcıya ait.")
        case .authorizationFailed: return WireError(code: "authorizationRequired", message: VPNServiceError.authorizationRequired.message)
        case .setupIncomplete: return WireError(.setupIncomplete)
        case .storage: return WireError(code: "storage", message: "Kayıt yazılamadı.")
        case .busy: return WireError(code: "busy", message: "Başka bir sürüm denetimi sürüyor. Biraz sonra yeniden deneyin.")
        }
    }
}

/// Paketin imzasını verilen şarta göre doğrular; kimlik, cdhash ve derleme numarasını aynı nesneden okur.
public protocol BundleInspector: Sendable {
    func inspect(bundleURL: URL, requirement: String) throws -> BundleInfo
}

/// Önce paketi `BundleWalk` ile gezer (FIFO, soket, aygıt ya da dışarı çıkan bağ varsa inceleme başlamaz), sonra
/// imzayı doğrular. Gezintiden sonra araya konan dosyada takılabilir; bu yüzden `VersionRegistrar` onu zaman sınırlı
/// ve actor dışında çağırır.
public struct SecBundleInspector: BundleInspector {
    /// Yalnız testler: gezintiyle imza incelemesi arasındaki yarışı kurmak için.
    let afterWalk: (@Sendable (URL) -> Void)?

    public init() { afterWalk = nil }

    init(afterWalk: @escaping @Sendable (URL) -> Void) { self.afterWalk = afterWalk }

    public func inspect(bundleURL: URL, requirement requirementText: String) throws -> BundleInfo {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(requirementText as CFString, [], &requirement) == errSecSuccess, let requirement else {
            throw RegistrationError.invalidBundle
        }
        do {
            try BundleWalk.check(bundleURL)
        } catch {
            throw RegistrationError.invalidBundle
        }
        afterWalk?(bundleURL)
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(bundleURL as CFURL, [], &code) == errSecSuccess, let code else {
            throw RegistrationError.invalidBundle
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard SecStaticCodeCheckValidityWithErrors(code, flags, requirement, nil) == errSecSuccess,
              let identifier = BundleSigning.identifier(of: code),
              let cdhash = BundleSigning.cdhash(of: code),
              let build = BundleSigning.build(of: code) else { throw RegistrationError.invalidBundle }
        return BundleInfo(identifier: identifier, cdhash: cdhash, build: build, teamID: BundleSigning.teamIdentifier(of: code))
    }
}

/// Aynı anda yürüyen inceleme sayısı. Yuva inceleme thread'i bitince boşalır; zaman aşımı yuvayı boşaltmaz
/// (takılmış thread iş yapmayı sürdürüyordur).
final class InspectionSlots: @unchecked Sendable {
    private let lock = NSLock()
    private var used = 0
    let limit: Int

    init(limit: Int) { self.limit = max(limit, 1) }

    func acquire() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard used < limit else { return false }
        used += 1
        return true
    }

    func release() {
        lock.lock()
        used -= 1
        lock.unlock()
    }
}

/// Yeni uygulama sürümünü tanıtır: paket ekip + kimlik şartına göre doğrulanır, derleme numarası kayıtlıdan
/// düşükse ya da kayıttaki kullanıcıdan farklı bir kullanıcı çağırıyorsa reddedilir, sistem onayı yardımcıda doğrulanır, sonra `client.json` yeni cdhash ile yazılır.
/// Ad-hoc kurulumda (`teamID == nil`) kapalıdır.
///
/// Paket incelemesi actor dışında, ayrı bir thread'de ve zaman sınırlı yürür: takılan bir inceleme (araya konan FIFO
/// gibi) actor'ı kilitlemez, istek `invalidBundle` ile biter. Eşzamanlı inceleme sayısı sınırlıdır; sınır doluyken
/// yeni istek beklemeden `busy` alır.
public actor VersionRegistrar {
    private let policyFile: URL
    private let owner: uid_t
    private let teamID: String?
    private let inspector: BundleInspector
    private let gate: AuthorizationGate
    private let inspectionTimeout: Duration
    private let slots: InspectionSlots

    public init(
        policyFile: URL, owner: uid_t = 0, teamID: String?, inspector: BundleInspector = SecBundleInspector(), gate: AuthorizationGate,
        inspectionTimeout: Duration = .seconds(30), maxConcurrentInspections: Int = 2
    ) {
        self.policyFile = policyFile
        self.owner = owner
        self.teamID = teamID
        self.inspector = inspector
        self.gate = gate
        self.inspectionTimeout = inspectionTimeout
        slots = InspectionSlots(limit: maxConcurrentInspections)
    }

    /// Tanıtma hizmetinin bağlantı şartı: yalnız ekip + uygulama kimliği. Ad-hoc kurulumda nil (kimse bağlanamaz).
    public nonisolated var connectionRequirement: String? {
        guard let teamID else { return nil }
        return SigningRequirement.requirement(identifier: HelperInstallation.appIdentifier, teamID: teamID, cdhash: nil)
    }

    @discardableResult
    public func register(bundlePath: String, authorization: Data, callerUID: UInt32) async throws -> BundleInfo {
        guard let teamID else { throw RegistrationError.disabledForAdHoc }
        guard let requirementText = SigningRequirement.requirement(identifier: HelperInstallation.appIdentifier, teamID: teamID, cdhash: nil) else {
            throw RegistrationError.invalidBundle
        }
        let url = URL(fileURLWithPath: bundlePath).resolvingSymlinksInPath()
        guard url.pathExtension == "app" else { throw RegistrationError.invalidBundle }
        let info = try await inspect(url, requirement: requirementText)
        guard info.identifier == HelperInstallation.appIdentifier, info.teamID == teamID else { throw RegistrationError.invalidBundle }

        _ = try checkRecord(info: info, callerUID: callerUID)
        let prompt = "GateGlance’in \(info.build) numaralı derlemesi VPN yardımcısını kullanmak istiyor. Yalnız uygulamayı az önce güncellediyseniz onaylayın."
        let approved: Bool
        do {
            approved = try await gate.verify(authorization, right: HelperServiceNames.sensitiveRight, prompt: prompt)
        } catch VPNServiceError.setupIncomplete {
            throw RegistrationError.setupIncomplete
        } catch {
            throw RegistrationError.authorizationFailed
        }
        guard approved else { throw RegistrationError.authorizationFailed }
        // Onay beklenirken kayıt değişmiş olabilir: yeniden denetlenir.
        let recordUID = try checkRecord(info: info, callerUID: callerUID)
        guard let requirement = SigningRequirement.requirement(identifier: info.identifier, teamID: teamID, cdhash: info.cdhash) else {
            throw RegistrationError.invalidBundle
        }
        do {
            try ClientPolicy.write(ClientPolicyRecord(requirement: requirement, uid: recordUID, build: info.build), to: policyFile)
        } catch {
            throw RegistrationError.storage
        }
        return info
    }

    /// İncelemeyi ayrı bir thread'de koşar; süre dolarsa `invalidBundle`. Geç gelen sonuç yok sayılır.
    private nonisolated func inspect(_ url: URL, requirement: String) async throws -> BundleInfo {
        guard slots.acquire() else { throw RegistrationError.busy }
        let inspector = self.inspector
        let slots = self.slots
        let timeout = inspectionTimeout
        return try await withCheckedThrowingContinuation { continuation in
            let once = TimedResume(continuation)
            let thread = Thread {
                defer { slots.release() }
                once.resume(Result { try inspector.inspect(bundleURL: url, requirement: requirement) })
            }
            thread.name = "gateglance.inceleme"
            once.expire(after: timeout, with: RegistrationError.invalidBundle)
            thread.start()
        }
    }

    /// Var olan kayıttaki kullanıcı değişmez: çağıran farklıysa reddedilir. Dosya var ama okunamıyorsa
    /// ilk kayıt sayılmaz; onarım kurulum betiğiyle (sudo) yapılır.
    private func checkRecord(info: BundleInfo, callerUID: UInt32) throws -> UInt32 {
        guard let current = ClientPolicy.load(from: policyFile, owner: owner) else {
            guard !FileSecurity.exists(policyFile.path) else { throw RegistrationError.storage }
            return callerUID
        }
        guard current.uid == callerUID else { throw RegistrationError.ownerMismatch }
        guard info.build >= current.build else { throw RegistrationError.buildTooLow }
        return current.uid
    }
}
