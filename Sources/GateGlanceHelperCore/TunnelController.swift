import Darwin
import Foundation
import GateGlanceCore

/// Bağlantı için profil ve şifrenin geldiği yer (üretimde kasa).
public protocol ProfileSource: Sendable {
    /// Profil ve düz şifre. Hata `VPNServiceError` olmalıdır (`notFound`, `passwordMissing`, `vaultUnavailable`).
    func loadForConnect(id: UUID) throws -> (VPNProfile, Secret)
    /// Profilde kayıtlı parmak izleri; profil yoksa boş.
    func trustedCerts(for id: UUID) -> [String]
}

/// Süreler enjekte edilir; testler kısa değer kullanır.
public struct TunnelTimings: Sendable {
    /// Günlük dosyasının yoklanma aralığı.
    public var logPoll: Duration
    /// Sahiplenilen sürecin canlılığı ve dışarıdan açık VPN taraması aralığı.
    public var monitor: Duration
    /// Kapatma isteğinden "kapanmadı" bilgisine kadar süre.
    public var closeGrace: Duration
    /// Ayar dosyasının, süreç okuduktan sonra silinmesi için en geç süre.
    public var confGrace: Duration

    public init(logPoll: Duration, monitor: Duration, closeGrace: Duration, confGrace: Duration) {
        self.logPoll = logPoll
        self.monitor = monitor
        self.closeGrace = closeGrace
        self.confGrace = confGrace
    }

    public static let production = TunnelTimings(
        logPoll: .milliseconds(150), monitor: .seconds(3), closeGrace: .seconds(10), confGrace: .seconds(3)
    )
}

struct PidRecord: Codable, Equatable {
    var identity: ProcessIdentity
    var profileID: UUID
}

private struct LaunchError: Error {
    let message: String
}

private struct TrackedProcess {
    var identity: ProcessIdentity
    var profileID: UUID
    /// Bu denetleyicinin başlattığı çocuk (`waitpid` ile toplanır); değilse sahiplenilmiştir.
    var ownChild: Bool
    var logOffset: Int = 0
    var partial = Data()
    var confURL: URL?
}

