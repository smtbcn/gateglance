import Foundation

/// Sürüm tanıtma isteğinin sonucu (başarıda hata yok).
public enum HelperRegistrationError: Error, Equatable, Sendable {
    /// Yardımcı ad-hoc imzalı kurulmuş: sürüm tanıtma kapalı, yeniden kurulum gerekir.
    case disabledForAdHoc
    /// Paketin imzası beklenen ekip ve uygulama kimliğiyle eşleşmiyor.
    case invalidBundle
    /// Derleme numarası kayıtlı sürümden düşük.
    case buildTooLow
    /// Yardımcı başka bir kullanıcı için kayıtlı.
    case ownerMismatch
    /// Sistem onayı verilmedi ya da doğrulanamadı.
    case authorizationRequired
    /// Hassas hakkın sistemdeki tanımı eksik ya da farklı: onay sorulmadı.
    case setupIncomplete
    /// Yardımcı kaydı yazamadı ya da mevcut kayıt okunamıyor.
    case storage
    /// Yardımcıda başka sürüm denetimleri sürüyor.
    case busy
    /// Yardımcı süre içinde yanıt vermedi (onay penceresi açık kalmış olabilir).
    case timedOut
    /// Yanıt veren tarafın imzası yardımcının şartını sağlamıyor: yanıt kabul edilmedi.
    case helperNotTrusted
    case helperUnavailable

    public var message: String {
        switch self {
        case .disabledForAdHoc: return "Sürüm tanıtma ad-hoc kurulumda kapalı. Yardımcıyı yeniden kurun."
        case .invalidBundle: return "Uygulamanın imzası beklenen ekip ve kimlikle eşleşmiyor."
        case .buildTooLow: return "Bu derleme kayıtlı sürümden eski."
        case .ownerMismatch: return "Yardımcı başka bir kullanıcı için kurulmuş."
        case .authorizationRequired: return "Sistem onayı verilmedi."
        case .setupIncomplete: return VPNServiceError.setupIncomplete.message
        case .storage: return "Yardımcı kaydı yazamadı. Yardımcıyı yeniden kurun."
        case .busy: return "Yardımcıda başka bir sürüm denetimi sürüyor. Biraz sonra yeniden deneyin."
        case .timedOut: return "Yardımcı zamanında yanıt vermedi."
        case .helperNotTrusted: return "Yardımcının imzası beklenenle eşleşmiyor; yanıtı kabul edilmedi."
        case .helperUnavailable: return "Yardımcıya ulaşılamadı."
        }
    }

    /// Tanıtma hizmetinin hata kodları (`RegistrationError.wire`). Bilinmeyen kod `helperUnavailable` olur.
    init(wire: WireError) {
        switch wire.code {
        case "disabledForAdHoc": self = .disabledForAdHoc
        case "invalidBundle": self = .invalidBundle
        case "buildTooLow": self = .buildTooLow
        case "ownerMismatch": self = .ownerMismatch
        case "authorizationRequired": self = .authorizationRequired
        case "setupIncomplete": self = .setupIncomplete
        case "storage": self = .storage
        case "busy": self = .busy
        default: self = .helperUnavailable
        }
    }
}

/// Tek sonuçlu bekleyiş: yanıt, bağlantı hatası ve zaman aşımından ilk gelen kazanır.
private final class FirstResult: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?

    init(_ continuation: CheckedContinuation<Void, Error>) { self.continuation = continuation }

    func finish(_ result: Result<Void, Error>) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(with: result)
    }
}

/// Yeni uygulama sürümünü yardımcının tanıtma hizmetine (`HelperServiceNames.registration`) bildirir.
/// Her istek için ayrı bağlantı açılır ve iş bitince kapatılır. Bağlantıya yardımcının imza şartı yazılır: XPC gelen
/// her iletiyi bu şarta göre denetler, şartı sağlamayan taraftan gelen yanıt yerine `helperNotTrusted` döner.
/// Giden istek bu denetimden geçmez; hizmet adı `.privileged` ile sistem alanında aranır ve o adı yalnız root kaydedebilir.
public final class HelperRegistrationClient: @unchecked Sendable {
    /// Onay penceresi açıkken kullanıcı bekleyebilir; süre buna göre uzundur (diğer onaylı çağrılarla aynı, sonlu).
    public static let defaultTimeout: Duration = HelperCallTimeouts.standard.approval

