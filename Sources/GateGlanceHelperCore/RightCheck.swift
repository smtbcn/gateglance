import Darwin
import Foundation
import GateGlanceCore

/// Yardımcı ikilisinin komut satırı. Argümansız çağrı servistir (launchd böyle başlatır; yollar sabit, root ister).
/// İki denetim kipi salt okunurdur: hiçbir şey yazmaz, XPC hizmeti açmaz, onay sormaz, root olmadan da çalışır.
public enum HelperCommand: Equatable, Sendable {
    case service
    /// `--hak-denetle`: authorizationdb'deki onay hakkını (`AuthorizationRightGet`) yardımcının kuralıyla denetler.
    case checkInstalledRight
    /// `--hak-denetle-dosya <yol>`: plist dosyasındaki tanımı aynı kuralla denetler. Sudo'suz deneme kipinde gerçek
    /// authorizationdb olmadığı için vardır.
    case checkRightFile(String)
    case invalid

    /// Kullanım hatası (`EX_USAGE`): hiçbir şey yapılmaz.
    public static let usageExitCode: Int32 = 64
    /// Servis kipi root olmadan çağrıldı (`EX_CONFIG`).
    public static let notRootExitCode: Int32 = 78

    /// Program adı çıkarılmış argümanlar. Yalnız tam bu üç biçim kabul edilir.
    public static func parse(_ arguments: [String]) -> HelperCommand {
        switch arguments.count {
        case 0:
            return .service
        case 1 where arguments[0] == "--hak-denetle":
            return .checkInstalledRight
        case 2 where arguments[0] == "--hak-denetle-dosya" && !arguments[1].isEmpty:
            return .checkRightFile(arguments[1])
        default:
            return .invalid
        }
    }
}

/// Hak denetiminin sonucu; ikilinin çıkış kodudur. Kurulum betiği bu kodlara göre durur.
public enum RightCheckResult: Int32, Sendable {
    case acceptable = 0
    case missing = 3
    case unacceptable = 4

    public var exitCode: Int32 { rawValue }

    init(_ definition: [String: Any]?) {
        guard let definition else {
            self = .missing
            return
        }
        self = SensitiveRightDefinition.isAcceptable(definition) ? .acceptable : .unacceptable
    }
}

public enum RightCheck {
    /// Dosya kipinde okunacak en büyük boyut. Hak tanımı birkaç yüz bayttır; daha büyüğü okunmadan reddedilir.
    public static let fileSizeLimit = 64 * 1024

    /// Hak tanımı okunamazsa (yoksa) `.missing`.
    public static func installed(
        right: String = HelperServiceNames.sensitiveRight,
        read: (String) -> [String: Any]? = SensitiveRightDefinition.current(of:)
    ) -> RightCheckResult {
        RightCheckResult(read(right))
    }

    /// Dosya yoksa `.missing`. Simge bağı, düz dosya olmayan (klasör, FIFO, aygıt), sınırdan büyük, plist ya da sözlük
    /// olmayan içerik `.unacceptable`. Root iken de zararsızdır: yalnız okur, içerik hiçbir yere yazılmaz ya da basılmaz,
    /// FIFO açarken beklemez.
    public static func file(atPath path: String, sizeLimit: Int = fileSizeLimit) -> RightCheckResult {
        let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return errno == ENOENT ? .missing : .unacceptable }
        defer { Darwin.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size <= off_t(sizeLimit) else {
            return .unacceptable
        }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        // Okurken büyüyen dosya da sınırı aşamaz.
        while data.count <= sizeLimit {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count < 0 {
                if errno == EINTR { continue }
                return .unacceptable
            }
            if count == 0 { break }
            data.append(buffer, count: count)
        }
        guard data.count <= sizeLimit,
              let definition = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
        else { return .unacceptable }
        return RightCheckResult(definition)
    }
}
