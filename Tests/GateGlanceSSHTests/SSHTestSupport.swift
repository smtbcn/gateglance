import CryptoKit
import Darwin
import Foundation
import Security
import XCTest
@testable import GateGlanceCore
@testable import GateGlanceSSH

// Testler gerçek `~/.ssh` ve `~/.gateglance`'e dokunmaz: her ssh çağrısı `-F` ile, HOME geçici klasörde, gg-ssh
// soket klasörü `GG_SSH_DIR` ile verilir. Unix soketleri 104 baytlık `sun_path` sınırına takılmasın diye geçici
// klasörler kısa yollu `/tmp/gg...` altında açılır ve test sonunda silinir. Yalnız testin başlattığı süreçler durdurulur.

// MARK: Taklit sunucu hizmeti

/// Bellekte çalışan `SSHServerService`. Sırlar yalnız bu süreçte tutulur; kurallar yardımcıdakiyle aynı:
/// sır yalnız Şifresiz ve erişimi açık sunucu için verilir.
final class TestSSHServerService: SSHServerService, @unchecked Sendable {
    struct Secrets {
        var password: String?
        var privateKey: Data?
        var passphrase: String?
    }

    private let lock = NSLock()
    private var servers: [UUID: SSHServer] = [:]
    private var order: [UUID] = []
    private var secrets: [UUID: Secrets] = [:]
    private var calls = 0

    var isSimulated: Bool { true }

    var loginSecretCalls: Int { lock.withLock { calls } }

    @discardableResult
    func add(_ server: SSHServer, password: String? = nil, privateKey: Data? = nil, passphrase: String? = nil) -> SSHServer {
        lock.withLock {
            servers[server.id] = server
            order.append(server.id)
            secrets[server.id] = Secrets(password: password, privateKey: privateKey, passphrase: passphrase)
        }
        return server
    }

    func update(_ id: UUID, _ change: (inout SSHServer) -> Void) {
        lock.withLock {
            guard var server = servers[id] else { return }
            change(&server)
            servers[id] = server
        }
    }

    func setSecrets(_ id: UUID, _ change: (inout Secrets) -> Void) {
        lock.withLock {
            var value = secrets[id] ?? Secrets()
            change(&value)
            secrets[id] = value
        }
    }

    func remove(_ id: UUID) {
        lock.withLock {
            servers[id] = nil
            secrets[id] = nil
            order.removeAll { $0 == id }
        }
    }

    func entries() -> [SSHServerEntry] {
        lock.withLock {
            order.compactMap { id in
                guard let server = servers[id] else { return nil }
                let secret = secrets[id] ?? Secrets()
                return SSHServerEntry(
                    server: server, hasPassword: secret.password != nil, hasPrivateKey: secret.privateKey != nil,
                    hasPassphrase: secret.passphrase != nil
                )
            }
        }
    }

    func servers() async throws -> [SSHServerEntry] { entries() }

    func saveServer(_ server: SSHServer, credentials: SSHCredentialChanges) async throws {
        lock.withLock {
            if servers[server.id] == nil { order.append(server.id) }
            servers[server.id] = server
        }
    }

    func deleteServer(id: UUID) async throws { remove(id) }

    func setMode(id: UUID, mode: SSHMode) async throws { update(id) { $0.mode = mode } }

    func setAccess(id: UUID, enabled: Bool) async throws { update(id) { $0.accessEnabled = enabled } }

    func loginSecret(id: UUID) async throws -> SSHLoginSecret {
        try lock.withLock {
            calls += 1
            guard let server = servers[id] else { throw SSHServiceError.notFound }
            guard server.mode == .passwordless, server.accessEnabled else { throw SSHServiceError.accessDenied }
            let secret = secrets[id] ?? Secrets()
            guard secret.password != nil || secret.privateKey != nil else { throw SSHServiceError.secretMissing }
            return SSHLoginSecret(
                password: secret.password.map { Secret($0) },
                privateKey: secret.privateKey.map { Secret(data: $0) },
                passphrase: secret.passphrase.map { Secret($0) }
            )
        }
    }
}

// MARK: Komut çalıştırma

struct CommandResult {
    var status: Int32
    var output: String
    var timedOut: Bool
}

enum Shell {
    /// Komutu çalıştırır; stdout ve stderr birleşik. Süre dolarsa süreç sonlandırılır.
    @discardableResult
    static func run(
        _ path: String, _ arguments: [String], environment: [String: String]? = nil, input: Data? = nil,
        timeout: TimeInterval = 15, currentDirectory: String? = nil
    ) -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        if let environment { process.environment = environment }
        if let currentDirectory { process.currentDirectoryURL = URL(fileURLWithPath: currentDirectory) }
        let outputURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("gg-out-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: outputURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        guard let handle = try? FileHandle(forWritingTo: outputURL) else { return CommandResult(status: -1, output: "", timedOut: false) }
        defer {
            try? handle.close()
            try? FileManager.default.removeItem(at: outputURL)
        }
        process.standardOutput = handle
        process.standardError = handle
        let inputPipe = Pipe()
        process.standardInput = input == nil ? FileHandle.nullDevice : inputPipe
        do {
            try process.run()
        } catch {
            return CommandResult(status: -1, output: "\(error)", timedOut: false)
        }
        if let input {
            inputPipe.fileHandleForWriting.write(input)
            try? inputPipe.fileHandleForWriting.close()
        }
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline { usleep(5_000) }
        var timedOut = false
        if process.isRunning {
            timedOut = true
            process.terminate()
            while process.isRunning { usleep(5_000) }
        }
        let output = (try? String(contentsOf: outputURL, encoding: .utf8)) ?? ""
        return CommandResult(status: process.terminationStatus, output: output, timedOut: timedOut)
    }
}