/// Tek tünelin tek işlemli denetleyicisi. Durum yalnız bu aktörde değişir; `connect` ve `disconnect`
/// içinde bekleme noktası yoktur, bu yüzden hızlı aç-kapa istekleri iç içe giremez.
public actor TunnelController {
    private let paths: HelperPaths
    private let source: ProfileSource
    private let scanner: ExternalScanner
    private let inspector: ProcessInspector
    private let timings: TunnelTimings

    private var machine = TunnelMachine()
    private var tracked: TrackedProcess?
    private var continuations: [UUID: AsyncStream<TunnelStatus>.Continuation] = [:]
    private var logTask: Task<Void, Never>?
    private var closeTask: Task<Void, Never>?
    private var confTask: Task<Void, Never>?
    private var monitorTask: Task<Void, Never>?
    private var closeGeneration = 0

    public init(
        paths: HelperPaths, source: ProfileSource, scanner: ExternalScanner,
        inspector: ProcessInspector = SystemProcessInspector(), timings: TunnelTimings = .production
    ) {
        self.paths = paths
        self.source = source
        self.scanner = scanner
        self.inspector = inspector
        self.timings = timings
    }

    // MARK: Başlatma

    /// Yardımcı açılırken: pid dosyasındaki süreç eşleşiyorsa sahiplenir; eşleşmiyorsa dosyayı siler
    /// ve hiçbir sürece sinyal yollamaz. Kimlik okunamıyorsa dosya kalır, sahiplenme her yoklamada yeniden denenir.
    /// Sonra izlemeyi başlatır.
    public func start() {
        recover()
        refreshExternal()
        guard monitorTask == nil else { return }
        let interval = timings.monitor
        monitorTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                if Task.isCancelled { return }
                await self?.tick()
            }
        }
    }

    /// Tüm zamanlayıcıları durdurur. Süreçlere dokunmaz (yardımcı kapanınca tünel olduğu gibi kalır).
    public func shutdown() {
        monitorTask?.cancel()
        monitorTask = nil
        stopProcessTasks()
        for continuation in continuations.values { continuation.finish() }
        continuations.removeAll()
    }

    private func recover() {
        guard tracked == nil, FileSecurity.exists(paths.pidFile.path) else { return }
        let record: PidRecord?
        do {
            record = try FileSecurity.readPrivateFile(paths.pidFile).flatMap { try? JSONDecoder().decode(PidRecord.self, from: $0) }
        } catch {
            record = nil
        }
        let current: ProcessIdentity?
        do {
            current = try record.flatMap { try inspector.identity(of: $0.identity.pid) }
        } catch {
            // Kimlik okunamadı: süreç bizim tünelimiz olabilir. Kayıt silinmez, sinyal yollanmaz, sahiplenilmez.
            return
        }
        guard let record, let current,
              record.identity.matches(current), current.path == ProcessPaths.resolved(paths.openfortivpn) else {
            // Eşleşmiyor (süreç yok, pid yeniden kullanılmış ya da dosya bozuk): dosya silinir, sinyal yollanmaz.
            unlink(paths.pidFile.path)
            return
        }
        // Kimlik önceki turlarda okunamadıysa kendi tünelimiz "dışarıdan açık" görünmüş olabilir; sahiplenince o durum bırakılır.
        if machine.status.state == .external { machine = TunnelMachine() }
        feed(.connectRequested(profileID: record.profileID, knownCerts: source.trustedCerts(for: record.profileID)), at: current.startDate)
        tracked = TrackedProcess(identity: current, profileID: record.profileID, ownChild: false)
        drainLog(at: current.startDate)
        startLogLoop()
    }

    // MARK: Sorgular

    public func status() -> TunnelStatus { machine.status }

    /// Takip edilen sürecin pid'i (testler için; sinyal yollamaz).
    func trackedProcessID() -> Int32? { tracked?.identity.pid }

    public func statusUpdates() -> AsyncStream<TunnelStatus> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: TunnelStatus.self)
        continuation.yield(machine.status)
        continuations[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeContinuation(id) }
        }
        return stream
    }

    /// Profil bu denetleyicide etkin değilse `body`'yi aynı aktör turunda çalıştırır (silme yarışını önler).
    public func performIfIdle<T>(profileID: UUID, _ body: () throws -> T) throws -> T {
        if machine.status.profileID == profileID, machine.status.state.isActive { throw VPNServiceError.profileInUse }
        return try body()
    }

    // MARK: Eylemler

    public func connect(id: UUID) throws {
        switch machine.status.state {
        case .external: throw VPNServiceError.externalActive
        case .connecting, .on, .disconnecting: throw VPNServiceError.alreadyActive
        case .off, .dropped, .failed: break
        }
        // Dışarıdan açık openfortivpn varsa ya da süreç listesi alınamadıysa (bilinmiyor) başlatılmaz.
        let external: [Int32]
        do {
            external = try externalPIDs()
        } catch {
            throw VPNServiceError.processListUnavailable
        }
        if !external.isEmpty {
            feed(.externalAppeared)
            throw VPNServiceError.externalActive
        }

        let (profile, secret) = try source.loadForConnect(id: id)
        let validation = ProfileValidator.validate(profile)
        guard validation.isValid else { throw VPNServiceError.invalid(validation.errors) }
        if let issue = ProfileValidator.validatePassword(secret) { throw VPNServiceError.invalid([.password: issue.message]) }

        feed(.connectRequested(profileID: profile.id, knownCerts: profile.trustedCerts))
        do {
            try launch(profile, secret)
        } catch let error as LaunchError {
            feed(.launchFailed(.other(error.message)))
        } catch {
            feed(.launchFailed(.other("Süreç başlatılamadı.")))
        }
    }

    public func disconnect() {
        switch machine.status.state {
        case .connecting, .on:
            feed(.disconnectRequested)
            startCloseTimer()
            if signalTracked(SIGTERM) == .notOurs {
                // Süreç artık bizim değil ya da yok: sinyal yollanmadı, durum kapalıya döner.
                // Kimlik okunamadıysa da sinyal yollanmaz ama kapandı denmez: süre dolunca "kapanmıyor" görünür.
                drainLog()
                finishProcess(code: nil)
            }
        case .dropped, .failed:
            feed(.disconnectRequested)
        default:
            break
        }
    }

    /// Yalnız "kapanmadı" bilgisi geldikten sonra: SIGKILL (rota temizliği atlanır).
    public func forceClose() throws {
        guard machine.status.state == .disconnecting, machine.status.closeStuck else { throw VPNServiceError.notStuck }
        if signalTracked(SIGKILL) == .notOurs {
            drainLog()
            finishProcess(code: nil)
        }
    }

    /// Uyanma ve ağ değişiminde: süreç canlılığı ve dışarıdan açık VPN yeniden denetlenir.
    public func refresh() {
        tick()
    }

    // MARK: Başlatma ayrıntıları

    private func launch(_ profile: VPNProfile, _ secret: Secret) throws {
        guard FileSecurity.isTrustedExecutable(paths.openfortivpn) else {
            throw LaunchError(message: "openfortivpn kopyası bulunamadı ya da güvenli değil.")
        }
        let confURL: URL
        let logFD: Int32
        do {
            try FileSecurity.ensureDirectory(paths.supportDir)
            try FileSecurity.ensureDirectory(paths.runDir)
            confURL = try ConfigWriter.write(profile, caFile: paths.caFile, in: paths.runDir)
            logFD = try FileSecurity.openLogTruncated(paths.logFile)
        } catch {
            throw LaunchError(message: "Ayar ya da günlük dosyası yazılamadı.")
        }
        defer { close(logFD) }

        var pipeFDs: [Int32] = [0, 0]
        guard pipe(&pipeFDs) == 0 else {
            unlink(confURL.path)
            throw LaunchError(message: "Süreç başlatılamadı.")
        }
        _ = fcntl(pipeFDs[0], F_SETFD, FD_CLOEXEC)
        _ = fcntl(pipeFDs[1], F_SETFD, FD_CLOEXEC)

        let pid: Int32
        do {
            pid = try ProcessSpawner.spawn(
                path: paths.openfortivpn, arguments: [paths.openfortivpn, "-c", confURL.path],
                environment: ProcessSpawner.environment(for: paths), stdinFD: pipeFDs[0], outputFD: logFD
            )
        } catch {
            close(pipeFDs[0])
            close(pipeFDs[1])
            unlink(confURL.path)
            throw LaunchError(message: "Süreç başlatılamadı.")
        }
        close(pipeFDs[0])
        // Şifre yalnız stdin borusundan gider; yazılır yazılmaz uç kapanır ve tampon sıfırlanır.
        ProcessSpawner.writePasswordAndClose(secret, to: pipeFDs[1])

        let identity = (try? inspector.identity(of: pid))
            ?? ProcessIdentity(pid: pid, startSeconds: -1, startMicroseconds: -1, path: ProcessPaths.resolved(paths.openfortivpn))
        tracked = TrackedProcess(identity: identity, profileID: profile.id, ownChild: true, confURL: confURL)
        writePidRecord(PidRecord(identity: identity, profileID: profile.id))

        Thread.detachNewThread { [weak self] in
            let code = ProcessSpawner.reap(pid)
            Task { await self?.childExited(pid: pid, code: code) }
        }
        startLogLoop()
        let grace = timings.confGrace
        confTask?.cancel()
        confTask = Task { [weak self] in
            try? await Task.sleep(for: grace)
            if Task.isCancelled { return }
            await self?.removeConf()
        }
    }

    private func writePidRecord(_ record: PidRecord) {
        guard let data = try? JSONEncoder().encode(record) else { return }
        try? FileSecurity.writeAtomically(data, to: paths.pidFile)
    }

    // MARK: Süreç olayları

    private func childExited(pid: Int32, code: Int32?) {
        guard let current = tracked, current.identity.pid == pid else { return }
        drainLog()
        finishProcess(code: code)
    }

    private func finishProcess(code: Int32?) {
        stopProcessTasks()
        removeConf()
        unlink(paths.pidFile.path)
        tracked = nil
        feed(.processExited(code: code))
    }

    private func stopProcessTasks() {
        logTask?.cancel()
        logTask = nil
        closeTask?.cancel()
        closeTask = nil
        confTask?.cancel()
        confTask = nil
    }

    private func removeConf() {
        guard var current = tracked, let url = current.confURL else { return }
        unlink(url.path)
        current.confURL = nil
        tracked = current
    }

    private enum Liveness {
        case alive(ProcessIdentity)
        /// Süreç yok ya da pid başka bir sürece geçmiş.
        case gone
        /// Kimlik okunamadı: ne "kapandı" denir ne de sinyal yollanır.
        case unknown
    }

    private enum SignalResult {
        case sent
        case notOurs
        case unknown
    }

    private func liveness(of identity: ProcessIdentity) -> Liveness {
        do {
            guard let live = try inspector.identity(of: identity.pid), identity.matches(live) else { return .gone }
            return .alive(live)
        } catch {
            return .unknown
        }
    }

    /// pid + başlangıç zamanı + ikili yolu eşleşirse sinyal yollar. Eşleşmezse ya da kimlik okunamazsa hiçbir şey yollamaz.
    private func signalTracked(_ signal: Int32) -> SignalResult {
        guard let current = tracked else { return .notOurs }
        switch liveness(of: current.identity) {
        case .gone:
            return .notOurs
        case .unknown:
            return .unknown
        case .alive(let live):
            guard live.path == ProcessPaths.resolved(paths.openfortivpn) else { return .notOurs }
            if kill(current.identity.pid, signal) == 0 { return .sent }
            return errno == ESRCH ? .notOurs : .unknown
        }
    }

    private func startCloseTimer() {
        closeTask?.cancel()
        closeGeneration += 1
        let generation = closeGeneration
        let grace = timings.closeGrace
        closeTask = Task { [weak self] in
            try? await Task.sleep(for: grace)
            if Task.isCancelled { return }
            await self?.closeTimerFired(generation)
        }
    }

    private func closeTimerFired(_ generation: Int) {
        guard generation == closeGeneration, tracked != nil, machine.status.state == .disconnecting else { return }
        feed(.closeTimedOut)
    }

    // MARK: İzleme

    private func tick() {
        // Açılışta kimlik okunamadıysa pid kaydı durur; sahiplenme her turda yeniden denenir.
        if tracked == nil { recover() }
        guard let current = tracked else { return refreshExternal() }
        // Sahiplenilen süreç: kimlik okunamadıysa kapandı denmez, kayıt silinmez; sonraki turda yeniden bakılır.
        if !current.ownChild, case .gone = liveness(of: current.identity) {
            drainLog()
            finishProcess(code: nil)
            return
        }
        // Kendi tünelimiz açıkken sonradan açılan dış VPN yalnız uyarı olarak işaretlenir. Liste alınamazsa işaret değişmez.
        if let external = try? externalPIDs() { feed(external.isEmpty ? .externalGone : .externalAppeared) }
    }

    private func externalPIDs() throws -> [Int32] {
        let mine = tracked?.identity.pid
        return try scanner.externalPIDs().filter { $0 != mine }
    }

    private func refreshExternal() {
        guard tracked == nil else { return }
        // Liste alınamadı: durum olduğu gibi kalır; dışarıdaki VPN "kapandı" sayılmaz.
        guard let external = try? externalPIDs() else { return }
        feed(external.isEmpty ? .externalGone : .externalAppeared)
    }

    // MARK: Günlük

    private func startLogLoop() {
        logTask?.cancel()
        let interval = timings.logPoll
        logTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.drainLog()
                try? await Task.sleep(for: interval)
            }
        }
    }

    /// Günlük dosyasının yeni baytlarını okur, tam satırları durum makinesine verir.
    /// Satır sonu olmadan yazılan doğrulama kodu istemi de görülür.
    private func drainLog(at now: Date = Date()) {
        guard var current = tracked else { return }
        let fd = open(paths.logFile.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return }
        defer { close(fd) }

        var fresh = Data()
        var chunk = [UInt8](repeating: 0, count: 32 * 1024)
        while true {
            let count = chunk.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, off_t(current.logOffset + fresh.count)) }
            if count < 0 {
                if errno == EINTR { continue }
                break
            }
            if count == 0 { break }
            fresh.append(chunk, count: count)
        }
        if fresh.isEmpty && current.partial.isEmpty { return }

        current.logOffset += fresh.count
        var buffer = current.partial + fresh
        var lines: [String] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            var line = buffer[buffer.startIndex..<newline]
            if line.last == 0x0D { line = line.dropLast() }
            lines.append(String(decoding: line, as: UTF8.self))
            buffer = Data(buffer[buffer.index(after: newline)...])
        }
        if buffer.count > 16 * 1024 { buffer = Data() }
        current.partial = buffer
        tracked = current

        if current.logOffset > 0 { removeConf() }
        for line in lines { feed(.logLine(line), at: now) }
        if !buffer.isEmpty {
            let text = String(decoding: buffer, as: UTF8.self)
            if LogParser.parse(text) == .otpRequested { feed(.logLine(text), at: now) }
        }
    }

    // MARK: İç

    private func feed(_ event: TunnelEvent, at now: Date = Date()) {
        let before = machine.status
        machine.handle(event, at: now)
        if machine.status != before {
            for continuation in continuations.values { continuation.yield(machine.status) }
        }
    }

    private func removeContinuation(_ id: UUID) {
        continuations[id] = nil
    }
}
