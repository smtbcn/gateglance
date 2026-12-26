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

    var wire: WireError {
        switch self {
        case .disabledForAdHoc: return WireError(code: "disabledForAdHoc", message: "Sürüm tanıtma ad-hoc kurulumda kapalı.")
        case .invalidBundle: return WireError(code: "invalidBundle", message: "Paket imzası beklenen ekip ve kimlikle eşleşmiyor.")
        case .buildTooLow: return WireError(code: "buildTooLow", message: "Derleme numarası kayıtlı sürümden düşük.")
        case .ownerMismatch: return WireError(code: "ownerMismatch", message: "İstemci kaydı başka bir kullanıcıya ait.")
        case .authorizationFailed: return WireError(code: "authorizationRequired", message: VPNServiceError.authorizationRequired.message)
        case .setupIncomplete: return WireError(.setupIncomplete)
        case .storage: return WireError(code: "storage", message: "Kayıt yazılamadı.")
        }
    }
}

/// Paketin imzasını verilen şarta göre doğrular; kimlik, cdhash ve derleme numarasını aynı nesneden okur.
public protocol BundleInspector: Sendable {
    func inspect(bundleURL: URL, requirement: String) throws -> BundleInfo
}

public struct SecBundleInspector: BundleInspector {
    public init() {}

    public func inspect(bundleURL: URL, requirement requirementText: String) throws -> BundleInfo {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(requirementText as CFString, [], &requirement) == errSecSuccess, let requirement else {
            throw RegistrationError.invalidBundle
        }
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

/// Yeni uygulama sürümünü tanıtır: paket ekip + kimlik şartına göre doğrulanır, derleme numarası kayıtlıdan
/// düşükse ya da kayıttaki kullanıcıdan farklı bir kullanıcı çağırıyorsa reddedilir, sistem onayı yardımcıda doğrulanır, sonra `client.json` yeni cdhash ile yazılır.
/// Ad-hoc kurulumda (`teamID == nil`) kapalıdır.
public actor VersionRegistrar {
    private let policyFile: URL
    private let owner: uid_t
    private let teamID: String?
    private let inspector: BundleInspector
    private let gate: AuthorizationGate

    public init(policyFile: URL, owner: uid_t = 0, teamID: String?, inspector: BundleInspector = SecBundleInspector(), gate: AuthorizationGate) {
        self.policyFile = policyFile
        self.owner = owner
        self.teamID = teamID
        self.inspector = inspector
        self.gate = gate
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
        let info = try inspector.inspect(bundleURL: url, requirement: requirementText)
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
