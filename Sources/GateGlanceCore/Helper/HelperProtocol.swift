import Foundation

/// Mach hizmeti adları. Ayrı bir hizmet yalnız sürüm tanıtma içindir.
public enum HelperServiceNames {
    public static let main = "com.smtbcn.gateglance.helper"
    public static let registration = "com.smtbcn.gateglance.helper.tanit"
    /// Hassas işlemlerin Authorization Services hakkı. Tanımını 1c kurulum betiği yazar; beklenen değerler
    /// `SensitiveRightDefinition.expected` (GateGlanceHelperCore) içindedir, yardımcı başka tanımla hakkı kullanmaz.
    public static let sensitiveRight = "com.smtbcn.gateglance.hassas"
}

/// Uygulamanın yardımcıya çağırdığı XPC arayüzü (liste, kaydet, sil, aç, kapat, zorlaKapat, durum, durumuYenile, bilgi).
/// Yanıtlar JSON `Reply<...>` taşır. Şifre yalnız `saveProfile` ile içeri girer; hiçbir yanıt şifre taşımaz
/// (yanıt tiplerinde şifre alanı yoktur).
@objc public protocol HelperXPC {
    func listProfiles(reply: @escaping (Data) -> Void)
    /// `profile`: JSON `VPNProfile`. `password`: ham bayt, boşsa kayıtlı şifre korunur.
    /// `authorization`: Authorization Services dış biçimi (32 bayt); hassas işlemlerde gerekir.
    func saveProfile(_ profile: Data, password: Data?, authorization: Data?, reply: @escaping (Data) -> Void)
    func deleteProfile(_ id: String, reply: @escaping (Data) -> Void)
    func connect(_ id: String, reply: @escaping (Data) -> Void)
    func disconnect(reply: @escaping (Data) -> Void)
    func forceClose(reply: @escaping (Data) -> Void)
    func currentStatus(reply: @escaping (Data) -> Void)
    func refreshStatus(reply: @escaping (Data) -> Void)
    /// JSON `HelperInfo`: kasa anahtarı türü gibi gizli olmayan bilgiler.
    func helperInfo(reply: @escaping (Data) -> Void)
}

/// Yardımcının uygulamaya durum bildirdiği geri çağrı arayüzü.
@objc public protocol HelperClientXPC {
    /// JSON `TunnelStatus`.
    func statusChanged(_ status: Data)
}

/// Yalnız sürüm tanıtma hizmeti: ekip + kimlik şartı dışında hiçbir şey sunmaz.
@objc public protocol HelperRegistrationXPC {
    /// `bundlePath`: uygulama paketinin yolu. `authorization`: sistem onayının dış biçimi.
    func register(bundlePath: String, authorization: Data, reply: @escaping (Data) -> Void)
}

/// Yardımcının kurulum yerleri. Kurulum betiği (1c) bu yolları kullanır; uygulama kurulu olup olmadığına bakar.
public enum HelperInstallation {
    public static let toolDirectory = "/Library/PrivilegedHelperTools/GateGlance"
    public static let helperBinary = toolDirectory + "/gateglance-helper"
    public static let launchDaemonPlist = "/Library/LaunchDaemons/\(HelperServiceNames.main).plist"
    public static let appIdentifier = "com.smtbcn.gateglance"
    public static let helperIdentifier = "com.smtbcn.gateglance.helper"

    /// Yardımcı ikilisi ve LaunchDaemon tanımı yerinde mi (çalışıp çalışmadığına bakmaz).
    public static func isInstalled(fileManager: FileManager = .default) -> Bool {
        fileManager.isExecutableFile(atPath: helperBinary) && fileManager.fileExists(atPath: launchDaemonPlist)
    }
}
