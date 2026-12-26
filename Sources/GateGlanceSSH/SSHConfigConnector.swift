import Darwin
import Foundation
import GateGlanceCore

public enum SSHConnectorError: Error, Equatable, Sendable {
    /// Blok elle değiştirilmiş, eksik ya da birden fazla: dosyaya dokunulmadı.
    case damaged
    /// Blok sağlam ama dosyanın başında değil: kurma dokunmaz, kaldırma siler.
    case notAtStart
    /// Bu Mac'teki ssh bağlayıcıyı desteklemiyor (OpenSSH 9.9'dan eski ya da sürüm okunamadı); neden Türkçe.
    case unsupportedSSH(String)
    case unreadable
    /// Uygulama ya da klasör yolu ssh_config'e güvenle yazılamıyor.
    case invalidPath
    /// Sonuç `ssh -G` denetiminden geçmedi: dosya yazılmadı.
    case validationFailed
    /// Ayar, denetimde değeri olmayan bir ortam değişkeni kullanıyor (`${AD}`): dosya yazılmadı.
    case undefinedVariable(String)
    case io(String)

    public var message: String {
        switch self {
        case .damaged: return "~/.ssh/config içindeki GateGlance bloğu elle değiştirilmiş; dosyaya dokunulmadı."
        case .notAtStart: return "~/.ssh/config içindeki GateGlance bloğu dosyanın başında değil; Kaldır ile silip yeniden kurun."
        case .unsupportedSSH(let reason): return reason
        case .unreadable: return "~/.ssh/config okunamadı."
        case .invalidPath: return "Uygulama yolu ssh ayarına yazılamayacak karakterler içeriyor."
        case .validationFailed: return "Değişiklik sonrası ssh ayarı geçersiz olurdu; dosya değiştirilmedi."
        case .undefinedVariable(let name):
            return "~/.ssh/config ${\(name)} kullanıyor; denetimde bu değişkenin değeri yok, dosya değiştirilmedi. "
                + "GateGlance denetime yalnız HOME ve SSH_AUTH_SOCK değerlerini geçirir."
        case .io(let detail): return "~/.ssh/config yazılamadı: \(detail)"
        }
    }
}

/// `~/.ssh/config` başına GateGlance bloğunu ekler ve kaldırır.
///
/// `Include` içindeki `%n` OpenSSH 9.9'dan önce açılmaz: eski ssh'ta blok sessizce hiçbir şey yapmaz, Kapalı ve Şifreli
/// kipler devre dışı kalırdı. Bu yüzden kurma ve durum `ssh -V` okur; 9.9'dan eski ya da okunamazsa kurulmaz ve
/// "Kurulu" denmez. Kurmadan önce `ssh -G` ile deneme adı ve deneme dosyası üzerinden Include'un gerçekten okunduğu da
/// sınanır.
///
/// Kurma: önce zaman damgalı 0600 yedek, sonra atomik yazma; izin korunur, simge bağıysa hedef dosya güncellenir,
/// dosya yoksa oluşturulur. Sonuç yazılmadan önce `ssh -G -F` ile denetlenir. Kaldırma yalnız kendi bloğunu siler;
/// dosyanın geri kalanı bayt bayt aynı kalır. Elle bozulmuş bloğa dokunulmaz.
public struct SSHConfigConnector: Sendable {
    public let configPath: String
    public let ggSSHPath: String
    public let runDirectory: String
    public var sshPath: String
    /// `ssh -G` denetimine geçen değişkenler; yalnız HOME ve SSH_AUTH_SOCK kullanılır.
    public var environment: [String: String]

    public init(configPath: String, ggSSHPath: String, runDirectory: String, sshPath: String = "/usr/bin/ssh",
                environment: [String: String] = SSHConfigConnector.ownEnvironment()) {
        self.configPath = configPath
        self.ggSSHPath = ggSSHPath
        self.runDirectory = runDirectory
        self.sshPath = sshPath
        self.environment = environment
    }

    /// Denetime geçebilen değişkenler.
    static let passedVariables = ["HOME", "SSH_AUTH_SOCK"]

    /// Uygulamanın kendi HOME ve SSH_AUTH_SOCK değerleri (başka değişken yok).
    public static func ownEnvironment() -> [String: String] {
        ProcessInfo.processInfo.environment.filter { passedVariables.contains($0.key) }
    }