/// Kısa yollu, 0700 geçici klasör.
extension Shell {
    /// Yeni oturumda, denetim terminali olmadan çalıştırır: testler terminalden koşturulsa da ssh `/dev/tty`'den
    /// soramaz (istem bekleyen çağrı yalnız süre sınırıyla biterdi). stdout ve stderr birleşik.
    static func runWithoutTerminal(_ path: String, _ arguments: [String], environment: [String: String], input: Data? = nil,
                                   timeout: TimeInterval) async -> CommandResult {
        guard let spawned = try? ChildProcess.spawn(path: path, arguments: arguments, environment: environment,
                                                    input: input == nil ? .null : .pipe) else {
            return CommandResult(status: -1, output: "", timedOut: false)
        }
        if let fd = spawned.inputFD { (input ?? Data()).withUnsafeBytes { _ = PipeWriter.write($0, to: fd) } }
        let finished = await spawned.process.waitForExit(timeout: timeout)
        if !finished { await spawned.process.terminate(grace: 1) }
        let output = await spawned.process.output()
        return CommandResult(status: finished ? (spawned.process.exitCode ?? -1) : -1, output: output, timedOut: !finished)
    }
}

func makeShortTempDirectory(_ prefix: String) throws -> URL {
    var template = Array("/tmp/\(prefix).XXXXXX".utf8CString)
    guard let result = mkdtemp(&template) else { throw NSError(domain: "test", code: Int(errno)) }
    let path = ProcessPaths.resolvedPath(String(cString: result))
    chmod(path, 0o700)
    return URL(fileURLWithPath: path, isDirectory: true)
}

enum ProcessPaths {
    static func resolvedPath(_ path: String) -> String {
        guard let real = realpath(path, nil) else { return path }
        defer { free(real) }
        return String(cString: real)
    }
}

/// Testin derlediği gerçek gg-ssh (`swift test` aynı klasöre koyar).
enum TestBinaries {
    final class Anchor {}

    static var ggSSH: String {
        Bundle(for: Anchor.self).bundleURL.deletingLastPathComponent().appendingPathComponent("gg-ssh").path
    }

    static var ggSSHIdentity: GGSSHCodeIdentity {
        GGSSHCodeIdentity(cdhashes: [GGSSHCodeIdentity.cdhash(ofFileAt: ggSSH) ?? ""])
    }
}

/// Koşul sağlanana kadar yoklar.
func eventually(timeout: TimeInterval = 10, _ condition: () async -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return await condition()
}

// MARK: Sır taraması (yalnız sayım; değer ya da ortam yazdırılmaz)

enum LeakScan {
    /// Klasördeki dosyalarda (alt klasörler dahil) bayt dizisini arar; bulunan dosya sayısı.
    static func filesContaining(_ needle: String, under directory: URL) -> Int {
        filesContaining(Data(needle.utf8), under: directory)
    }

    static func filesContaining(_ bytes: Data, under directory: URL) -> Int {
        var count = 0
        let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey])
        while let url = enumerator?.nextObject() as? URL {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  let data = try? Data(contentsOf: url) else { continue }
            if data.range(of: bytes) != nil { count += 1 }
        }
        return count
    }

    /// Tüm süreçlerin argümanlarında (`ps`) kaç satır sırrı içeriyor.
    static func processArgumentsContaining(_ needle: String) -> Int {
        let result = Shell.run("/bin/ps", ["-axww", "-o", "args="])
        return result.output.split(separator: "\n").filter { $0.contains(needle) }.count
    }

    /// Bu pid'in KERN_PROCARGS2 alanında sır var mı. macOS 27 başka süreçlerin ortamını bu yolla vermiyor (aynı
    /// kullanıcı olsa bile, yalnız argv döner); ortam taraması sahte ssh'ın kendi ortamını dosyaya yazmasıyla yapılır.
    static func processContains(_ pid: Int32, _ needle: String) -> Bool {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return false }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return false }
        return Data(buffer.prefix(size)).range(of: Data(needle.utf8)) != nil
    }
}

// MARK: Geçici sshd

/// Kullanıcı yetkisiyle, yalnız 127.0.0.1'de, rastgele portta `sshd`. Yalnız açık anahtarla giriş (root olmayan sshd
/// Mac şifresini doğrulayamaz; PAM ve hesap denemesi yapılmaz). Test paketi boyunca bir kez açılır.
final class TestSSHD: NSObject, XCTestObservation, @unchecked Sendable {
    static let shared: TestSSHD = {
        let server = TestSSHD()
        XCTestObservationCenter.shared.addTestObserver(server)
        return server
    }()