    private let makeConnection: @Sendable () -> NSXPCConnection?
    private let requirement: String?
    private let timeout: Duration

    /// Developer ID ile imzalı yardımcının şartı: yardımcı kimliği + ekip. Ekip kimliği geçersizse nil.
    public static func helperRequirement(teamID: String) -> String? {
        SigningRequirement.requirement(identifier: HelperInstallation.helperIdentifier, teamID: teamID, cdhash: nil)
    }

    /// Üretim: mach hizmetine bağlanır. Şart zorunludur; metni geçersizse nil.
    public convenience init?(
        machServiceName: String = HelperServiceNames.registration, helperRequirement: String,
        timeout: Duration = HelperRegistrationClient.defaultTimeout
    ) {
        self.init(
            makeConnection: { NSXPCConnection(machServiceName: machServiceName, options: .privileged) },
            helperRequirement: helperRequirement, timeout: timeout
        )
    }

    /// Testler: bağlantıyı fabrika verir (anonim dinleyici). `helperRequirement` nil ise imza denetlenmez.
    init?(makeConnection: @escaping @Sendable () -> NSXPCConnection?, helperRequirement: String?, timeout: Duration) {
        if let helperRequirement, !SigningRequirement.isValid(helperRequirement) { return nil }
        self.makeConnection = makeConnection
        requirement = helperRequirement
        self.timeout = timeout
    }

    /// `bundlePath`: tanıtılacak uygulama paketi. `authorization`: sistem onayının dış biçimi (32 bayt).
    /// Başarıda döner; hata olarak yalnız `HelperRegistrationError` atar.
    public func register(bundlePath: String, authorization: Data) async throws {
        guard let connection = makeConnection() else { throw HelperRegistrationError.helperUnavailable }
        if let requirement { connection.setCodeSigningRequirement(requirement) }
        connection.remoteObjectInterface = NSXPCInterface(with: HelperRegistrationXPC.self)
        connection.resume()
        defer { connection.invalidate() }

        let timeout = self.timeout
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let first = FirstResult(continuation)
            let proxy = connection.remoteObjectProxyWithErrorHandler { error in
                let code = (error as NSError).code
                let untrusted = (error as NSError).domain == NSCocoaErrorDomain && code == NSXPCConnectionCodeSigningRequirementFailure
                first.finish(.failure(untrusted ? HelperRegistrationError.helperNotTrusted : HelperRegistrationError.helperUnavailable))
            }
            guard let remote = proxy as? HelperRegistrationXPC else {
                first.finish(.failure(HelperRegistrationError.helperUnavailable))
                return
            }
            let nanoseconds = timeout.components.seconds * 1_000_000_000 + timeout.components.attoseconds / 1_000_000_000
            let deadline = DispatchTime.now() + .nanoseconds(Int(max(nanoseconds, 0)))
            DispatchQueue.global().asyncAfter(deadline: deadline) { first.finish(.failure(HelperRegistrationError.timedOut)) }
            remote.register(bundlePath: bundlePath, authorization: authorization) { data in
                first.finish(Self.decode(data))
            }
        }
    }

    static func decode(_ data: Data) -> Result<Void, Error> {
        guard let reply = try? JSONDecoder().decode(Reply<Empty>.self, from: data) else {
            return .failure(HelperRegistrationError.helperUnavailable)
        }
        if let error = reply.error { return .failure(HelperRegistrationError(wire: error)) }
        return reply.value == nil ? .failure(HelperRegistrationError.helperUnavailable) : .success(())
    }
}
