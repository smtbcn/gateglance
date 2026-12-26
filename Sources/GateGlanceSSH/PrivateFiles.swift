import Darwin
import Foundation

public enum SSHFileError: Error, Equatable, Sendable {
    case insecure(String)
    case io(String)
}

/// Klasör ve dosya işlemleri: simge bağı izlenmez, sahiplik ve izin denetlenir.
enum PrivateFiles {
    static func lstatInfo(_ path: String) -> stat? {
        var info = stat()
        return lstat(path, &info) == 0 ? info : nil
    }

    static func exists(_ path: String) -> Bool { lstatInfo(path) != nil }

    /// Klasör yoksa 0700 oluşturulur. Varsa simge bağı olamaz ve bize ait olmalıdır; izni geniş ise 0700'e çekilir.
    static func ensureDirectory(_ path: String) throws {
        if lstatInfo(path) == nil {
            guard mkdir(path, 0o700) == 0 || errno == EEXIST else { throw SSHFileError.io("klasör oluşturulamadı") }
        }
        guard let info = lstatInfo(path), (info.st_mode & S_IFMT) == S_IFDIR else {
            throw SSHFileError.insecure("klasör değil ya da simge bağı")
        }
        guard info.st_uid == getuid() else { throw SSHFileError.insecure("klasör başka kullanıcının") }
        if info.st_mode & 0o077 != 0 {
            guard chmod(path, 0o700) == 0 else { throw SSHFileError.insecure("klasör izni daraltılamadı") }
        }
    }

    /// Geçici dosya + fsync + rename ile atomik yazar. Hedef simge bağıysa bağın yerine düz dosya konur.
    static func writeAtomically(_ data: Data, to path: String, mode: mode_t = 0o600) throws {
        let directory = (path as NSString).deletingLastPathComponent
        let temp = directory + "/.gg-tmp-" + randomToken(8)
        let fd = open(temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw SSHFileError.io("geçici dosya açılamadı") }
        var closed = false
        defer { if !closed { close(fd) } }
        do {
            try data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var offset = 0
                while offset < raw.count {
                    let written = write(fd, base + offset, raw.count - offset)
                    if written < 0 {
                        if errno == EINTR { continue }
                        throw SSHFileError.io("yazılamadı")
                    }
                    offset += written
                }
            }
            guard fchmod(fd, mode) == 0, fsync(fd) == 0 else { throw SSHFileError.io("fsync başarısız") }
            close(fd)
            closed = true
            guard rename(temp, path) == 0 else { throw SSHFileError.io("taşınamadı") }
        } catch {
            unlink(temp)
            throw error
        }
    }

    /// Bize ait, düz, grup/herkese kapalı dosyayı okur. Yoksa nil.
    static func readPrivateFile(_ path: String, maxBytes: Int = 1 << 20) throws -> Data? {
        guard let info = lstatInfo(path) else { return nil }
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == getuid(), info.st_mode & 0o077 == 0 else {
            throw SSHFileError.insecure("dosya izni ya da sahibi uygun değil")
        }
        return try readFile(path, maxBytes: maxBytes)
    }

    /// Dosyayı simge bağı izlemeden okur.
    static func readFile(_ path: String, maxBytes: Int, followSymlinks: Bool = false) throws -> Data {
        let fd = open(path, O_RDONLY | O_CLOEXEC | (followSymlinks ? 0 : O_NOFOLLOW))
        guard fd >= 0 else { throw SSHFileError.io("dosya açılamadı") }
        defer { close(fd) }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if count < 0 {
                if errno == EINTR { continue }
                throw SSHFileError.io("dosya okunamadı")
            }
            if count == 0 { break }
            result.append(buffer, count: count)
            if result.count > maxBytes { throw SSHFileError.io("dosya çok büyük") }
        }
        return result
    }

    /// Klasördeki girdileri siler (alt klasörlere inmez). Yalnız düz dosya ve soketler; simge bağı da silinir.
    static func removeEntries(in directory: String, where predicate: (String) -> Bool = { _ in true }) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return }
        for name in names where predicate(name) {
            let path = directory + "/" + name
            guard let info = lstatInfo(path) else { continue }
            let type = info.st_mode & S_IFMT
            if type == S_IFREG || type == S_IFSOCK || type == S_IFLNK { unlink(path) }
        }
    }

    static func randomToken(_ bytes: Int) -> String {
        var data = [UInt8](repeating: 0, count: bytes)
        arc4random_buf(&data, bytes)
        return data.map { String(format: "%02x", $0) }.joined()
    }
}