    let directory: URL
    private(set) var port = 0
    private(set) var hostKeyLine = ""
    private(set) var hostFingerprint = ""
    /// Yetkili kullanıcı anahtarları (ed25519 parolasız ve parolalı kopyası, ecdsa, rsa): yalnız bellekte; dosyaları
    /// silinir. Parolalı kopya az KDF turuyla (`-a 4`) yazılır; test süresi kısa kalsın.
    private(set) var userKey = Data()
    private(set) var protectedKey = Data()
    private(set) var ecdsaKey = Data()
    private(set) var rsaKey = Data()
    let passphrase = "gg-test-parola-" + UUID().uuidString.prefix(8)
    private(set) var otherHostKeyLine = ""
    private(set) var startError: String?
    private var process: Process?

    private override init() {
        directory = (try? makeShortTempDirectory("ggsshd")) ?? URL(fileURLWithPath: "/nonexistent")
        super.init()
        do {
            try setUp()
        } catch {
            startError = "\(error)"
        }
    }

    func testBundleDidFinish(_ testBundle: Bundle) {
        if let process, process.isRunning {
            process.terminate()
            process.waitUntilExit()
        }
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.removeItem(atPath: Self.recordPath)
    }

    /// Çöken ya da yarıda kesilen bir test koşusunun bıraktığı sshd'nin kimliği (pid + başlangıç + yol).
    private static var recordPath: String { NSTemporaryDirectory() + "gateglance-test-sshd.json" }

    /// Önceki koşudan kalan sshd yalnız kaydedilen kimlik birebir tutarsa durdurulur.
    private static func stopLeftoverFromPreviousRun() {
        guard let data = FileManager.default.contents(atPath: recordPath),
              let identity = try? JSONDecoder().decode(SSHProcessIdentity.self, from: data) else { return }
        _ = ProcessControl.signal(identity, SIGTERM)
        try? FileManager.default.removeItem(atPath: recordPath)
    }

    func require() throws {
        if let startError { throw XCTSkip("Geçici sshd açılamadı: \(startError)") }
    }

    private func keygen(_ name: String, type: [String] = ["-t", "ed25519"], passphrase: String = "") throws -> URL {
        let url = directory.appendingPathComponent(name)
        let result = Shell.run("/usr/bin/ssh-keygen", ["-q"] + type + ["-N", passphrase, "-C", "", "-f", url.path])
        guard result.status == 0 else { throw NSError(domain: "keygen", code: Int(result.status)) }
        return url
    }

    private func setUp() throws {
        Self.stopLeftoverFromPreviousRun()
        let hostKey = try keygen("host")
        let user = try keygen("user")
        let protected = directory.appendingPathComponent("user-protected")
        try FileManager.default.copyItem(at: user, to: protected)
        let change = Shell.run("/usr/bin/ssh-keygen", ["-q", "-p", "-a", "4", "-P", "", "-N", passphrase, "-f", protected.path])
        guard change.status == 0 else { throw NSError(domain: "keygen", code: 2) }
        let other = try keygen("other-host")
        let ecdsa = try keygen("user-ecdsa", type: ["-t", "ecdsa", "-b", "384"])
        let rsa = try keygen("user-rsa", type: ["-t", "rsa", "-b", "2048"])

        userKey = try Data(contentsOf: user)
        protectedKey = try Data(contentsOf: protected)
        ecdsaKey = try Data(contentsOf: ecdsa)
        rsaKey = try Data(contentsOf: rsa)
        hostKeyLine = try Self.keyLine(hostKey.appendingPathExtension("pub"))
        otherHostKeyLine = try Self.keyLine(other.appendingPathExtension("pub"))
        hostFingerprint = String(Shell.run("/usr/bin/ssh-keygen", ["-lf", hostKey.appendingPathExtension("pub").path]).output
            .split(separator: " ")[1])
        // Özel anahtar dosyaları silinir: testler anahtarı yalnız bellekten verir.
        let authorized = try [user, ecdsa, rsa].map { try String(contentsOf: $0.appendingPathExtension("pub"), encoding: .utf8) }.joined()
        try authorized.write(to: directory.appendingPathComponent("authorized_keys"), atomically: true, encoding: .utf8)
        for url in [user, protected, other, ecdsa, rsa] {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: url.appendingPathExtension("pub"))
        }
        chmod(directory.appendingPathComponent("authorized_keys").path, 0o600)

