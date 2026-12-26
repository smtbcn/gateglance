import Darwin
import Foundation
import GateGlanceCore

public enum SSHConnectorError: Error, Equatable, Sendable {
    /// Blok elle değiştirilmiş, eksik, birden fazla ya da dosyanın başında değil: dosyaya dokunulmadı.
    case damaged
    case unreadable
    /// Uygulama ya da klasör yolu ssh_config'e güvenle yazılamıyor.
    case invalidPath
    /// Sonuç `ssh -G` denetiminden geçmedi: dosya yazılmadı.
    case validationFailed
    case io(String)

    public var message: String {
        switch self {
        case .damaged: return "~/.ssh/config içindeki GateGlance bloğu elle değiştirilmiş; dosyaya dokunulmadı."
        case .unreadable: return "~/.ssh/config okunamadı."
        case .invalidPath: return "Uygulama yolu ssh ayarına yazılamayacak karakterler içeriyor."
        case .validationFailed: return "Değişiklik sonrası ssh ayarı geçersiz olurdu; dosya değiştirilmedi."
        case .io(let detail): return "~/.ssh/config yazılamadı: \(detail)"
        }
    }
}

/// `~/.ssh/config` başına GateGlance bloğunu ekler ve kaldırır.
///
/// Kurma: önce zaman damgalı 0600 yedek, sonra atomik yazma; izin korunur, simge bağıysa hedef dosya güncellenir,
/// dosya yoksa oluşturulur. Sonuç yazılmadan önce `ssh -G -F` ile denetlenir. Kaldırma yalnız kendi bloğunu siler;
/// dosyanın geri kalanı bayt bayt aynı kalır. Elle bozulmuş bloğa dokunulmaz.
public struct SSHConfigConnector: Sendable {
    public let configPath: String
    public let ggSSHPath: String
    public let runDirectory: String
    public var sshPath: String

    public init(configPath: String, ggSSHPath: String, runDirectory: String, sshPath: String = "/usr/bin/ssh") {
        self.configPath = configPath
        self.ggSSHPath = ggSSHPath
        self.runDirectory = runDirectory
        self.sshPath = sshPath
    }

    /// `ssh -G` denetiminde kullanılan, hiçbir kayda uymayan ad.
    static let probeHost = "gateglance-dogrulama.invalid"

    public func expectedBlock() throws -> String {
        do {
            return try SSHConfigBuilder.connectorBlock(ggSSHPath: ggSSHPath, runDirectory: runDirectory)
        } catch {
            throw SSHConnectorError.invalidPath
        }
    }

    // MARK: Durum

    public func status() -> SSHConnectorStatus {
        guard let target = resolveTarget() else { return .unreadable }
        guard target.exists else { return .notInstalled }
        guard let content = try? PrivateFiles.readFile(target.path, maxBytes: 4 << 20) else { return .unreadable }
        switch Self.findBlock(in: content) {
        case .none:
            return .notInstalled
        case .damaged:
            return .damaged
        case .valid(let range):
            guard let expected = try? expectedBlock(), range.lowerBound == 0,
                  content.subdata(in: range) == Data(expected.utf8) else { return .damaged }
            return .installed
        }
    }

    // MARK: Kurma ve kaldırma