    /// `ssh -G` denetiminde kullanılan, hiçbir kayda uymayan ad.
    static let probeHost = "gateglance-dogrulama.invalid"
    /// `Include "<klasör>/%n.conf"` için gereken en düşük OpenSSH sürümü.
    public static let minimumSSHVersion = (major: 9, minor: 9)

    // MARK: ssh sürümü

    /// "OpenSSH_9.9p1, LibreSSL 3.3.6" → (9, 9). Tanınmazsa nil.
    static func parseVersion(_ text: String) -> (major: Int, minor: Int)? {
        guard let range = text.range(of: "OpenSSH_") else { return nil }
        let rest = text[range.upperBound...]
        let major = rest.prefix { $0.isASCII && $0.isNumber }
        guard !major.isEmpty, major.count <= 4, rest.dropFirst(major.count).first == "." else { return nil }
        let minor = rest.dropFirst(major.count + 1).prefix { $0.isASCII && $0.isNumber }
        guard !minor.isEmpty, minor.count <= 4, let majorValue = Int(major), let minorValue = Int(minor) else { return nil }
        return (majorValue, minorValue)
    }

    /// ssh bağlayıcıyı destekliyorsa nil; değilse Türkçe neden.
    func sshSupportProblem() -> String? {
        guard let text = readSSHVersion(), let version = Self.parseVersion(text) else {
            return "\(sshPath) sürümü okunamadı; terminal bağlantısı kurulmadı. OpenSSH 9.9 ya da sonrası gerekir."
        }
        let minimum = Self.minimumSSHVersion
        if version.major > minimum.major || (version.major == minimum.major && version.minor >= minimum.minor) { return nil }
        return "Bu Mac'teki ssh OpenSSH \(version.major).\(version.minor); terminal bağlantısı OpenSSH 9.9 ya da sonrasını gerektirir "
            + "(eski sürüm ayar dosyasını okumaz, kayıtlı adlar korumasız kalırdı). macOS'u güncelleyin."
    }

    /// `ssh -V` çıktısı (stderr). 5 sn içinde bitmezse, başlatılamazsa ya da 0 dışında kodla çıkarsa nil.
    private func readSSHVersion() -> String? {
        let environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C"]
        guard let (process, _) = try? ChildProcess.spawn(path: sshPath, arguments: ["-V"], environment: environment) else { return nil }
        let deadline = Date().addingTimeInterval(5)
        while !process.hasExited, Date() < deadline { usleep(2_000) }
        guard process.hasExited else {
            process.signal(SIGKILL)
            return nil
        }
        guard process.exitCode == 0 else { return nil }
        return process.outputSnapshot(waitingUpTo: 1)
    }

    public func expectedBlock() throws -> String {
        do {
            return try SSHConfigBuilder.connectorBlock(ggSSHPath: ggSSHPath, runDirectory: runDirectory)
        } catch {
            throw SSHConnectorError.invalidPath
        }
    }

    // MARK: Durum

    public func status() -> SSHConnectorStatus {
        if let problem = sshSupportProblem() { return .unsupported(problem) }
        guard let target = resolveTarget() else { return .unreadable }
        guard target.exists else { return .notInstalled }
        guard let content = try? PrivateFiles.readFile(target.path, maxBytes: 4 << 20) else { return .unreadable }
        switch Self.findBlock(in: content) {
        case .none:
            return .notInstalled
        case .damaged:
            return .damaged
        case .valid(let range):
            guard range.lowerBound == 0 else { return .notAtStart }
            guard let expected = try? expectedBlock(), Self.sameLines(content.subdata(in: range), Data(expected.utf8)) else {
                return .damaged
            }
            return .installed
        }
    }

    // MARK: Kurma ve kaldırma

