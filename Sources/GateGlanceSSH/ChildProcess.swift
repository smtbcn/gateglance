import Darwin
import Foundation

/// Bir sürecin kimliği. pid yeniden kullanılır; başlangıç zamanı ve ikili yolu da eşleşmelidir.
public struct SSHProcessIdentity: Codable, Equatable, Hashable, Sendable {
    public var pid: Int32
    public var startSeconds: Int64
    public var startMicroseconds: Int64
    public var path: String

    public init(pid: Int32, startSeconds: Int64, startMicroseconds: Int64, path: String) {
        self.pid = pid
        self.startSeconds = startSeconds
        self.startMicroseconds = startMicroseconds
        self.path = path
    }

    /// Aynı süreç mi: pid, başlangıç zamanı (bilinmiyorsa eşleşmez) ve yol.
    func sameProcess(as other: SSHProcessIdentity) -> Bool {
        pid == other.pid && startSeconds >= 0 && startSeconds == other.startSeconds
            && startMicroseconds == other.startMicroseconds && path == other.path
    }

    /// Yol karşılaştırılmadan aynı süreç mi (pid + başlangıç zamanı; askpass ebeveyn denetimi).
    func sameStart(as other: SSHProcessIdentity) -> Bool {
        pid == other.pid && startSeconds >= 0 && startSeconds == other.startSeconds && startMicroseconds == other.startMicroseconds
    }
}

/// Süreç bilgisi okuma (`proc_pidinfo`). Okunamayan her durumda nil.
enum ProcessInfoReader {
    static func bsdInfo(of pid: Int32) -> proc_bsdinfo? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
    }

    static func path(of pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        let raw = String(cString: buffer)
        guard let real = realpath(raw, nil) else { return raw }
        defer { free(real) }
        return String(cString: real)
    }

    static func identity(of pid: Int32) -> SSHProcessIdentity? {
        guard let info = bsdInfo(of: pid), let path = path(of: pid) else { return nil }
        return SSHProcessIdentity(
            pid: pid, startSeconds: Int64(info.pbi_start_tvsec), startMicroseconds: Int64(info.pbi_start_tvusec), path: path
        )
    }

    /// Ebeveynin pid'i ve başlangıç zamanı (yol okunmaz).
    static func parent(of pid: Int32) -> SSHProcessIdentity? {
        guard let info = bsdInfo(of: pid), info.pbi_ppid > 1, let parent = bsdInfo(of: Int32(info.pbi_ppid)) else { return nil }
        return SSHProcessIdentity(
            pid: Int32(info.pbi_ppid), startSeconds: Int64(parent.pbi_start_tvsec),
            startMicroseconds: Int64(parent.pbi_start_tvusec), path: ""
        )
    }
}

/// Sinyal yollamanın tek yolu: canlı sürecin kimliği kayıtla birebir eşleşmezse hiçbir şey yollanmaz.
enum ProcessControl {
    @discardableResult
    static func signal(_ identity: SSHProcessIdentity, _ signal: Int32) -> Bool {
        guard identity.pid > 1, signal > 0, let live = ProcessInfoReader.identity(of: identity.pid),
              live.sameProcess(as: identity) else { return false }
        return kill(identity.pid, signal) == 0
    }
}

enum SpawnError: Error, Equatable {
    case failed(Int32)
    case pipe
}

/// Uygulamanın başlattığı çocuk süreç (ssh, ssh-keyscan). Temiz ortam, cwd `/`, yeni oturum;
/// yalnız 0, 1, 2 açık kalır. Çıkış ayrı bir iş parçacığında `waitpid` ile toplanır (zombi kalmaz).
final class ChildProcess: @unchecked Sendable {
    enum Input {
        case null
        case pipe
    }

    let identity: SSHProcessIdentity
    private let lock = NSLock()
    private var status: Int32?
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var outputTail = Data()
    private var outputDone = false
    private var outputWaiters: [CheckedContinuation<Void, Never>] = []
    private static let outputLimit = 16 * 1024

    private init(identity: SSHProcessIdentity) {
        self.identity = identity
    }