    /// Blok yoksa başa ekler; eski yollu (yapısı sağlam, başta duran) bloğu yeniler; kuruluysa hiçbir şey yapmaz.
    /// Dönüş: alınan yedeğin yolu (dosya yoksa ya da değişiklik yoksa nil).
    @discardableResult
    public func install() throws -> String? {
        let block = Data(try expectedBlock().utf8)
        guard let target = resolveTarget() else { throw SSHConnectorError.unreadable }
        var content = Data()
        var mode: mode_t = 0o600
        if target.exists {
            guard let data = try? PrivateFiles.readFile(target.path, maxBytes: 4 << 20),
                  let info = PrivateFiles.lstatInfo(target.path) else { throw SSHConnectorError.unreadable }
            content = data
            mode = info.st_mode & 0o7777
        }
        let updated: Data
        switch Self.findBlock(in: content) {
        case .none:
            updated = block + content
        case .valid(let range) where range.lowerBound == 0:
            if content.subdata(in: range) == block { return nil }
            updated = block + content.subdata(in: range.upperBound..<content.count)
        case .valid, .damaged:
            throw SSHConnectorError.damaged
        }
        try validate(updated, near: target.path)
        let backup = target.exists ? try writeBackup(content, of: target.path) : nil
        if !target.exists {
            let directory = (target.path as NSString).deletingLastPathComponent
            if !PrivateFiles.exists(directory) {
                guard mkdir(directory, 0o700) == 0 else { throw SSHConnectorError.io("klasör oluşturulamadı") }
            }
        }
        do {
            try PrivateFiles.writeAtomically(updated, to: target.path, mode: mode)
        } catch {
            throw SSHConnectorError.io("atomik yazma başarısız")
        }
        return backup
    }

    /// Yalnız kendi bloğunu siler. Blok yoksa hiçbir şey yapmaz; bozuksa dokunmaz. Geriye boş dosya kalırsa (dosyayı
    /// kurma oluşturmuşsa) dosya silinir. Dönüş: alınan yedeğin yolu.
    @discardableResult
    public func remove() throws -> String? {
        guard let target = resolveTarget() else { throw SSHConnectorError.unreadable }
        guard target.exists else { return nil }
        guard let content = try? PrivateFiles.readFile(target.path, maxBytes: 4 << 20),
              let info = PrivateFiles.lstatInfo(target.path) else { throw SSHConnectorError.unreadable }
        switch Self.findBlock(in: content) {
        case .none:
            return nil
        case .damaged:
            throw SSHConnectorError.damaged
        case .valid(let range):
            var remaining = content
            remaining.removeSubrange(range)
            let backup = try writeBackup(content, of: target.path)
            if remaining.isEmpty, !target.viaSymlink {
                guard unlink(target.path) == 0 else { throw SSHConnectorError.io("dosya silinemedi") }
            } else {
                do {
                    try PrivateFiles.writeAtomically(remaining, to: target.path, mode: info.st_mode & 0o7777)
                } catch {
                    throw SSHConnectorError.io("atomik yazma başarısız")
                }
            }
            return backup
        }
    }

    // MARK: Ayrıntılar

    struct Target {
        var path: String
        var exists: Bool
        var viaSymlink: Bool
    }

    /// Simge bağı çözülür (hedef dosya yazılır, bağ yerinde kalır). Düz dosya olmayan ya da hedefi olmayan bağ: nil.
    func resolveTarget() -> Target? {
        guard let info = PrivateFiles.lstatInfo(configPath) else { return Target(path: configPath, exists: false, viaSymlink: false) }
        switch info.st_mode & S_IFMT {
        case S_IFREG:
            return Target(path: configPath, exists: true, viaSymlink: false)
        case S_IFLNK:
            guard let real = realpath(configPath, nil) else { return nil }
            defer { free(real) }
            let path = String(cString: real)
            guard let targetInfo = PrivateFiles.lstatInfo(path), (targetInfo.st_mode & S_IFMT) == S_IFREG else { return nil }
            return Target(path: path, exists: true, viaSymlink: true)
        default:
            return nil
        }
    }

    enum BlockSearch: Equatable {
        case none
        /// Yapısı sağlam tek blok (yollar farklı olabilir); bayt aralığı, son satır sonu dahil.
        case valid(Range<Int>)
        case damaged
    }