    /// Blok yoksa başa ekler; eski yollu (yapısı sağlam, başta duran) bloğu yeniler; kuruluysa hiçbir şey yapmaz.
    /// Dönüş: alınan yedeğin yolu (dosya yoksa ya da değişiklik yoksa nil).
    @discardableResult
    public func install() throws -> String? {
        let block = Data(try expectedBlock().utf8)
        if let problem = sshSupportProblem() { throw SSHConnectorError.unsupportedSSH(problem) }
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
            if Self.sameLines(content.subdata(in: range), block) { return nil }
            updated = block + content.subdata(in: range.upperBound..<content.count)
        case .valid:
            throw SSHConnectorError.notAtStart
        case .damaged:
            throw SSHConnectorError.damaged
        }
        try validate(updated, near: target.path)
        let backup = target.exists ? try writeBackup(content, of: target.path) : nil
        if !target.exists {
            let directory = (target.path as NSString).deletingLastPathComponent
            if !PrivateFiles.exists(directory) {
                guard mkdir(directory, 0o700) == 0 else { throw SSHConnectorError.io("klasör oluşturulamadı") }
                // Klasörü biz yarattık: Kaldır, boş kalırsa geri siler. İşaret klasörün kendisinde durur (ayrı dosya yok).
                Self.markCreated(directory)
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
            if remaining.isEmpty, !target.viaSymlink {
                // Dosyada bloktan başka bir şey yok: yedeklenecek kullanıcı içeriği da yok; dosya (ve bizim yarattığımız
                // boş klasör) silinerek eski hâle dönülür.
                guard unlink(target.path) == 0 else { throw SSHConnectorError.io("dosya silinemedi") }
                let directory = (target.path as NSString).deletingLastPathComponent
                if Self.wasCreatedByUs(directory) { _ = rmdir(directory) }  // boş değilse yerinde kalır
                return nil
            }
            let backup = try writeBackup(content, of: target.path)
            do {
                try PrivateFiles.writeAtomically(remaining, to: target.path, mode: info.st_mode & 0o7777)
            } catch {
                throw SSHConnectorError.io("atomik yazma başarısız")
            }
            return backup
        }
    }

    // MARK: Ayrıntılar

    private static let createdMarker = "com.smtbcn.gateglance.olusturuldu"

    private static func markCreated(_ directory: String) {
        var value: UInt8 = 1
        _ = setxattr(directory, createdMarker, &value, 1, 0, XATTR_NOFOLLOW)
    }

    private static func wasCreatedByUs(_ directory: String) -> Bool {
        getxattr(directory, createdMarker, nil, 0, 0, XATTR_NOFOLLOW) >= 0
    }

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
        // CRLF'li dosya: satır sonundaki tek \r karşılaştırmada atılır; aralık \r\n'yi de kapsar.
        func text(_ line: (start: Int, end: Int)) -> String {
            let end = line.end > line.start && bytes[line.end - 1] == 0x0D ? line.end - 1 : line.end
            return String(decoding: bytes[line.start..<end], as: UTF8.self)
        }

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

    /// Satır sonları (\n ya da \r\n) dışında aynı mı.
    static func sameLines(_ left: Data, _ right: Data) -> Bool {
        func normalized(_ data: Data) -> [UInt8] {
            var result: [UInt8] = []
            result.reserveCapacity(data.count)
            let bytes = [UInt8](data)
            for (index, byte) in bytes.enumerated() where !(byte == 0x0D && index + 1 < bytes.count && bytes[index + 1] == 0x0A) {
                result.append(byte)
            }
            return result
        }
        return normalized(left) == normalized(right)
    }

    /// Sonucu hedefin yanında geçici bir dosyaya yazar ve `ssh -G -F` ile ayrıştırır; ayrıca aynı biçimdeki blokla
    /// deneme adının deneme dosyasını gerçekten okuduğunu işaret değerle sınar. Başarısızsa yazılmaz.
    func validate(_ data: Data, near path: String) throws {
        try validateParse(data, near: path)
        try validateInclude()
    }

    private func validateParse(_ data: Data, near path: String) throws {
        let directory = (path as NSString).deletingLastPathComponent
        let checkDirectory = PrivateFiles.exists(directory) ? directory : NSTemporaryDirectory()
        let temp = (checkDirectory as NSString).appendingPathComponent(".gateglance-denetim-" + PrivateFiles.randomToken(6))
        do {
            try PrivateFiles.writeAtomically(data, to: temp)
        } catch {
            throw SSHConnectorError.io("denetim dosyası yazılamadı")
        }
        defer { unlink(temp) }
        _ = try runConfigCheck(["-G", "-F", temp, Self.probeHost])
    }

