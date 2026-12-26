import Darwin
import Foundation

public enum StorageError: Error, Equatable, Sendable {
    case insecure(String)
    case io(String)
}

/// Dosya ve klasör açma/denetleme yardımcıları: simge bağı izlemez, sahiplik ve izin denetler.
enum FileSecurity {
    static func lstat(_ path: String) -> stat? {
        var info = stat()
        return Darwin.lstat(path, &info) == 0 ? info : nil
    }

    /// Klasörü yoksa 0700 ile oluşturur. Var olan klasör simge bağı olamaz, bize ait olmalı ve grup/herkese kapalı olmalıdır.
    static func ensureDirectory(_ url: URL, owner: uid_t = geteuid()) throws {
        let path = url.path
        if lstat(path) == nil {
            guard Darwin.mkdir(path, 0o700) == 0 || errno == EEXIST else { throw StorageError.io("klasör oluşturulamadı") }
        }
        guard let info = lstat(path), (info.st_mode & S_IFMT) == S_IFDIR else {
            throw StorageError.insecure("klasör değil ya da simge bağı")
        }
        guard info.st_uid == owner, info.st_mode & 0o077 == 0 else { throw StorageError.insecure("klasör izni ya da sahibi uygun değil") }
    }

    /// Dosya bize ait, düz dosya ve grup/herkese kapalı mı. Yoksa nil değil `false` döner.
    static func isPrivateFile(_ path: String, owner: uid_t = geteuid()) -> Bool {
        guard let info = lstat(path) else { return false }
        return (info.st_mode & S_IFMT) == S_IFREG && info.st_uid == owner && info.st_mode & 0o077 == 0
    }

    static func exists(_ path: String) -> Bool { lstat(path) != nil }

    /// Özel dosyayı okur; yoksa nil. İzin ya da sahip uygun değilse hata fırlatır.
    static func readPrivateFile(_ url: URL, owner: uid_t = geteuid()) throws -> Data? {
        guard exists(url.path) else { return nil }
        guard isPrivateFile(url.path, owner: owner) else { throw StorageError.insecure("dosya izni ya da sahibi uygun değil") }
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw StorageError.io("dosya açılamadı") }
        defer { Darwin.close(fd) }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count < 0 {
                if errno == EINTR { continue }
                throw StorageError.io("dosya okunamadı")
            }
            if count == 0 { break }
            result.append(buffer, count: count)
        }
        return result
    }

    /// Geçici dosya + fsync + rename ile atomik yazar (0600). Yarım yazma hedefi bozmaz.
    static func writeAtomically(_ data: Data, to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        let temp = directory.appendingPathComponent(".\(url.lastPathComponent).tmp.\(UUID().uuidString)")
        let fd = Darwin.open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw StorageError.io("geçici dosya açılamadı") }
        var closed = false
        func cleanup() {
            if !closed { Darwin.close(fd); closed = true }
        }
        do {
            try data.withUnsafeBytes { raw in
                var offset = 0
                while offset < raw.count {
                    let written = Darwin.write(fd, raw.baseAddress! + offset, raw.count - offset)
                    if written < 0 {
                        if errno == EINTR { continue }
                        throw StorageError.io("yazılamadı")
                    }
                    offset += written
                }
            }
            guard fchmod(fd, 0o600) == 0, fsync(fd) == 0 else { throw StorageError.io("fsync başarısız") }
            cleanup()
            guard rename(temp.path, url.path) == 0 else { throw StorageError.io("taşınamadı") }
            let dirFD = Darwin.open(directory.path, O_RDONLY | O_CLOEXEC)
            if dirFD >= 0 {
                _ = fsync(dirFD)
                Darwin.close(dirFD)
            }
        } catch {
            cleanup()
            unlink(temp.path)
            throw error
        }
    }

    /// Günlük dosyasını sıfırlar ve yazma için açar (0600, simge bağı izlenmez).
    static func openLogTruncated(_ url: URL) throws -> Int32 {
        let fd = Darwin.open(url.path, O_WRONLY | O_CREAT | O_TRUNC | O_APPEND | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw StorageError.io("günlük açılamadı") }
        guard fchmod(fd, 0o600) == 0 else {
            Darwin.close(fd)
            throw StorageError.io("günlük izni ayarlanamadı")
        }
        return fd
    }

    /// Çalıştırılacak ikili: bize ait düz dosya, simge bağı değil, grup/herkes yazamaz, çalıştırılabilir.
    static func isTrustedExecutable(_ path: String, owner: uid_t = geteuid()) -> Bool {
        guard let info = lstat(path), (info.st_mode & S_IFMT) == S_IFREG else { return false }
        return info.st_uid == owner && info.st_mode & 0o022 == 0 && access(path, X_OK) == 0
    }

    static func zero(_ data: inout Data) {
        guard !data.isEmpty else { return }
        data.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
    }
}