        for _ in 0..<5 {
            port = Self.freePort()
            let config = """
            ListenAddress 127.0.0.1
            Port \(port)
            HostKey \(hostKey.path)
            AuthorizedKeysFile \(directory.path)/authorized_keys
            PidFile none
            UsePAM no
            StrictModes no
            PasswordAuthentication no
            KbdInteractiveAuthentication no
            PermitUserRC no
            PermitUserEnvironment no
            MaxSessions 10
            MaxStartups 64
            PerSourcePenalties no
            Subsystem sftp /usr/libexec/sftp-server
            LogLevel ERROR
            """
            let configURL = directory.appendingPathComponent("sshd_config")
            try config.write(to: configURL, atomically: true, encoding: .utf8)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/sshd")
            process.arguments = ["-D", "-e", "-f", configURL.path]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle(forWritingAtPath: "/dev/null")
            try process.run()
            if Self.waitForPort(port, timeout: 3), process.isRunning {
                self.process = process
                if let identity = ProcessInfoReader.identity(of: process.processIdentifier),
                   let data = try? JSONEncoder().encode(identity) {
                    FileManager.default.createFile(atPath: Self.recordPath, contents: data, attributes: [.posixPermissions: 0o600])
                }
                return
            }
            process.terminate()
            process.waitUntilExit()
        }
        throw NSError(domain: "sshd", code: 1)
    }

    static func keyLine(_ url: URL) throws -> String {
        let parts = try String(contentsOf: url, encoding: .utf8).split(separator: " ")
        return "\(parts[0]) \(parts[1])".trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func freePort() -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        _ = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) } }
        return Int(UInt16(bigEndian: address.sin_port))
    }

    static func waitForPort(_ port: Int, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            address.sin_port = UInt16(port).bigEndian
            let result = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            close(fd)
            if result == 0 { return true }
            usleep(20_000)
        }
        return false
    }
}

// MARK: Test ortamı

/// Bir testin klasörleri, taklit hizmeti, yöneticisi ve istemci ssh ayarı.
final class SSHTestContext {
    let root: URL
    let base: URL
    let home: URL
    let configPath: String
    let service = TestSSHServerService()
    let manager: SSHSessionManager
    let configuration: SSHSessionConfiguration
    let currentUser = NSUserName()

    init(
        codeIdentity: GGSSHCodeIdentity = TestBinaries.ggSSHIdentity, ggSSHPath: String = TestBinaries.ggSSH,
        sshPath: String = "/usr/bin/ssh", openTimeout: TimeInterval = 10, runFileLifetime: TimeInterval = 10
    ) throws {
        root = try makeShortTempDirectory("ggs")
        base = root.appendingPathComponent("b")
        home = root.appendingPathComponent("h")
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".ssh"), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        configPath = home.appendingPathComponent(".ssh/config").path
        var configuration = SSHSessionConfiguration(
            layout: SSHRunLayout(base: base), ggSSHPath: ggSSHPath, sshConfigPath: configPath,
            homeDirectory: home.path, codeIdentity: codeIdentity
        )
        configuration.sshPath = sshPath
        configuration.openTimeout = openTimeout
        configuration.runFileLifetime = runFileLifetime
        self.configuration = configuration
        manager = SSHSessionManager(configuration: configuration, serverService: service)
    }

    /// İstemci ayarı: GateGlance bloğu + kullanıcının sonraki blokları (bilinen anahtarlar geçici dosyada).
    /// `includeBlock: false` kullanıcının bağlayıcısız (bugünkü) ayarıdır.
    func clientConfigText(extra: String = "", ggSSHPath: String = TestBinaries.ggSSH, includeBlock: Bool = true,
                          batchMode: Bool = true) throws -> String {
        let block = includeBlock
            ? try SSHConfigBuilder.connectorBlock(ggSSHPath: ggSSHPath, runDirectory: configuration.layout.runDirectory) : ""
        let sshd = TestSSHD.shared
        let knownHosts = root.appendingPathComponent("known_hosts")
        try "[127.0.0.1]:\(sshd.port) \(sshd.hostKeyLine)\n".write(to: knownHosts, atomically: true, encoding: .utf8)
        return block + extra + """
        Host *
          UserKnownHostsFile \(knownHosts.path)
          GlobalKnownHostsFile /dev/null
          StrictHostKeyChecking yes
          IdentityFile none
          ConnectTimeout 5
        \(batchMode ? "  BatchMode yes" : "")

        """
    }

    func writeClientConfig(extra: String = "", ggSSHPath: String = TestBinaries.ggSSH, includeBlock: Bool = true,
                           batchMode: Bool = true, to path: String? = nil) throws {
        let text = try clientConfigText(extra: extra, ggSSHPath: ggSSHPath, includeBlock: includeBlock, batchMode: batchMode)
        try text.write(toFile: path ?? configPath, atomically: true, encoding: .utf8)
    }

    var clientEnvironment: [String: String] {
        ["HOME": home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "SHELL": "/bin/sh", "LANG": "C",
         "GG_SSH_DIR": base.path, "USER": currentUser]
    }

    @discardableResult
    func ssh(_ arguments: [String], environment extra: [String: String] = [:], config: String? = nil,
             timeout: TimeInterval = 15) -> CommandResult {
        Shell.run("/usr/bin/ssh", ["-F", config ?? configPath] + arguments,
                  environment: clientEnvironment.merging(extra) { _, new in new }, timeout: timeout)
    }

    /// Arka planda süren ssh oturumu (ör. `sleep 20`). Bağlantı düşünce uzaktaki komut (pty yok) süresi dolana kadar
    /// sshd tarafında yaşar; testin sshd'si yereldir, komut kendiliğinden biter.
    func backgroundSSH(_ arguments: [String]) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = ["-F", configPath] + arguments
        process.environment = clientEnvironment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        return process
    }

    func passwordlessServer(alias: String = "sunucu1", hostKeys: [String]? = nil) -> SSHServer {
        let sshd = TestSSHD.shared
        return SSHServer(alias: alias, host: "127.0.0.1", port: sshd.port, username: currentUser, mode: .passwordless,
                         accessEnabled: true, hostKeys: hostKeys ?? [sshd.hostKeyLine])
    }

    func syncEntries() async {
        await manager.serversChanged(service.entries())
    }

    func cleanup() async {
        await manager.stop()
        try? FileManager.default.removeItem(at: root)
    }
}