    /// Deneme klasörüne `<deneme adı>.conf` (işaret `HostName`) yazılır; üretimdekiyle aynı biçimde, `gg-ssh` yerine
    /// `/usr/bin/true` çağıran blokla `ssh -G <deneme adı>` çalıştırılır. Çıktıda işaret yoksa Include okunmuyordur.
    private func validateInclude() throws {
        var template = Array((NSTemporaryDirectory() as NSString).appendingPathComponent("gg-dogrulama.XXXXXX").utf8CString)
        guard let created = mkdtemp(&template) else { throw SSHConnectorError.io("denetim klasörü açılamadı") }
        let directory = String(cString: created)
        let token = PrivateFiles.randomToken(6)
        let name = "gg-dogrulama-" + token
        let marker = "gg-isaret-" + token + ".invalid"
        let probe = directory + "/" + name + ".conf"
        let config = directory + "/config"
        defer {
            unlink(probe)
            unlink(config)
            rmdir(directory)
        }
        let block: String
        do {
            block = try SSHConfigBuilder.connectorBlock(ggSSHPath: "/usr/bin/true", runDirectory: directory)
            try PrivateFiles.writeAtomically(Data("HostName \(marker)\n".utf8), to: probe)
            try PrivateFiles.writeAtomically(Data(block.utf8), to: config)
        } catch {
            throw SSHConnectorError.validationFailed
        }
        let output = try runConfigCheck(["-G", "-F", config, name])
        guard output.split(separator: "\n").contains(where: { $0 == "hostname " + marker }) else {
            throw SSHConnectorError.validationFailed
        }
    }

    /// `ssh <argümanlar>` (yalnız ayrıştırma; bağlanmaz). Çıkış 0 ise birleşik çıktı. Ortama yalnız uygulamanın HOME ve
    /// SSH_AUTH_SOCK değerleri eklenir (`${HOME}` kullanan ayar böyle geçer). Başarısızsa ssh değeri olmayan bir değişkeni
    /// bildirdiyse `undefinedVariable`, değilse `validationFailed` atar.
    private func runConfigCheck(_ arguments: [String]) throws -> String {
        var childEnvironment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C", "SHELL": "/bin/sh"]
        for name in Self.passedVariables {
            if let value = environment[name], !value.isEmpty { childEnvironment[name] = value }
        }
        guard let (process, _) = try? ChildProcess.spawn(path: sshPath, arguments: arguments, environment: childEnvironment) else {
            throw SSHConnectorError.validationFailed
        }
        let deadline = Date().addingTimeInterval(10)
        while !process.hasExited, Date() < deadline { usleep(5_000) }
        guard process.hasExited else {
            process.signal(SIGKILL)
            throw SSHConnectorError.validationFailed
        }
        let output = process.outputSnapshot(waitingUpTo: 1)
        guard process.exitCode == 0 else {
            if let name = Self.undefinedVariable(in: output) { throw SSHConnectorError.undefinedVariable(name) }
            throw SSHConnectorError.validationFailed
        }
        return output
    }

    /// ssh'ın "env var ${AD} has no value" satırındaki ad. Yalnız `[A-Za-z0-9_]`, en çok 64 karakter; değilse nil.
    static func undefinedVariable(in output: String) -> String? {
        guard let start = output.range(of: "env var ${"),
              let end = output[start.upperBound...].range(of: "} has no value") else { return nil }
        let name = output[start.upperBound..<end.lowerBound]
        guard !name.isEmpty, name.count <= 64,
              name.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "_") }) else { return nil }
        return String(name)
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

extension SSHConnectorError {
    /// Ayarlardaki hata metni: nedeni belli olan hata kendi iletisini gösterir; okuma/yazma sorunlarında ve bilinmeyen
    /// hatada genel metin ("yazılabilir mi?") kalır.
    public static func displayText(for error: Error, action: SSHPresentation.Action) -> String {
        if let connector = error as? SSHConnectorError {
            switch connector {
            case .damaged, .notAtStart, .unsupportedSSH, .validationFailed, .undefinedVariable: return connector.message
            case .unreadable, .invalidPath, .io: break
            }
        }
        return SSHPresentation.failureText(error, action: action)
    }
}