    /// - Parameter input: `.pipe` ise yazma ucu döner; çağıran yazıp kapatır.
    /// - Parameter captureOutput: stdout ve stderr aynı boruya yazılır, son 16 KB tutulur; değilse `/dev/null`.
    static func spawn(
        path: String, arguments: [String], environment: [String: String], input: Input = .null, captureOutput: Bool = true
    ) throws -> (process: ChildProcess, inputFD: Int32?) {
        var inputPipe: [Int32] = [-1, -1]
        var outputPipe: [Int32] = [-1, -1]
        if input == .pipe {
            guard pipe(&inputPipe) == 0 else { throw SpawnError.pipe }
        }
        if captureOutput {
            guard pipe(&outputPipe) == 0 else {
                if inputPipe[0] >= 0 { close(inputPipe[0]); close(inputPipe[1]) }
                throw SpawnError.pipe
            }
        }
        for fd in inputPipe + outputPipe where fd >= 0 { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        if input == .pipe {
            posix_spawn_file_actions_adddup2(&actions, inputPipe[0], 0)
        } else {
            posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        }
        if captureOutput {
            posix_spawn_file_actions_adddup2(&actions, outputPipe[1], 1)
            posix_spawn_file_actions_adddup2(&actions, outputPipe[1], 2)
        } else {
            posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
            posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        }
        posix_spawn_file_actions_addchdir_np(&actions, "/")

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var allSignals = sigset_t()
        sigfillset(&allSignals)
        var noSignals = sigset_t()
        sigemptyset(&noSignals)
        posix_spawnattr_setsigdefault(&attributes, &allSignals)
        posix_spawnattr_setsigmask(&attributes, &noSignals)
        let flags = POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSID | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
        posix_spawnattr_setflags(&attributes, Int16(flags))

        var argv: [UnsafeMutablePointer<CChar>?] = ([path] + arguments).map { strdup($0) } + [nil]
        var envp: [UnsafeMutablePointer<CChar>?] = environment.sorted { $0.key < $1.key }.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            for pointer in argv { free(pointer) }
            for pointer in envp { free(pointer) }
        }

        var pid: pid_t = 0
        let result = posix_spawn(&pid, path, &actions, &attributes, &argv, &envp)
        if inputPipe[0] >= 0 { close(inputPipe[0]) }
        if outputPipe[1] >= 0 { close(outputPipe[1]) }
        guard result == 0 else {
            if inputPipe[1] >= 0 { close(inputPipe[1]) }
            if outputPipe[0] >= 0 { close(outputPipe[0]) }
            throw SpawnError.failed(result)
        }
        // posix_spawn yeni görüntüyle döner: kimlik hemen okunur. Süreç anında öldüyse başlangıç zamanı bilinmez (-1)
        // ve hiçbir zaman sinyal alamaz.
        let identity = ProcessInfoReader.identity(of: pid)
            ?? SSHProcessIdentity(pid: pid, startSeconds: -1, startMicroseconds: -1, path: path)
        let process = ChildProcess(identity: identity)
        if captureOutput {
            let fd = outputPipe[0]
            Thread.detachNewThread { process.drainOutput(fd) }
        } else {
            process.outputDone = true
        }
        Thread.detachNewThread { process.reap() }
        return (process, input == .pipe ? inputPipe[1] : nil)
    }

    private func reap() {
        var raw: Int32 = 0
        var result: pid_t
        repeat { result = waitpid(identity.pid, &raw, 0) } while result < 0 && errno == EINTR
        lock.lock()
        status = result == identity.pid ? raw : -1
        let pending = waiters
        waiters = []
        lock.unlock()
        for waiter in pending { waiter.resume() }
    }

    private func drainOutput(_ fd: Int32) {
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            if count <= 0 { break }
            lock.lock()
            outputTail.append(buffer, count: count)
            if outputTail.count > Self.outputLimit { outputTail.removeFirst(outputTail.count - Self.outputLimit) }
            lock.unlock()
        }
        close(fd)
        lock.lock()
        outputDone = true
        let pending = outputWaiters
        outputWaiters = []
        lock.unlock()
        for waiter in pending { waiter.resume() }
    }

    var hasExited: Bool {
        lock.lock()
        defer { lock.unlock() }
        return status != nil
    }

    /// Çıkış kodu; sinyalle öldüyse ya da toplanamadıysa nil. Süreç yaşıyorsa da nil.
    var exitCode: Int32? {
        lock.lock()
        defer { lock.unlock() }
        guard let status, status >= 0, status & 0x7f == 0 else { return nil }
        return (status >> 8) & 0xff
    }

    func waitForExit() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if status != nil {
                lock.unlock()
                continuation.resume()
            } else {
                waiters.append(continuation)
                lock.unlock()
            }
        }
    }

    /// Süre içinde çıktıysa true.
    func waitForExit(timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !hasExited {
            if Date() >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    /// Çıktı borusu kapanana kadar (en çok `timeout`) bekler ve son 16 KB'ı döner.
    func output(waitingUpTo timeout: TimeInterval = 1) async -> String {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let done = lock.withLock { outputDone }
            if done || Date() >= deadline { break }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return lock.withLock { String(decoding: outputTail, as: UTF8.self) }
    }

    /// `output` ile aynı, eşzamanlı çağıranlar için (bağlayıcı).
    func outputSnapshot(waitingUpTo timeout: TimeInterval = 1) -> String {
        let deadline = Date().addingTimeInterval(timeout)
        while !lock.withLock({ outputDone }), Date() < deadline { usleep(2_000) }
        return lock.withLock { String(decoding: outputTail, as: UTF8.self) }
    }

    /// Kimlik eşleşirse sinyal yollar. Çıkmış (toplanmış) sürece hiçbir şey yollanmaz.
    @discardableResult
    func signal(_ signal: Int32) -> Bool {
        guard !hasExited else { return false }
        return ProcessControl.signal(identity, signal)
    }

    /// SIGTERM, süre dolarsa SIGKILL. Çıkış toplanana kadar bekler (en çok iki süre).
    func terminate(grace: TimeInterval = 2) async {
        guard !hasExited else { return }
        signal(SIGTERM)
        if await waitForExit(timeout: grace) { return }
        signal(SIGKILL)
        _ = await waitForExit(timeout: grace)
    }
}

/// Sırrı (ya da baytları) boruya yazar, yazma ucunu kapatır ve geçici tamponu sıfırlar. Okuyan ölmüşse SIGPIPE üretmez.
enum PipeWriter {
    @discardableResult
    static func write(_ bytes: UnsafeRawBufferPointer, to fd: Int32) -> Bool {
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
        defer { close(fd) }
        guard let base = bytes.baseAddress, bytes.count > 0 else { return true }
        var offset = 0
        while offset < bytes.count {
            let written = Darwin.write(fd, base + offset, bytes.count - offset)
            if written < 0 {
                if errno == EINTR { continue }
                return false
            }
            offset += written
        }
        return true
    }
}