/// Uygulamanın başlattığı süreçler dışında çocuk kalmadı mı: kaydedilen pid'lerin hepsi ölü.
func allGone(_ identities: [SSHProcessIdentity]) -> Bool {
    identities.allSatisfy { identity in
        guard let live = ProcessInfoReader.identity(of: identity.pid) else { return true }
        return !live.sameStart(as: identity)
    }
}

// MARK: Test ajanı ve sahte ssh

/// Testin kendi ssh-agent'ı (kullanıcının ajanı değil). Anahtar stdin'den verilir.
final class TestAgent {
    let socket: String
    private let process: Process

    init(key: Data, directory: URL) throws {
        socket = directory.appendingPathComponent("ajan").path
        process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-agent")
        process.arguments = ["-D", "-a", socket]
        process.environment = ["PATH": "/usr/bin:/bin"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        let deadline = Date().addingTimeInterval(3)
        while PrivateFiles.lstatInfo(socket) == nil, Date() < deadline { usleep(5_000) }
        let add = Shell.run("/usr/bin/ssh-add", ["-q", "-"], environment: ["SSH_AUTH_SOCK": socket, "PATH": "/usr/bin:/bin"], input: key)
        guard add.status == 0 else { throw NSError(domain: "ssh-add", code: Int(add.status)) }
    }

    func stop() {
        guard process.isRunning else { return }
        process.terminate()
        process.waitUntilExit()
    }
}

/// Şifre sorma yolunu denemek için sahte `ssh` (zsh). Gerçek ssh gibi askpass'i doğrudan kendi çocuğu olarak çağırır,
/// yanıtın özetini `beklenen` ile karşılaştırır; doğruysa ControlPath'te dinleyen soket açar ve bekler, değilse
/// "Permission denied" yazıp çıkar. Şifre argüman, ortam ya da dosyaya girmez (özet boruyla hesaplanır).
/// İstem gerçek ssh'ınki gibi argümandaki `User` ve `HostKeyAlias`'tan kurulur (`<kullanıcı>@<takma ad>'s password: `).
/// Klasördeki işaret dosyaları: `bekle` varsa `devam` oluşana kadar bekler; `ikinci` varsa askpass'i ikinci kez çağırır
/// ve sonucu (`dolu`/`bos`) `ikinci-sonuc`a yazar. Her çağrı pid'ini `cagri`ya ekler, aldığı ortamı `ortam`a yazar
/// (ortam yalnız uygulamanın kurduğu test değişkenleridir; sızıntı taraması ve saldırgan benzetimi için).
enum FakeSSH {
    static let script = """
    #!/bin/zsh -f
    zmodload zsh/net/socket || exit 90
    zmodload zsh/zselect || exit 91
    dir=${0:h}
    cp=""
    user=gguser
    keyalias=127.0.0.1
    for a in "$@"; do
      case $a in
        (ControlPath=*) cp=${a#ControlPath=} ;;
        (User=*) user=${a#User=} ;;
        (HostKeyAlias=*) keyalias=${a#HostKeyAlias=} ;;
      esac
    done
    prompt="${user}@${keyalias}'s password: "
    print -r -- $$ >> $dir/cagri
    export > $dir/ortam
    if [[ -e $dir/bekle ]]; then
      while [[ ! -e $dir/devam ]]; do zselect -t 2 || :; done
    fi
    "$SSH_ASKPASS" "$prompt" | IFS= read -r pw
    sum=$(print -rn -- "$pw" | /usr/bin/shasum -a 256)
    pw=""
    if [[ -e $dir/ikinci ]]; then
      "$SSH_ASKPASS" "$prompt" | IFS= read -r pw2
      if [[ -n $pw2 ]]; then print dolu >> $dir/ikinci-sonuc; else print bos >> $dir/ikinci-sonuc; fi
      pw2=""
    fi
    if [[ ${sum%% *} != $(<$dir/beklenen) ]]; then
      print -u2 -- "gguser@127.0.0.1: Permission denied (password,keyboard-interactive)."
      exit 255
    fi
    trap 'rm -f -- $cp; exit 0' TERM INT HUP
    zsocket -l $cp || exit 92
    while :; do zselect -t 100 || :; done

    """

    /// `directory/ssh` yazar ve yolunu döner.
    static func install(in directory: URL, expectedPassword: String) throws -> String {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let path = directory.appendingPathComponent("ssh").path
        try script.write(toFile: path, atomically: true, encoding: .utf8)
        chmod(path, 0o755)
        try setExpected(expectedPassword, in: directory)
        return path
    }

    static func setExpected(_ password: String, in directory: URL) throws {
        let digest = SHA256Hex.of(password)
        try digest.write(to: directory.appendingPathComponent("beklenen"), atomically: true, encoding: .utf8)
    }

