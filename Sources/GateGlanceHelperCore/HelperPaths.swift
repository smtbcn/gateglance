import Foundation
import GateGlanceCore

/// Yardımcının dokunduğu tüm yollar. Sistem erişimi bu yapı üzerinden yapılır; testler geçici klasör verir.
/// Üretim değerleri sabittir: ortam değişkeni ya da argümanla değiştirilemez.
public struct HelperPaths: Sendable {
    /// Kasa, anahtar, politika, günlük ve pid dosyalarının klasörü (0700, root).
    public let supportDir: URL
    /// root'a ait kopyaların klasörü (openfortivpn, OpenSSL modülleri, CA paketi, boş sertifika klasörü).
    public let toolDir: URL

    public init(supportDir: URL, toolDir: URL) {
        self.supportDir = supportDir
        self.toolDir = toolDir
    }

    public var vaultFile: URL { supportDir.appendingPathComponent("vault.bin") }
    public var keyFile: URL { supportDir.appendingPathComponent("vault.key") }
    public var clientPolicyFile: URL { supportDir.appendingPathComponent("client.json") }
    public var logFile: URL { supportDir.appendingPathComponent("tunnel.log") }
    public var pidFile: URL { supportDir.appendingPathComponent("tunnel.pid") }
    /// Bağlantı anında yazılan ayar dosyaları (0600, okununca silinir).
    public var runDir: URL { supportDir.appendingPathComponent("run", isDirectory: true) }

    public var openfortivpn: String { toolDir.appendingPathComponent("openfortivpn").path }
    public var opensslModules: String { toolDir.appendingPathComponent("ossl-modules").path }
    public var caFile: String { toolDir.appendingPathComponent("cert.pem").path }
    /// root'a ait boş klasör: OpenSSL'in derlemeye gömülü, kullanıcının yazabildiği sertifika klasörünün yerine geçer.
    public var certDir: String { toolDir.appendingPathComponent("certs").path }

    public static let production = HelperPaths(
        supportDir: URL(fileURLWithPath: "/Library/Application Support/GateGlance", isDirectory: true),
        toolDir: URL(fileURLWithPath: HelperInstallation.toolDirectory, isDirectory: true)
    )
}