    static func findBlock(in content: Data) -> BlockSearch {
        let bytes = [UInt8](content)
        var lines: [(start: Int, end: Int)] = []  // end: satır sonu dahil değil
        var start = 0
        for (index, byte) in bytes.enumerated() where byte == 0x0A {
            lines.append((start, index))
            start = index + 1
        }
        if start < bytes.count { lines.append((start, bytes.count)) }
        func text(_ line: (start: Int, end: Int)) -> String { String(decoding: bytes[line.start..<line.end], as: UTF8.self) }

        let markerLines = lines.indices.filter { text(lines[$0]).contains(">>> GateGlance") || text(lines[$0]).contains("<<< GateGlance") }
        if markerLines.isEmpty { return .none }
        let begins = lines.indices.filter { text(lines[$0]) == SSHConfigBuilder.blockBegin }
        let ends = lines.indices.filter { text(lines[$0]) == SSHConfigBuilder.blockEnd }
        guard markerLines.count == 2, begins.count == 1, ends.count == 1, let begin = begins.first, let end = ends.first,
              end == begin + 4 else { return .damaged }
        let exec = text(lines[begin + 1])
        let include = text(lines[begin + 2])
        guard exec.hasPrefix("Match exec \"test -x '"), exec.hasSuffix("' hazirla '%n'\""), exec.contains("' && '"), exec.count > 40,
              include.hasPrefix("  Include \""), include.hasSuffix("/%n.conf\""), include.count > 20,
              text(lines[begin + 3]) == "Match all" else { return .damaged }
        let upper = lines[end].end < bytes.count ? lines[end].end + 1 : lines[end].end
        guard upper > lines[end].end else { return .damaged }  // son satırın satır sonu olmalı
        return .valid(lines[begin].start..<upper)
    }

    /// Sonucu hedefin yanında geçici bir dosyaya yazar ve `ssh -G -F` ile ayrıştırır. Başarısızsa yazılmaz.
    func validate(_ data: Data, near path: String) throws {
        let directory = (path as NSString).deletingLastPathComponent
        let checkDirectory = PrivateFiles.exists(directory) ? directory : NSTemporaryDirectory()
        let temp = (checkDirectory as NSString).appendingPathComponent(".gateglance-denetim-" + PrivateFiles.randomToken(6))
        do {
            try PrivateFiles.writeAtomically(data, to: temp)
        } catch {
            throw SSHConnectorError.io("denetim dosyası yazılamadı")
        }
        defer { unlink(temp) }
        let environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C", "SHELL": "/bin/sh"]
        guard let (process, _) = try? ChildProcess.spawn(
            path: sshPath, arguments: ["-G", "-F", temp, Self.probeHost], environment: environment, captureOutput: false
        ) else { throw SSHConnectorError.validationFailed }
        let deadline = Date().addingTimeInterval(10)
        while !process.hasExited, Date() < deadline { usleep(5_000) }
        guard process.hasExited else {
            process.signal(SIGKILL)
            throw SSHConnectorError.validationFailed
        }
        guard process.exitCode == 0 else { throw SSHConnectorError.validationFailed }
    }

    private func writeBackup(_ data: Data, of path: String) throws -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let base = path + ".gateglance-yedek-" + formatter.string(from: Date())
        for attempt in 0..<100 {
            let candidate = attempt == 0 ? base : base + "-\(attempt)"
            let fd = open(candidate, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            if fd < 0 {
                if errno == EEXIST { continue }
                throw SSHConnectorError.io("yedek alınamadı")
            }
            defer { close(fd) }
            let ok = data.withUnsafeBytes { raw -> Bool in
                guard let pointer = raw.baseAddress, raw.count > 0 else { return true }
                var offset = 0
                while offset < raw.count {
                    let written = write(fd, pointer + offset, raw.count - offset)
                    if written < 0 {
                        if errno == EINTR { continue }
                        return false
                    }
                    offset += written
                }
                return true
            }
            guard ok, fchmod(fd, 0o600) == 0, fsync(fd) == 0 else {
                unlink(candidate)
                throw SSHConnectorError.io("yedek yazılamadı")
            }
            return candidate
        }
        throw SSHConnectorError.io("yedek adı bulunamadı")
    }
}