    /// Son çağrının ortamı: ad -> değer.
    static func environment(in directory: URL) -> [String: String] {
        let text = (try? String(contentsOf: directory.appendingPathComponent("ortam"), encoding: .utf8)) ?? ""
        var result: [String: String] = [:]
        for line in text.split(separator: "\n") {
            guard let equal = line.firstIndex(of: "=") else { continue }
            result[String(line[..<equal])] = String(line[line.index(after: equal)...])
        }
        return result
    }

    static func calls(in directory: URL) -> Int {
        ((try? String(contentsOf: directory.appendingPathComponent("cagri"), encoding: .utf8)) ?? "").split(separator: "\n").count
    }
}

enum SHA256Hex {
    static func of(_ text: String) -> String {
        let result = Shell.run("/usr/bin/shasum", ["-a", "256"], input: Data(text.utf8))
        return String(result.output.prefix { $0 != " " })
    }
}

/// gg-ssh'i doğrudan çalıştırır (stdout ayrı boruda). Süre ölçülür.
struct GGSSHRun {
    var status: Int32
    var stdout: String
    var stderr: String
    var seconds: TimeInterval
}

func runGGSSH(_ arguments: [String], environment: [String: String], path: String = TestBinaries.ggSSH, timeout: TimeInterval = 10) -> GGSSHRun {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.environment = environment
    let out = Pipe()
    let err = Pipe()
    process.standardOutput = out
    process.standardError = err
    process.standardInput = FileHandle.nullDevice
    let start = Date()
    do { try process.run() } catch { return GGSSHRun(status: -1, stdout: "", stderr: "\(error)", seconds: 0) }
    let deadline = start.addingTimeInterval(timeout)
    while process.isRunning, Date() < deadline { usleep(2_000) }
    if process.isRunning { process.terminate(); process.waitUntilExit() }
    let seconds = Date().timeIntervalSince(start)
    let stdout = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    let stderr = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    return GGSSHRun(status: process.terminationStatus, stdout: stdout, stderr: stderr, seconds: seconds)
}

// MARK: Ham unix soketi

/// gg-ssh'i uygulamasız, ölü ya da donmuş soketle denemek ve sunucuya ham istek yollamak için.
enum UnixSocketTools {
    static func address(_ path: String) -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = Array(path.utf8)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (index, byte) in bytes.enumerated() { raw[index] = byte }
            raw[bytes.count] = 0
        }
        return address
    }

    private static func bindSocket(_ path: String) -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = address(path)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        precondition(result == 0, "bind: \(errno)")
        return fd
    }

    /// Dinler ama hiç kabul etmez: donmuş uygulama. Dönen fd kapatılmalı.
    static func listenWithoutAccepting(at path: String) -> Int32 {
        let fd = bindSocket(path)
        listen(fd, 8)
        return fd
    }

    /// Dosyası kalan ama dinleyeni olmayan soket: çökmüş uygulama.
    static func deadSocket(at path: String) {
        close(bindSocket(path))
    }

    /// Bağlanır, baytları yollar, karşı taraf kapatana ya da süre dolana kadar okur.
    static func exchange(_ path: String, send bytes: [UInt8], timeout: TimeInterval) -> (reply: String, closedByPeer: Bool, seconds: TimeInterval) {
        let start = Date()
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(fd) }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var address = address(path)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else { return ("", true, 0) }
        if !bytes.isEmpty { _ = bytes.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) } }
        var reply: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 256)
        while true {
            let remaining = timeout - Date().timeIntervalSince(start)
            guard remaining > 0 else { return (String(decoding: reply, as: UTF8.self), false, Date().timeIntervalSince(start)) }
            var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&poller, 1, Int32(remaining * 1000)) == 1 else { continue }
            let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if count <= 0 { return (String(decoding: reply, as: UTF8.self), true, Date().timeIntervalSince(start)) }
            reply.append(contentsOf: buffer[0..<count])
        }
    }
}

// MARK: Test anahtarları

/// ssh-keygen ile çalışma anında üretilen anahtarlar. Dosyalar geçici klasörde üretilir, belleğe okunur ve silinir;
/// depoya özel anahtar girmez.
enum TestKeys {
    struct Generated {
        var privateKey: Data
        /// `.pub` dosyasındaki tel biçimi açık anahtar.
        var publicBlob: Data
        var publicLine: String
    }

    /// - Parameters: `format` ssh-keygen `-m` (PEM, PKCS8), `cipher` `-Z`, `rounds` `-a`.
    static func generate(type: String, bits: Int? = nil, passphrase: String = "", format: String? = nil,
                         cipher: String? = nil, rounds: Int? = nil) throws -> Generated {
        let directory = try makeShortTempDirectory("ggkey")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("k").path
        var arguments = ["-q", "-t", type, "-N", passphrase, "-C", "", "-f", file]
        if let bits { arguments += ["-b", String(bits)] }
        if let format { arguments += ["-m", format] }
        if let cipher { arguments += ["-Z", cipher] }
        if let rounds { arguments += ["-a", String(rounds)] }
        let result = Shell.run("/usr/bin/ssh-keygen", arguments, environment: ["PATH": "/usr/bin:/bin"])
        guard result.status == 0 else { throw NSError(domain: "ssh-keygen", code: Int(result.status), userInfo: [NSDebugDescriptionErrorKey: result.output]) }
        let line = try TestSSHD.keyLine(URL(fileURLWithPath: file + ".pub"))
        let blob = Data(base64Encoded: String(line.split(separator: " ")[1]))!
        return Generated(privateKey: try Data(contentsOf: URL(fileURLWithPath: file)), publicBlob: blob, publicLine: line)
    }

