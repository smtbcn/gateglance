import Darwin
import Foundation

/// İmza incelemesinden önce paketin içini sınırlı biçimde gezer. Yalnız düz dosya, klasör ve paket içini gösteren
/// göreli bağ kabul edilir. FIFO, soket ya da aygıt varsa imza incelemesi hiç başlamaz: Security çerçevesi böyle
/// bir dosyayı açarken süresiz bekleyebilir. Gezinti dosya açmaz (yalnız `lstat`, `readdir`, `readlink`), bu yüzden
/// kendisi takılmaz. Gezintiden sonra araya konan dosyaya karşı koruma, incelemenin zaman sınırıdır (`VersionRegistrar`).
public enum BundleWalk {
    public enum Problem: Error, Equatable, Sendable {
        /// Kök gerçek bir klasör değil (dosya ya da bağ). Çağıran yolu önceden çözer.
        case notDirectory
        case unreadable(String)
        /// FIFO, soket, aygıt ya da bilinmeyen tür.
        case specialFile(String)
        /// Mutlak yol, `..` ya da boş hedef taşıyan bağ.
        case outsideLink(String)
        case tooManyEntries
        case tooDeep
    }

    /// Uygulama paketi birkaç düzine girdi taşır; sınır, çok büyük bir paketin incelemeyi uzatmasını önler.
    public static let maxEntries = 2000
    public static let maxDepth = 32

    public static func check(_ root: URL, maxEntries: Int = maxEntries, maxDepth: Int = maxDepth) throws {
        var rootInfo = stat()
        guard lstat(root.path, &rootInfo) == 0 else { throw Problem.unreadable(root.path) }
        guard rootInfo.st_mode & S_IFMT == S_IFDIR else { throw Problem.notDirectory }

        var count = 0
        var pending: [(path: String, depth: Int)] = [(root.path, 0)]
        while let (directory, depth) = pending.popLast() {
            guard let handle = opendir(directory) else { throw Problem.unreadable(directory) }
            defer { closedir(handle) }
            while let entry = readdir(handle) {
                let name = entryName(entry)
                if name == "." || name == ".." { continue }
                count += 1
                guard count <= maxEntries else { throw Problem.tooManyEntries }
                let path = directory + "/" + name
                var info = stat()
                guard lstat(path, &info) == 0 else { throw Problem.unreadable(path) }
                switch info.st_mode & S_IFMT {
                case S_IFREG:
                    continue
                case S_IFDIR:
                    guard depth + 1 <= maxDepth else { throw Problem.tooDeep }
                    pending.append((path, depth + 1))
                case S_IFLNK:
                    guard let target = linkTarget(path), staysInside(target) else { throw Problem.outsideLink(path) }
                default:
                    throw Problem.specialFile(path)
                }
            }
        }
    }

    /// Göreli, boş olmayan ve `..` içermeyen hedef bağın bulunduğu klasörün altında kalır. Hedef de paket içinde
    /// olduğundan gezintide ayrıca denetlenir.
    static func staysInside(_ target: String) -> Bool {
        !target.isEmpty && !target.hasPrefix("/") && !target.split(separator: "/").contains("..")
    }

    private static func entryName(_ entry: UnsafeMutablePointer<dirent>) -> String {
        let length = Int(entry.pointee.d_namlen)
        return withUnsafeBytes(of: entry.pointee.d_name) { raw in
            String(decoding: raw.prefix(length), as: UTF8.self)
        }
    }

    private static func linkTarget(_ path: String) -> String? {
        var buffer = [UInt8](repeating: 0, count: Int(PATH_MAX) + 1)
        let length = buffer.withUnsafeMutableBufferPointer { pointer in
            pointer.baseAddress!.withMemoryRebound(to: CChar.self, capacity: pointer.count) { readlink(path, $0, Int(PATH_MAX)) }
        }
        guard length >= 0 else { return nil }
        return String(decoding: buffer.prefix(length), as: UTF8.self)
    }
}
