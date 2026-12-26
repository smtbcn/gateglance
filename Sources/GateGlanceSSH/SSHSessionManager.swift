import CryptoKit
import Darwin
import Foundation
import GateGlanceCore

/// Yöneticinin yolları ve araçları. Üretimde `standard()`; testler geçici klasörler verir.
public struct SSHSessionConfiguration: Sendable {
    public var layout: SSHRunLayout
    /// Paketteki `Contents/MacOS/gg-ssh`.
    public var ggSSHPath: String
    /// `~/.ssh/config` (bağlayıcı ve "anahtarla atlanabilir" denetimi).
    public var sshConfigPath: String
    public var homeDirectory: String
    /// Askpass yanıtı için beklenen gg-ssh özeti. Boşsa askpass kapalıdır (şifreli giriş açılamaz).
    public var codeIdentity: GGSSHCodeIdentity
    public var sshPath = "/usr/bin/ssh"
    public var sshKeyscanPath = "/usr/bin/ssh-keyscan"
    /// `hazirla`nın ana bağlantıyı en çok bekleyeceği süre.
    public var openTimeout: TimeInterval = 20
    /// Üretilen ayar dosyasının diskte kalma süresi. Aynı ad için yanıt bekleyen `hazirla` varken dolsa da silinmez.
    public var runFileLifetime: TimeInterval = 10

    public init(layout: SSHRunLayout, ggSSHPath: String, sshConfigPath: String, homeDirectory: String, codeIdentity: GGSSHCodeIdentity) {
        self.layout = layout
        self.ggSSHPath = ggSSHPath
        self.sshConfigPath = sshConfigPath
        self.homeDirectory = homeDirectory
        self.codeIdentity = codeIdentity
    }

    /// Üretim ayarı: `~/.gateglance`, paketteki gg-ssh, `~/.ssh/config`, özet uygulamanın kendi imzasından.
    /// Ev klasörü HOME'dan değil kullanıcı veritabanından okunur (ssh de `~`'yi böyle açar).
    public static func standard(bundle: Bundle = .main) -> SSHSessionConfiguration {
        let home: String
        if let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir {
            home = String(cString: directory)
        } else {
            home = NSHomeDirectory()
        }
        let executableDirectory = bundle.executableURL?.deletingLastPathComponent()
            ?? bundle.bundleURL.appendingPathComponent("Contents/MacOS")
        return SSHSessionConfiguration(
            layout: SSHRunLayout(base: URL(fileURLWithPath: home).appendingPathComponent(".gateglance")),
            ggSSHPath: executableDirectory.appendingPathComponent("gg-ssh").path,
            sshConfigPath: home + "/.ssh/config",
            homeDirectory: home,
            codeIdentity: .fromOwnSignature()
        )
    }
}

public enum SSHSessionError: Error, Equatable, Sendable {
    /// Başka bir uygulama örneği soketi dinliyor.
    case alreadyRunning
    case insecureDirectory
    case pathTooLong
    case socketUnavailable

    public var message: String {
        switch self {
        case .alreadyRunning: return "GateGlance'in başka bir kopyası SSH soketini kullanıyor."
        case .insecureDirectory: return "~/.gateglance klasörü güvenli değil (sahibi ya da türü uygun değil)."
        case .pathTooLong: return "Ev klasörü yolu çok uzun; SSH soketi açılamıyor."
        case .socketUnavailable: return "SSH soketi açılamadı."
        }
    }
}