    /// PEM zırhı (64 sütun).
    static func armor(_ der: Data, label: String, headers: [String] = []) -> Data {
        let body = der.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        var text = "-----BEGIN \(label)-----\n"
        if !headers.isEmpty { text += headers.joined(separator: "\n") + "\n\n" }
        text += body + "\n-----END \(label)-----\n"
        return Data(text.utf8)
    }

    /// `-----BEGIN X-----` gövdesinin çözülmüş baytları.
    static func dearmor(_ pem: Data) -> Data {
        let lines = String(decoding: pem, as: UTF8.self).split(separator: "\n").filter { !$0.hasPrefix("-----") }
        return Data(base64Encoded: lines.joined())!
    }

    /// Tel biçiminde `openssh-key-v1` kabuğu (şifresiz), testin istediği tür ve alanlarla.
    static func openSSHContainer(cipher: String = "none", kdf: String = "none", kdfOptions: Data = Data(), keyCount: UInt32 = 1,
                                 publicBlob: Data, privateSection: Data) -> Data {
        var data = Data("openssh-key-v1\u{0}".utf8)
        func u32(_ value: UInt32) { data.append(contentsOf: withUnsafeBytes(of: value.bigEndian, Array.init)) }
        func string(_ value: Data) { u32(UInt32(value.count)); data.append(value) }
        string(Data(cipher.utf8))
        string(Data(kdf.utf8))
        string(kdfOptions)
        u32(keyCount)
        string(publicBlob)
        string(privateSection)
        return data
    }

    static func wireString(_ value: Data) -> Data {
        withUnsafeBytes(of: UInt32(value.count).bigEndian, { Data($0) }) + value
    }

    static func wireString(_ text: String) -> Data { wireString(Data(text.utf8)) }

    /// Şifresiz OpenSSH ed25519 dosyasındaki 32 baytlık gizli tohum (sızıntı taraması için). Özel bölümde
    /// `string(açık 32)` ardından `string(tohum 32 + açık 32)` gelir.
    static func ed25519Seed(_ privateKey: Data) -> Data? {
        let bytes = [UInt8](dearmor(privateKey))
        guard bytes.count > 4 + 64 + 32 else { return nil }
        for index in 32..<(bytes.count - 68) where bytes[index..<(index + 4)].elementsEqual([0, 0, 0, 0x40]) {
            if bytes[(index - 32)..<index].elementsEqual(bytes[(index + 36)..<(index + 68)]) {
                return Data(bytes[(index + 4)..<(index + 36)])
            }
        }
        return nil
    }

    /// ssh-add -l / ssh-keygen -l biçiminde parmak izi.
    static func fingerprint(_ publicBlob: Data) -> String {
        "SHA256:" + Data(SHA256.hash(data: publicBlob)).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }
}

/// Kancalardan (Sendable kapanış) değer taşımak için.
final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value { lock.withLock { stored } }

    func update(_ change: (inout Value) -> Void) { lock.withLock { change(&stored) } }
}

/// Ajan soketinin yerine konan sahte dinleyici (aynı kullanıcıdan saldırgan benzetimi). Gelen her baytı kaydeder;
/// kimlik isteğine verilen açık anahtarla yanıt verir (ssh imza istesin diye), diğer her şeye FAILURE.
final class FakeAgentListener: @unchecked Sendable {
    private let fd: Int32
    private let publicBlob: Data
    private let lock = NSLock()
    private var bytes: [UInt8] = []
    private var types: [UInt8] = []
    private var stopped = false
    private let finished = DispatchSemaphore(value: 0)

    init(path: String, publicBlob: Data) {
        self.publicBlob = publicBlob
        unlink(path)
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = UnixSocketTools.address(path)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        precondition(bound == 0, "bind: \(errno)")
        listen(fd, 8)
        Thread.detachNewThread { [self] in
            acceptLoop()
            finished.signal()
        }
    }

    var receivedBytes: [UInt8] { lock.withLock { bytes } }
    var messageTypes: [UInt8] { lock.withLock { types } }

    func stop() {
        guard lock.withLock({ () -> Bool in
            defer { stopped = true }
            return !stopped
        }) else { return }
        finished.wait()
        close(fd)
    }

