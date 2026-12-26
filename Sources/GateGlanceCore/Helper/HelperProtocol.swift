import Foundation

/// Mach hizmeti adları. Ayrı bir hizmet yalnız sürüm tanıtma içindir.
public enum HelperServiceNames {
    public static let main = "com.smtbcn.gateglance.helper"
    public static let registration = "com.smtbcn.gateglance.helper.tanit"
    /// Hassas işlemlerin Authorization Services hakkı. Tanımını 1c kurulum betiği yazar; beklenen değerler
    /// `SensitiveRightDefinition.expected` (GateGlanceHelperCore) içindedir, yardımcı başka tanımla hakkı kullanmaz.
    public static let sensitiveRight = "com.smtbcn.gateglance.hassas"
}

/// Uygulamanın yardımcıya çağırdığı XPC arayüzü: VPN (liste, kaydet, sil, aç, kapat, zorlaKapat, durum, durumuYenile,
/// bilgi) ve SSH sunucuları (liste, kaydet, sil, kip, erişim, giriş sırrı). Yanıtlar JSON `Reply<...>` taşır.
///
/// - VPN şifresi yalnız `saveProfile` ile içeri girer ve hiçbir yanıtta dönmez.
/// - SSH sırları yalnız `saveServer` ile, ham bayt olarak içeri girer; JSON'a konmaz.
/// - Yanıtında sır taşıyan tek çağrı `loginSecret`: yalnız Şifresiz, erişimi açık ve sunucu anahtarı onaylı sunucu
///   için, ham bayt olarak. Başka hiçbir yanıt tipinde sır alanı yoktur.
@objc public protocol HelperXPC {
    func listProfiles(reply: @escaping (Data) -> Void)
    /// `profile`: JSON `VPNProfile`. `password`: ham bayt (`Secret.wipingCopy()`), boşsa kayıtlı şifre korunur.
    /// `authorization`: Authorization Services dış biçimi (32 bayt); hassas işlemlerde gerekir.
    func saveProfile(_ profile: Data, password: NSData?, authorization: Data?, reply: @escaping (Data) -> Void)
    func deleteProfile(_ id: String, reply: @escaping (Data) -> Void)
    func connect(_ id: String, reply: @escaping (Data) -> Void)
    func disconnect(reply: @escaping (Data) -> Void)
    func forceClose(reply: @escaping (Data) -> Void)
    func currentStatus(reply: @escaping (Data) -> Void)
    func refreshStatus(reply: @escaping (Data) -> Void)
    /// JSON `HelperInfo`: kasa anahtarı türü gibi gizli olmayan bilgiler.
    func helperInfo(reply: @escaping (Data) -> Void)

    // MARK: SSH sunucuları

    /// JSON `Reply<[SSHServerEntry]>`: sunucular ve hangi sırların kayıtlı olduğu (değerleri değil).
    func listServers(reply: @escaping (Data) -> Void)
    /// `server`: JSON `SSHServer`. `changes`: JSON `WireCredentialChanges`. Sırlar ham bayt; yalnız `set` olanlar dolu.
    /// `authorization`: Authorization Services dış biçimi (32 bayt); onay gereken değişiklikte.
    func saveServer(
        _ server: Data, changes: Data, password: NSData?, privateKey: NSData?, passphrase: NSData?,
        authorization: Data?, reply: @escaping (Data) -> Void
    )
    func deleteServer(_ id: String, reply: @escaping (Data) -> Void)
    /// `mode`: `SSHMode` ham değeri. Şifresiz yapmak onay ister.
    func setServerMode(_ id: String, mode: String, authorization: Data?, reply: @escaping (Data) -> Void)
    /// Açmak onay ister, kapatmak istemez.
    func setServerAccess(_ id: String, enabled: Bool, authorization: Data?, reply: @escaping (Data) -> Void)
    /// İlk değer JSON `Reply<Empty>` (hata ya da tamam); sonrakiler ham sırlar (şifre, özel anahtar, anahtar parolası).
    /// Hata yanıtında sır baytları hep boştur.
    func loginSecret(_ id: String, reply: @escaping (Data, NSData?, NSData?, NSData?) -> Void)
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