/// Şifresiz sunucuların ana bağlantılarını, gg-ssh soketini ve `~/.ssh/config` bağlayıcısını yönetir.
///
/// - Ana bağlantı ilk `ssh sunucu1` çağrısında açılır (`/usr/bin/ssh -F /dev/null -N -M`, temiz ortam); aynı sunucu
///   için eşzamanlı istekler tek açılışı bekler.
/// - Sır yalnız açılış sırasında `loginSecret` ile istenir, deneme bitince bırakılır (`Secret` kendini sıfırlar).
///   Şifre askpass ile verilir. Anahtar uygulamada açılır (parolası da) ve uygulamadan çıkmaz: giriş süresince
///   uygulamanın içindeki tek anahtarlı ajan (`SSHKeyAgent`) yalnız başlattığı ana `ssh`'a imza verir; ssh-agent ve
///   ssh-add kullanılmaz. Giriş bitince ajan kapanır, anahtar bırakılır.
/// - Yanlış şifrede yeniden deneme yok: aynı sır kasada durdukça (anahtarlı özetle karşılaştırılır) şifre yeniden
///   yollanmaz. Kayıt değişince, sır değişince ya da `close(id:)` çağrılınca engel kalkar.
/// - Kopan bağlantı (`ServerAliveInterval`) kapanmış sayılır ve sonraki `ssh` çağrısında yeniden açılır.
public actor SSHSessionManager: SSHSessionService {
    public nonisolated let configuration: SSHSessionConfiguration
    private let serverService: SSHServerService
    private let builder: SSHConfigBuilder
    private var layout: SSHRunLayout { configuration.layout }

    private var running = false
    private var entries: [SSHServerEntry] = []
    private var masters: [UUID: Master] = [:]
    private var openings: [UUID: Task<SSHSessionState, Never>] = [:]
    private var states: [UUID: SSHSessionState] = [:]
    private var closedReasons: [UUID: SSHClosedReason] = [:]
    private var blocks: [UUID: Block] = [:]
    private var attempts: [String: AskpassAttempt] = [:]
    private var children: [Int32: ChildProcess] = [:]
    private var registry: ProcessRegistry
    private var socketServer: GGSocketServer?
    private var observers: [UUID: AsyncStream<[UUID: SSHSessionState]>.Continuation] = [:]
    private var runFileStamps: [String: Int] = [:]
    /// Ana bağlantıyı bekleyen `hazirla` sayısı (ada göre). Bekleyen varken ayar dosyası süresi dolsa da silinmez:
    /// gg-ssh yanıt beklerken (en çok 40 sn) yer tutucu diskte kalır.
    private var pendingPrepares: [String: Int] = [:]
    private var counter = 0
    private let fingerprintKey = SymmetricKey(size: .bits256)
    /// Sürmekte olan açılışların numarası; `close(id:)` numarayı iptal kümesine koyar.
    private var openingGenerations: [UUID: Int] = [:]
    private var cancelledGenerations: Set<Int> = []
    private var eventObservers: [UUID: AsyncStream<ActivityEvent>.Continuation] = [:]
    /// Girişi doğrulanmış (soketi ana bağlantıya bağlı görülmüş) ssh süreçleri; yalnız ana sayfadaki bilgi içindir.
    private var enteredSessions: [EnteredSession] = []
    /// İzlenen (henüz bağlı görülmemiş ya da bağlı) ssh süreçleri: aynı süreç iki kez izlenmez.
    private var watchedSessions: Set<ProcessKey> = []
    private var activeWatchers = 0
    /// ssh sürecini başlatan programın adını bulur. Testler yavaş ya da başarısız bir çözücü takabilir.
    private var programResolver: @Sendable (SSHProcessIdentity) async -> String? = { ssh in ProgramProbe.programName(for: ssh) }
    /// Testler için: ajan soketi hazır olunca, ssh başlamadan önce çağrılır.
    private var agentReadyHook: (@Sendable (String) async -> Void)?

    // Testler için sayaçlar.
    private(set) var masterSpawnCount = 0
    private(set) var loginSecretRequests = 0
    /// Anahtarın uygulamada açılma denemesi (parola dahil).
    private(set) var keyLoadCount = 0
    private(set) var prepareRequests = 0
    private(set) var askpassAnswers = 0
    private(set) var askpassRefusals = 0

    /// pid + başlangıç zamanı: süreç kimliği (yol olmadan).
    struct ProcessKey: Hashable, Sendable {
        let pid: Int32
        let startSeconds: Int64
        let startMicroseconds: Int64

        init(_ identity: SSHProcessIdentity) {
            pid = identity.pid
            startSeconds = identity.startSeconds
            startMicroseconds = identity.startMicroseconds
        }
    }

    struct EnteredSession {
        let serverID: UUID
        let identity: SSHProcessIdentity
        let program: String?
    }

    /// Bir `hazirla` isteğinden sonra ssh'ın kontrol soketine bağlanmasını en çok bu kadar bekler: ilk saniye 20 ms,
    /// sonrası 100 ms aralıkla.
    static let watchFastPhase: Duration = .seconds(1)
    static let watchTotal: Duration = .seconds(10)
    static let maxWatchers = 32
    /// `engellendi` yanıtından önce program adı için beklenen en çok süre: gg-ssh çıkınca ssh de çıkar, süreç ağacı kaybolur.
    static let blockedNameBudget: Duration = .milliseconds(150)
    static let unknownProgram = ServerUsage.unknownProgram

    struct Master {
        let process: ChildProcess
        let server: SSHServer
        let controlPath: String
        let generation: Int
    }

    enum Block: Equatable {
        /// Bu sırla giriş reddedildi; sır değişmedikçe yeniden denenmez.
        case wrongCredentials(Data)
        /// Sunucu anahtarı kayıttakiyle uyuşmadı; kayıt değişmedikçe yeniden denenmez.
        case hostKeyChanged(SSHServer)
    }

    /// Bir askpass hakkı: yalnız bu süreç (pid + başlangıç zamanı), yalnız bu istem türü, en çok `remaining` kez.
    final class AskpassAttempt {
        let process: SSHProcessIdentity
        let kind: AskpassVerifier.PromptKind
        let secret: Secret?
        /// İstemin başında beklenen kullanıcı ve sunucu adları (`HostKeyAlias` ve adres).
        let user: String
        let hosts: [String]
        var remaining: Int
        var delivered = false
        var verificationFailed = false

        init(process: SSHProcessIdentity, kind: AskpassVerifier.PromptKind, secret: Secret?, user: String = "", hosts: [String] = []) {
            self.process = process
            self.kind = kind
            self.secret = secret
            self.user = user
            self.hosts = hosts
            remaining = secret == nil ? 0 : 1
        }
    }

    public init(configuration: SSHSessionConfiguration, serverService: SSHServerService) {
        self.configuration = configuration
        self.serverService = serverService
        builder = SSHConfigBuilder(layout: configuration.layout, ggSSHPath: configuration.ggSSHPath)
        registry = ProcessRegistry(file: configuration.layout.registryPath)
    }

    // MARK: Yaşam döngüsü

    public func start() async throws {
        guard !running else { return }
        do {
            try layout.validate()
        } catch {
            throw SSHSessionError.pathTooLong
        }
        do {
            for directory in [layout.base.path, layout.runDirectory, layout.masterDirectory, layout.knownHostsDirectory] {
                try PrivateFiles.ensureDirectory(directory)
            }
        } catch {
            throw SSHSessionError.insecureDirectory
        }
        let server = GGSocketServer(path: layout.socketPath, handlers: GGSocketHandlers(
            prepare: { [weak self] peer, alias, wait in
                // Yalnız birkaç engelsiz proc_pidinfo çağrısı: ssh'ın kimliği. Bulunamazsa giriş olduğu gibi sürer.
                let ssh = ProgramProbe.findSSH(startingAt: peer.pid)
                return await self?.prepare(alias: alias, ssh: ssh, wait: wait) ?? false
            },
            askpass: { [weak self] peer, nonce, prompt in await self?.answerAskpass(peer: peer, nonce: nonce, prompt: prompt) },
            blocked: { [weak self] peer, alias in
                let ssh = ProgramProbe.findSSH(startingAt: peer.pid)
                await self?.recordBlocked(alias: alias, ssh: ssh)
            }
        ))
        do {
            try server.start()
        } catch GGSocketServer.StartError.alreadyRunning {
            throw SSHSessionError.alreadyRunning
        } catch {
            throw SSHSessionError.socketUnavailable
        }
        // Soket bizde: önceki (çökmüş) çalışmadan kalanlar temizlenir.
        registry.cleanUpPreviousRun()
        cleanStaleFiles()
        socketServer = server
        running = true
        if let list = try? await serverService.servers() { entries = list }
    }

    public func stop() async {
        guard running else { return }
        running = false
        socketServer?.stop()
        socketServer = nil
        attempts.removeAll()
        // Engeller bu çalışmaya ait: yeniden başlayınca kayıtlı sırlar yeniden denenebilir.
        blocks.removeAll()
        cancelledGenerations.formUnion(openingGenerations.values)
        let live = Array(children.values)
        for child in live { await child.terminate(grace: 1) }
        for (id, master) in masters {
            unlink(master.controlPath)
            states[id] = .closed
        }
        masters.removeAll()
        children.removeAll()
        enteredSessions.removeAll()
        cleanStaleFiles()
        for id in states.keys { states[id] = .closed }
        emit()
    }

    public func serversChanged(_ newEntries: [SSHServerEntry]) async {
        let old = entries
        entries = newEntries
        // Soket bizde değilse (başlamadı ya da başka kopya çalışıyor) hiçbir dosyaya dokunulmaz: ayar dosyaları
        // soketi tutan kopyanındır.
        guard running else { return }
        let current = Dictionary(newEntries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for (id, master) in masters {
            guard let entry = current[id], Self.compatible(master.server, entry.server) else {
                await closeMaster(id)
                continue
            }
        }
        for entry in old where current[entry.id] != entry {
            // Değişen ya da silinen kaydın ayar dosyası silinir; engeller kalkar (kullanıcı düzeltmiş olabilir).
            removeRunFile(alias: entry.server.alias)
            blocks[entry.id] = nil
            if current[entry.id] == nil {
                states[entry.id] = nil
                closedReasons[entry.id] = nil
            }
        }
        emit()
    }

    public func close(id: UUID) async {
        blocks[id] = nil
        // Açılış sürüyorsa iptal edilir: ssh sonlandırılır, durum kapalı kalır.
        if let generation = openingGenerations[id] { cancelledGenerations.insert(generation) }
        await closeMaster(id)
        if states[id] != nil { setState(id, .closed) }
    }

    public func open(id: UUID) async -> SSHSessionState {
        guard running, let entry = entries.first(where: { $0.id == id }) else { return .failed(.other("Sunucu bulunamadı.")) }
        guard entry.server.accessEnabled, entry.server.mode == .passwordless else {
            return .failed(.other(SSHServiceError.accessDenied.message))
        }
        return await ensureMaster(entry)
    }

    public func scanHostKeys(host: String, port: Int) async throws -> [SSHHostKey] {
        try await SSHHostKeyScanner.scan(host: host, port: port, keyscanPath: configuration.sshKeyscanPath)
    }

    public func stateUpdates() async -> AsyncStream<[UUID: SSHSessionState]> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: [UUID: SSHSessionState].self, bufferingPolicy: .bufferingNewest(1))
        observers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeObserver(id) }
        }
        continuation.yield(states)
        return stream
    }

    // MARK: Bağlayıcı

    public nonisolated var connector: SSHConfigConnector {
        // Denetimde `${HOME}` uygulamanın ev klasörüdür (ssh `~`'yi de böyle açar); SSH_AUTH_SOCK uygulamanın ortamından.
        SSHConfigConnector(
            configPath: configuration.sshConfigPath, ggSSHPath: configuration.ggSSHPath,
            runDirectory: configuration.layout.runDirectory, sshPath: configuration.sshPath,
            environment: SSHConfigConnector.ownEnvironment().merging(["HOME": configuration.homeDirectory]) { _, home in home }
        )
    }

    public func connectorStatus() async -> SSHConnectorStatus {
        connector.status()
    }

    public func installConnector() async throws {
        let connector = self.connector
        try await Task.detached { _ = try connector.install() }.value
    }

    public func removeConnector() async throws {
        let connector = self.connector
        try await Task.detached { _ = try connector.remove() }.value
    }

    /// `~/.ssh/config` bu sunucuya anahtarla girmeye izin veriyor olabilir mi (yalnız bool).
    public nonisolated func keyBypassPossible(for server: SSHServer) -> Bool {
        SSHKeyBypassCheck.hasUsableKey(
            configPath: configuration.sshConfigPath, host: server.host, port: server.port,
            username: server.username, homeDirectory: configuration.homeDirectory
        )
    }

    // MARK: hazirla

    /// gg-ssh `hazirla`. Ad kayıtlıysa ayar dosyasını yazar ve true döner; değilse false (ssh normal davranır).
    func prepare(alias: String, ssh: SSHProcessIdentity? = nil, wait: @escaping @Sendable () -> Void) async -> Bool {
        prepareRequests += 1
        guard running, SSHConfigValues.isValidAlias(alias), let entry = entries.first(where: { $0.server.alias == alias }) else {
            return false
        }
        if let immediate = immediateConfig(for: entry) { return granted(writeRun(entry.server, immediate), immediate, entry.server, ssh) }
        // Şifresiz, ana bağlantı yok: yer tutucu "kapalı" ayar yazılır, gg-ssh'e "bekle" denir. Yer tutucu yanıt
        // yazılana kadar silinmez; gg-ssh'in süresi dolsa da ssh onu okur ve kullanıcının ayarına düşmez.
        pendingPrepares[alias, default: 0] += 1
        _ = writeRun(entry.server, .closed(.timeout))
        wait()
        let result = await ensureMaster(entry)
        pendingPrepares[alias, default: 1] -= 1
        if pendingPrepares[alias] == 0 { pendingPrepares[alias] = nil }
        guard running, let current = entries.first(where: { $0.id == entry.id }), current.server.alias == alias else {
            removeRunFile(alias: alias)
            return false
        }
        if let immediate = immediateConfig(for: current) { return granted(writeRun(current.server, immediate), immediate, current.server, ssh) }
        switch result {
        case .failed(let failure):
            return writeRun(current.server, .closed(closedReasons[current.id] ?? SSHClosedReason(failure)))
        default:
            return writeRun(current.server, .closed(.notOpen))
        }
    }

    /// Şifresiz ayar yazıldıysa ssh'ın girişi izlenmeye başlanır (yanıt gittikten sonra); sonuç aynen döner.
    private func granted(_ written: Bool, _ kind: SSHRunConfigKind, _ server: SSHServer, _ ssh: SSHProcessIdentity?) -> Bool {
        if written, kind == .passwordless, let ssh { watch(ssh, server: server.id) }
        return written
    }

    /// Beklemeden verilebilecek ayar; şifresiz sunucunun ana bağlantısı açılmalıysa nil.
    private func immediateConfig(for entry: SSHServerEntry) -> SSHRunConfigKind? {
        let server = entry.server
        if entries.contains(where: { $0.id != server.id && $0.server.alias.lowercased() == server.alias.lowercased() }) {
            return .closed(.nameConflict)
        }
        guard server.accessEnabled else { return .closed(.accessDisabled) }
        guard SSHConfigValues.isValidHost(server.host), SSHConfigValues.isValidUser(server.username),
              SSHConfigValues.isValidPort(server.port),
              server.hostKeys.allSatisfy({ (try? SSHConfigValues.parseHostKey($0)) != nil }) else {
            return .closed(.invalidRecord)
        }
        if !server.hostKeys.isEmpty {
            guard (try? writeKnownHosts(server)) != nil else { return .closed(.invalidRecord) }
        }
        switch server.mode {
        case .prompt:
            return .prompt
        case .passwordless:
            guard !server.hostKeys.isEmpty else { return .closed(.hostKeyMissing) }
            return masterIsUsable(server) ? .passwordless : nil
        }
    }

    private func writeRun(_ server: SSHServer, _ kind: SSHRunConfigKind) -> Bool {
        do {
            let text = try builder.runConfig(for: server, kind: kind)
            try PrivateFiles.ensureDirectory(layout.runDirectory)
            try PrivateFiles.writeAtomically(Data(text.utf8), to: layout.runFile(alias: server.alias))
        } catch {
            if case .closed = kind { return false }
            return writeRun(server, .closed(.invalidRecord))
        }
        counter += 1
        let stamp = counter
        let alias = server.alias
        runFileStamps[alias] = stamp
        let lifetime = configuration.runFileLifetime
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(lifetime))
            await self?.expireRunFile(alias: alias, stamp: stamp)
        }
        return true
    }

    private func expireRunFile(alias: String, stamp: Int) {
        // Bekleyen hazirla varken dosya kalır; son yanıt yeni dosya ve yeni süreyle yazılır.
        guard runFileStamps[alias] == stamp, pendingPrepares[alias] == nil else { return }
        removeRunFile(alias: alias)
    }

    private func removeRunFile(alias: String) {
        guard SSHConfigValues.isValidAlias(alias) else { return }
        runFileStamps[alias] = nil
        unlink(layout.runFile(alias: alias))
    }

    private func writeKnownHosts(_ server: SSHServer) throws {
        try PrivateFiles.ensureDirectory(layout.knownHostsDirectory)
        try PrivateFiles.writeAtomically(Data(try builder.knownHosts(for: server).utf8), to: layout.knownHostsFile(for: server.id))
    }

    // MARK: Ana bağlantı

    private static func compatible(_ open: SSHServer, _ current: SSHServer) -> Bool {
        current.accessEnabled && current.mode == .passwordless && !SSHServerChangePolicy.destinationChanged(existing: open, new: current)
    }

    private func stillWanted(_ server: SSHServer) -> Bool {
        guard running, let current = entries.first(where: { $0.id == server.id }) else { return false }
        return Self.compatible(server, current.server)
    }

    private func masterIsUsable(_ server: SSHServer) -> Bool {
        guard let master = masters[server.id], !master.process.hasExited, Self.compatible(master.server, server),
              let info = PrivateFiles.lstatInfo(master.controlPath) else { return false }
        return (info.st_mode & S_IFMT) == S_IFSOCK
    }

    private func ensureMaster(_ entry: SSHServerEntry) async -> SSHSessionState {
        let id = entry.id
        if let task = openings[id] { return await task.value }
        if masterIsUsable(entry.server) { return .open }
        if case .hostKeyChanged(let blocked) = blocks[id], blocked == entry.server {
            closedReasons[id] = .hostKeyChanged
            return .failed(.hostKeyChanged)
        }
        counter += 1
        let generation = counter
        let task = Task { await self.openMaster(entry, generation: generation) }
        openings[id] = task
        openingGenerations[id] = generation
        setState(id, .opening)
        let result = await task.value
        openings[id] = nil
        if openingGenerations[id] == generation { openingGenerations[id] = nil }
        cancelledGenerations.remove(generation)
        // Açıldıktan hemen sonra düşmüş olabilir: durum ana bağlantının gerçek varlığından okunur.
        setState(id, masters[id] != nil ? .open : (result == .open ? .closed : result))
        return result
    }

    private func openMaster(_ entry: SSHServerEntry, generation: Int) async -> SSHSessionState {
        let server = entry.server
        closedReasons[server.id] = nil
        loginSecretRequests += 1
        let secret: SSHLoginSecret
        do {
            secret = try await serverService.loginSecret(id: server.id)
        } catch let error as SSHServiceError {
            if error == .accessDenied { closedReasons[server.id] = .accessDisabled }
            if error == .secretMissing { closedReasons[server.id] = .secretMissing }
            return .failed(.other(error.message))
        } catch {
            return .failed(.other(SSHServiceError.helperUnavailable.message))
        }
        guard stillWanted(server), !cancelledGenerations.contains(generation) else { return .closed }
        let fingerprint = credentialFingerprint(secret)
        if case .wrongCredentials(let blocked) = blocks[server.id], blocked == fingerprint {
            return .failed(.wrongCredentials)
        }
        blocks[server.id] = nil
        guard secret.password != nil || secret.privateKey != nil else {
            closedReasons[server.id] = .secretMissing
            return .failed(.other(SSHServiceError.secretMissing.message))
        }
        do {
            try writeKnownHosts(server)
        } catch {
            closedReasons[server.id] = .invalidRecord
            return .failed(.other("Sunucu anahtarı yazılamadı."))
        }

        var agent: SSHKeyAgent?
        if let privateKey = secret.privateKey {
            keyLoadCount += 1
            let passphrase = secret.passphrase
            // KDF yüzlerce ms sürebilir: aktör beklemesin.
            let loaded = await Task.detached { SSHPrivateKey.loadResult(privateKey, passphrase: passphrase) }.value
            let key: SSHPrivateKey
            switch loaded {
            case .success(let opened):
                key = opened
            case .failure(.wrongPassphrase):
                blocks[server.id] = .wrongCredentials(fingerprint)
                return .failed(.wrongCredentials)
            case .failure(let error):
                // Desteklenmeyen ya da bozuk anahtar: sunucuya gidilmedi, engel konmaz.
                closedReasons[server.id] = .keyUnusable
                return .failed(.other(error.message))
            }
            guard stillWanted(server), !cancelledGenerations.contains(generation) else {
                key.wipe()
                return .closed
            }
            let token = PrivateFiles.randomToken(4)
            do {
                agent = try SSHKeyAgent(key: key, directory: layout.agentDirectory(token: token), socketPath: layout.agentSocket(token: token))
            } catch {
                key.wipe()
                return .failed(.other("Anahtar soketi açılamadı."))
            }
            if let hook = agentReadyHook, let socket = agent?.socketPath { await hook(socket) }
        }
        let outcome = await runMaster(server, password: secret.password, agent: agent, generation: generation)
        // Giriş bitti (ana bağlantı hazır ya da başarısız): ajan kapanır, anahtar bırakılır.
        agent?.stop()
        switch outcome.state {
        case .failed(.wrongCredentials) where outcome.block:
            blocks[server.id] = .wrongCredentials(fingerprint)
        case .failed(.hostKeyChanged):
            blocks[server.id] = .hostKeyChanged(server)
        default:
            break
        }
        return outcome.state
    }

    private struct Outcome {
        var state: SSHSessionState
        /// Sır gerçekten verildi ve reddedildi: aynı sırla yeniden denenmez.
        var block = false
        /// askpass karşı ucu doğrulanamadı (gg-ssh özeti uyuşmadı ya da okunamadı).
        var askpassFailed = false
    }

    private var childEnvironment: [String: String] {
        ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C", "LC_ALL": "C"]
    }

    private func askpassEnvironment(nonce: String) -> [String: String] {
        childEnvironment.merging([
            "SSH_ASKPASS": configuration.ggSSHPath,
            "SSH_ASKPASS_REQUIRE": "force",
            "GG_ASKPASS_NONCE": nonce,
            "GG_SSH_DIR": layout.base.path,
        ]) { _, new in new }
    }

    private func track(_ process: ChildProcess, kind: String, path: String?) {
        children[process.identity.pid] = process
        registry.add(.init(identity: process.identity, kind: kind, path: path))
    }

    private func untrack(_ process: ChildProcess) {
        children[process.identity.pid] = nil
        registry.remove(pid: process.identity.pid)
    }

    private func runMaster(_ server: SSHServer, password: Secret?, agent: SSHKeyAgent?, generation: Int) async -> Outcome {
        let controlPath = layout.controlPath(for: server.id)
        let arguments: [String]
        do {
            arguments = try builder.masterArguments(for: server, usePassword: password != nil, agentSocket: agent?.socketPath)
        } catch {
            closedReasons[server.id] = .invalidRecord
            return Outcome(state: .failed(.other("Sunucu kaydı geçersiz.")))
        }
        unlink(controlPath)  // eski soket varsa ssh çoğullamayı kapatıp düz bağlantıya döner
        guard !cancelledGenerations.contains(generation) else { return Outcome(state: .closed) }
        let nonce = AskpassNonce.make()
        let process: ChildProcess
        do {
            process = try ChildProcess.spawn(path: configuration.sshPath, arguments: arguments, environment: askpassEnvironment(nonce: nonce)).process
        } catch {
            return Outcome(state: .failed(.other("ssh başlatılamadı.")))
        }
        masterSpawnCount += 1
        track(process, kind: "ana", path: controlPath)
        attempts[nonce] = AskpassAttempt(
            process: process.identity, kind: .password, secret: password, user: server.username,
            hosts: [SSHRunLayout.hostKeyAlias(for: server.id), server.host]
        )
        // Ajan bu ana kadar bağlantı kabul etmedi; yalnız bu süreç yanıt alır.
        agent?.allow(process.identity)

        let deadline = Date().addingTimeInterval(configuration.openTimeout)
        var ready = false
        while running, !cancelledGenerations.contains(generation), !process.hasExited, Date() < deadline {
            if let info = PrivateFiles.lstatInfo(controlPath), (info.st_mode & S_IFMT) == S_IFSOCK {
                ready = true
                break
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
        let attempt = attempts.removeValue(forKey: nonce)

        if cancelledGenerations.contains(generation) {
            await process.terminate(grace: 1)
            untrack(process)
            unlink(controlPath)
            return Outcome(state: .closed)
        }

        if ready, !process.hasExited {
            guard stillWanted(server) else {
                await process.terminate()
                untrack(process)
                unlink(controlPath)
                return Outcome(state: .closed)
            }
            masters[server.id] = Master(process: process, server: server, controlPath: controlPath, generation: generation)
            Task { [weak self] in
                await process.waitForExit()
                await self?.masterExited(server.id, process: process, generation: generation)
            }
            return Outcome(state: .open)
        }

        let timedOut = !process.hasExited
        if timedOut { await process.terminate(grace: 1) }
        let output = await process.output()
        untrack(process)
        unlink(controlPath)
        if timedOut {
            closedReasons[server.id] = .timeout
            return Outcome(state: .failed(.unreachable))
        }
        let classified = Self.classify(output: output, delivered: attempt?.delivered ?? false,
                                       verificationFailed: attempt?.verificationFailed ?? false)
        if classified.askpassFailed { closedReasons[server.id] = .askpassUnavailable }
        return Outcome(state: .failed(classified.failure), block: classified.block)
    }

    /// ssh'ın hata çıktısından neden. Ham metin kullanıcıya gösterilmez.
    static func classify(output: String, delivered: Bool, verificationFailed: Bool) -> (failure: SSHSessionFailure, block: Bool, askpassFailed: Bool) {
        let text = output.lowercased()
        let hostKey = ["host key verification failed", "remote host identification has changed", "no matching host key"]
        if hostKey.contains(where: text.contains) { return (.hostKeyChanged, false, false) }
        let auth = ["permission denied", "too many authentication failures", "no more authentication methods"]
        if auth.contains(where: text.contains) {
            if verificationFailed, !delivered {
                return (.other("Şifre ssh'a aktarılamadı: gg-ssh imzası doğrulanamadı."), false, true)
            }
            return (.wrongCredentials, delivered, false)
        }
        let network = ["connection refused", "timed out", "no route to host", "could not resolve", "network is unreachable", "host is down"]
        if network.contains(where: text.contains) { return (.unreachable, false, false) }
        let closed = ["connection closed", "connection reset", "kex_exchange_identification"]
        if closed.contains(where: text.contains) { return (.serverRefused, false, false) }
        return (.other("Ana bağlantı açılamadı."), false, false)
    }

    private func masterExited(_ id: UUID, process: ChildProcess, generation: Int) {
        untrack(process)
        guard let master = masters[id], master.generation == generation else { return }
        masters[id] = nil
        unlink(master.controlPath)
        setState(id, .closed)
    }

    private func closeMaster(_ id: UUID) async {
        guard let master = masters.removeValue(forKey: id) else { return }
        await master.process.terminate()
        untrack(master.process)
        unlink(master.controlPath)
        setState(id, .closed)
    }

    // MARK: Yerel oturum ölçümü ve hareket kaydı
    //
    // Hepsi bilgi içindir: hiçbir erişim, engel ya da durum kararında kullanılmaz. Program adı süreç yollarından çıkarılır
    // ve taklit edilebilir. Şifreli sunucuda yerelden kanıtlanamayacağı için oturum sayısı ve giriş kaydı yoktur.

    /// ssh sürecinin kontrol soketine gerçekten bağlanıp bağlanmadığını kısa süre izler. Bağlanırsa bir kez "girdi"
    /// kaydı düşer. Süreç çıkarsa ya da süre dolarsa kayıt olmaz. İzleme aktörü bloklamaz: ayrı, düşük öncelikli görevdir.
    private func watch(_ ssh: SSHProcessIdentity, server id: UUID) {
        let key = ProcessKey(ssh)
        guard !watchedSessions.contains(key), activeWatchers < Self.maxWatchers else { return }
        watchedSessions.insert(key)
        activeWatchers += 1
        let controlPath = layout.controlPath(for: id)
        let resolver = programResolver
        Task.detached(priority: .utility) { [weak self] in
            // Ad, bağlantı beklenirken ayrı bir görevde bulunur (yavaşsa bağlantı tespitini geciktirmez).
            let name = Task.detached(priority: .utility) { await resolver(ssh) }
            var connected = false
            let clock = ContinuousClock()
            let start = clock.now
            while clock.now - start < SSHSessionManager.watchTotal {
                guard let live = ProcessInfoReader.identity(of: ssh.pid), live.sameStart(as: ssh) else { break }
                if let sockets = LocalSessionProbe.sockets(of: ssh), LocalSessionProbe.isConnected(sockets, controlPath: controlPath) {
                    connected = true
                    break
                }
                let fast = clock.now - start < SSHSessionManager.watchFastPhase
                try? await Task.sleep(for: fast ? .milliseconds(20) : .milliseconds(100))
            }
            let program = connected ? await name.value : nil
            if !connected { name.cancel() }
            await self?.finishWatch(ssh, server: id, connected: connected, program: program)
        }
    }

    private func finishWatch(_ ssh: SSHProcessIdentity, server id: UUID, connected: Bool, program: String?) {
        activeWatchers -= 1
        guard connected, running, entries.contains(where: { $0.id == id }) else {
            watchedSessions.remove(ProcessKey(ssh))
            return
        }
        enteredSessions.append(EnteredSession(serverID: id, identity: ssh, program: program))
        // Panel kapalıyken ölçüm yoktur; liste uzun sürede şişmesin diye kapananlar arada atılır.
        if enteredSessions.count > 64 { dropFinishedSessions() }
        publish(ActivityEvent(subject: id, kind: .serverEntered, program: program, date: Date()))
    }

    /// `engellendi <ad>`: gg-ssh kapalı bir sunucu için ssh'ı durdurdu. Ad kayıtlıysa "giriş engellendi" kaydı düşer.
    /// Süreç ağacı gg-ssh çıkınca kaybolacağı için program adı yanıttan önce, kısa bir sürede aranır; bulunamazsa adsız kaydedilir.
    func recordBlocked(alias: String, ssh: SSHProcessIdentity?) async {
        guard running, let entry = entries.first(where: { $0.server.alias == alias }) else { return }
        var program: String?
        if let ssh {
            let resolver = programResolver
            program = await withTaskGroup(of: String?.self) { group in
                group.addTask { await resolver(ssh) }
                group.addTask {
                    try? await Task.sleep(for: Self.blockedNameBudget)
                    return nil
                }
                let first = await group.next() ?? nil
                group.cancelAll()
                return first
            }
        }
        publish(ActivityEvent(subject: entry.id, kind: .serverBlocked, program: program, date: Date()))
    }

    private func publish(_ event: ActivityEvent) {
        for continuation in eventObservers.values { continuation.yield(event) }
    }

    public func activityEvents() async -> AsyncStream<ActivityEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: ActivityEvent.self, bufferingPolicy: .bufferingNewest(64))
        eventObservers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeEventObserver(id) }
        }
        return stream
    }

    private func removeEventObserver(_ id: UUID) {
        eventObservers[id] = nil
    }

    /// Açık ana bağlantıların oturum sayısı ve programları. Ana süreçte kontrol soketine bağlı kabul edilmiş soketler sayılır;
    /// okunamazsa sayı nil kalır (sayı uydurulmaz). Programlar, gerçekten bağlı görülmüş ve hâlâ bağlı ssh süreçlerinindir;
    /// sayıdan az ise eksik kadarı "Bilinmeyen program" sayılır.
    public func usage() async -> [UUID: ServerUsage] {
        guard running else { return [:] }
        var result: [UUID: ServerUsage] = [:]
        for (id, master) in masters where !master.process.hasExited {
            guard let sockets = LocalSessionProbe.sockets(of: master.process.identity) else {
                result[id] = ServerUsage(sessions: nil)
                continue
            }
            let count = LocalSessionProbe.sessionCount(in: sockets, controlPath: master.controlPath)
            var programs: [String] = []
            var known = 0
            for session in enteredSessions where session.serverID == id {
                guard let live = LocalSessionProbe.sockets(of: session.identity),
                      LocalSessionProbe.isConnected(live, controlPath: master.controlPath) else { continue }
                known += 1
                let name = session.program ?? Self.unknownProgram
                if !programs.contains(name) { programs.append(name) }
            }
            if count > known, !programs.contains(Self.unknownProgram) { programs.append(Self.unknownProgram) }
            result[id] = ServerUsage(sessions: count, programs: programs)
        }
        dropFinishedSessions()
        return result
    }

    /// Kapanmış ya da artık bağlı olmayan ssh süreçleri listeden düşer.
    private func dropFinishedSessions() {
        enteredSessions.removeAll { session in
            let path = layout.controlPath(for: session.serverID)
            guard let live = ProcessInfoReader.identity(of: session.identity.pid), live.sameStart(as: session.identity),
                  let sockets = LocalSessionProbe.sockets(of: session.identity) else {
                watchedSessions.remove(ProcessKey(session.identity))
                return true
            }
            if LocalSessionProbe.isConnected(sockets, controlPath: path) { return false }
            watchedSessions.remove(ProcessKey(session.identity))
            return true
        }
    }

    // MARK: Askpass

    /// gg-ssh askpass isteği. Sırrı yalnız şu durumda verir: numara açık bir denemeye ait, karşı ucun ebeveyni o
    /// deneme için başlatılan süreç (pid + başlangıç zamanı), karşı uç beklenen özetle imzalı gg-ssh, istem türü
    /// beklenen ve hak kalmış. Her ret hakkı bitirir.
    func answerAskpass(peer: PeerCredentials, nonce: String, prompt: String) -> Secret? {
        askpassRefusals += 1
        // Yanlış ebeveynden gelen istek hakkı yakmaz: numarayı ortamdan okuyan bir süreç denemeyi bozamasın.
        guard running, let attempt = attempts[nonce] else { return nil }
        guard let parent = ProcessInfoReader.parent(of: peer.pid), parent.sameStart(as: attempt.process) else { return nil }
        guard AskpassVerifier.peerCodeMatches(peer, identity: configuration.codeIdentity) else {
            attempt.verificationFailed = true
            attempt.remaining = 0
            return nil
        }
        guard attempt.remaining > 0, AskpassVerifier.classify(prompt, user: attempt.user, hosts: attempt.hosts) == attempt.kind,
              let secret = attempt.secret else {
            attempt.remaining = 0
            return nil
        }
        attempt.remaining -= 1
        attempt.delivered = true
        askpassRefusals -= 1
        askpassAnswers += 1
        return secret
    }

    /// Kasadaki sırların anahtarlı özeti (anahtar bellekte, süreç başına rastgele). Yalnız "sır değişti mi" için.
    private func credentialFingerprint(_ secret: SSHLoginSecret) -> Data {
        var hmac = HMAC<SHA256>(key: fingerprintKey)
        for (tag, value) in [(UInt8(1), secret.password), (2, secret.privateKey), (3, secret.passphrase)] {
            let count = UInt32(value?.byteCount ?? 0)
            let header: [UInt8] = [tag, value == nil ? 0 : 1, UInt8(count >> 24), UInt8((count >> 16) & 0xff), UInt8((count >> 8) & 0xff), UInt8(count & 0xff)]
            hmac.update(data: header)
            value?.withUnsafeBytes { hmac.update(data: $0) }
        }
        return Data(hmac.finalize())
    }

    // MARK: Durum ve temizlik

    private func setState(_ id: UUID, _ state: SSHSessionState) {
        guard states[id] != state else { return }
        states[id] = state
        emit()
    }

    private func emit() {
        for continuation in observers.values { continuation.yield(states) }
    }

    private func removeObserver(_ id: UUID) {
        observers[id] = nil
    }

    /// Ayar dosyaları, ana bağlantı soketleri, onaylı anahtar dosyaları ve ajan soket klasörleri (yalnız kendi adlarımız).
    private func cleanStaleFiles() {
        PrivateFiles.removeEntries(in: layout.runDirectory)
        PrivateFiles.removeEntries(in: layout.masterDirectory)
        PrivateFiles.removeEntries(in: layout.knownHostsDirectory)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: layout.base.path) else { return }
        for name in names where name.hasPrefix("a-") && name.count == 10 {
            let directory = layout.base.path + "/" + name
            guard let info = PrivateFiles.lstatInfo(directory), (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == getuid() else { continue }
            PrivateFiles.removeEntries(in: directory)
            rmdir(directory)
        }
    }

    // MARK: Testler için

    func masterIdentity(for id: UUID) -> SSHProcessIdentity? { masters[id]?.process.identity }
    func setProgramResolver(_ resolver: @escaping @Sendable (SSHProcessIdentity) async -> String?) { programResolver = resolver }
    func setAgentReadyHook(_ hook: (@Sendable (String) async -> Void)?) { agentReadyHook = hook }
    func currentState(for id: UUID) -> SSHSessionState { states[id] ?? .closed }
    func liveChildIdentities() -> [SSHProcessIdentity] { children.values.map(\.identity) }
}