    private func acceptLoop() {
        while !lock.withLock({ stopped }) {
            var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&poller, 1, 50) == 1 else { continue }
            let client = accept(fd, nil, nil)
            guard client >= 0 else { continue }
            var timeout = timeval(tv_sec: 5, tv_usec: 0)
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            var one: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            serve(client)
            close(client)
        }
    }

    private func readExactly(_ client: Int32, _ count: Int) -> [UInt8]? {
        var buffer = [UInt8](repeating: 0, count: count)
        var offset = 0
        while offset < count {
            let got = buffer.withUnsafeMutableBytes { read(client, $0.baseAddress! + offset, count - offset) }
            guard got > 0 else { return nil }
            offset += got
        }
        lock.withLock { bytes += buffer }
        return buffer
    }

    private func serve(_ client: Int32) {
        while let header = readExactly(client, 4) {
            let length = Int(header[0]) << 24 | Int(header[1]) << 16 | Int(header[2]) << 8 | Int(header[3])
            guard length > 0, length <= 256 * 1024, let message = readExactly(client, length) else { return }
            lock.withLock { types.append(message[0]) }
            var reply: [UInt8] = [SSHKeyAgent.failure]
            if message[0] == SSHKeyAgent.requestIdentities {
                reply = [SSHKeyAgent.identitiesAnswer, 0, 0, 0, 1] + Array(TestKeys.wireString(publicBlob)) + [0, 0, 0, 0]
            }
            let frame = withUnsafeBytes(of: UInt32(reply.count).bigEndian, Array.init) + reply
            guard frame.withUnsafeBytes({ write(client, $0.baseAddress, $0.count) }) == frame.count else { return }
        }
    }
}

/// Ajan imzasını açık anahtarla (CryptoKit / SecKey) doğrular; imzalayan koddan bağımsız.
enum SignatureCheck {
    private static func strings(_ data: Data) -> [Data] {
        var result: [Data] = []
        var offset = 0
        let bytes = [UInt8](data)
        while offset + 4 <= bytes.count {
            let length = Int(bytes[offset]) << 24 | Int(bytes[offset + 1]) << 16 | Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
            offset += 4
            guard length <= bytes.count - offset else { return [] }
            result.append(Data(bytes[offset..<(offset + length)]))
            offset += length
        }
        return result
    }

    private static func padded(_ value: Data, to size: Int) -> Data {
        let trimmed = value.drop { $0 == 0 }
        return Data(repeating: 0, count: max(0, size - trimmed.count)) + trimmed
    }

    /// İmza adı (ör. "rsa-sha2-256") ve geçerliliği.
    static func verify(signature: [UInt8], publicBlob: Data, data: Data) -> (algorithm: String, valid: Bool) {
        let parts = strings(Data(signature))
        let key = strings(publicBlob)
        guard parts.count == 2, let keyType = key.first.map({ String(decoding: $0, as: UTF8.self) }) else { return ("", false) }
        let algorithm = String(decoding: parts[0], as: UTF8.self)
        let raw = parts[1]
        switch keyType {
        case "ssh-ed25519":
            guard algorithm == keyType, let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: key[1]) else { return (algorithm, false) }
            return (algorithm, publicKey.isValidSignature(raw, for: data))
        case "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521":
            let pair = strings(raw)
            guard algorithm == keyType, pair.count == 2 else { return (algorithm, false) }
            switch keyType {
            case "ecdsa-sha2-nistp256":
                guard let publicKey = try? P256.Signing.PublicKey(x963Representation: key[2]),
                      let signature = try? P256.Signing.ECDSASignature(rawRepresentation: padded(pair[0], to: 32) + padded(pair[1], to: 32)) else { return (algorithm, false) }
                return (algorithm, publicKey.isValidSignature(signature, for: data))
            case "ecdsa-sha2-nistp384":
                guard let publicKey = try? P384.Signing.PublicKey(x963Representation: key[2]),
                      let signature = try? P384.Signing.ECDSASignature(rawRepresentation: padded(pair[0], to: 48) + padded(pair[1], to: 48)) else { return (algorithm, false) }
                return (algorithm, publicKey.isValidSignature(signature, for: data))
            default:
                guard let publicKey = try? P521.Signing.PublicKey(x963Representation: key[2]),
                      let signature = try? P521.Signing.ECDSASignature(rawRepresentation: padded(pair[0], to: 66) + padded(pair[1], to: 66)) else { return (algorithm, false) }
                return (algorithm, publicKey.isValidSignature(signature, for: data))
            }
        case "ssh-rsa":
            // RSAPublicKey ::= SEQUENCE { n, e }
            func integer(_ value: Data) -> Data {
                var content = Data(value.drop { $0 == 0 })
                if let first = content.first, first & 0x80 != 0 { content.insert(0, at: 0) }
                return Data([0x02]) + length(content.count) + content
            }
            func length(_ count: Int) -> Data {
                count < 0x80 ? Data([UInt8(count)]) : (count <= 0xff ? Data([0x81, UInt8(count)]) : Data([0x82, UInt8(count >> 8), UInt8(count & 0xff)]))
            }
            let body = integer(key[2]) + integer(key[1])
            let der = Data([0x30]) + length(body.count) + body
            let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary
            guard let publicKey = SecKeyCreateWithData(der as CFData, attributes, nil) else { return (algorithm, false) }
            let secAlgorithm: SecKeyAlgorithm
            switch algorithm {
            case "rsa-sha2-256": secAlgorithm = .rsaSignatureMessagePKCS1v15SHA256
            case "rsa-sha2-512": secAlgorithm = .rsaSignatureMessagePKCS1v15SHA512
            default: return (algorithm, false)
            }
            return (algorithm, SecKeyVerifySignature(publicKey, secAlgorithm, data as CFData, raw as CFData, nil))
        default:
            return (algorithm, false)
        }
    }
}
