import Darwin
import Foundation

/// Ana bağlantı girişi süresince uygulamanın içinde çalışan tek anahtarlı ssh ajanı. ssh-agent ve ssh-add yoktur:
/// anahtar uygulamadan çıkmaz, yalnız imza verilir.
///
/// - Protokolden yalnız kimlik listesi (11 → 12) ve imza (13 → 14) yanıtlanır; diğer her ileti (anahtar ekleme,
///   silme, kilit, `session-bind@openssh.com` dahil uzantılar) `FAILURE` (5) alır.
/// - Soket özel klasörde (0700, soket 0600). Her bağlantıda karşı uç denetim belirtecinden okunur; uygulamanın
///   başlattığı ana `ssh` süreci (pid + başlangıç zamanı + yol) değilse bağlantı yanıtsız kapatılır.
/// - `allow(_:)` çağrılana kadar bağlantı kabul edilmez (çekirdek kuyruğunda bekler): ssh'ın başlaması ile kimliğinin
///   kaydı arasında yarış olmaz.
/// - `stop()` soketi ve klasörü siler, açık bağlantıları keser ve anahtarı bırakır.
final class SSHKeyAgent: @unchecked Sendable {
    static let failure: UInt8 = 5
    static let requestIdentities: UInt8 = 11
    static let identitiesAnswer: UInt8 = 12
    static let signRequest: UInt8 = 13
    static let signResponse: UInt8 = 14
    /// ssh'ın iletileri birkaç KB'tır.
    static let maxMessageBytes = 64 * 1024
    static let maxConnections = 4

    enum StartError: Error, Equatable {
        case directory
        case socket(Int32)
        case pathTooLong
    }

    let directory: String
    let socketPath: String
    private let lock = NSLock()
    private var key: SSHPrivateKey?
    private var allowed: SSHProcessIdentity?
    private let listener: Int32
    private var source: DispatchSourceRead?
    private var connections: Set<Int32> = []
    private var stopped = false
    private let queue = DispatchQueue(label: "gateglance.ssh.agent")
    private var counts = Counts()

    /// Testler için sayaçlar.
    struct Counts: Equatable {
        /// Karşı ucu izinli süreç olmayan bağlantılar.
        var rejectedPeers = 0
        var identityAnswers = 0
        var signatures = 0
        var failures = 0
    }

    var statistics: Counts { lock.withLock { counts } }

    /// Klasörü 0700 açar (önceden varsa hata), soketi bağlar ve dinler; bağlantı kabulü `allow(_:)` ile başlar.
    init(key: SSHPrivateKey, directory: String, socketPath: String) throws {
        self.key = key
        self.directory = directory
        self.socketPath = socketPath
        var address = sockaddr_un()
        let bytes = Array(socketPath.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw StartError.pathTooLong }
        guard mkdir(directory, 0o700) == 0, let info = PrivateFiles.lstatInfo(directory), (info.st_mode & S_IFMT) == S_IFDIR,
              info.st_uid == getuid(), info.st_mode & 0o077 == 0 else { throw StartError.directory }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (index, byte) in bytes.enumerated() { raw[index] = byte }
            raw[bytes.count] = 0
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            rmdir(directory)
            throw StartError.socket(errno)
        }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, chmod(socketPath, 0o600) == 0, listen(fd, 16) == 0 else {
            let error = errno
            close(fd)
            unlink(socketPath)
            rmdir(directory)
            throw StartError.socket(error)
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        listener = fd
    }

    deinit {
        stop()
    }

    /// Yalnız bu süreç yanıt alır; kabul bu çağrıyla başlar. Bir kez çağrılır.
    func allow(_ identity: SSHProcessIdentity) {
        lock.lock()
        defer { lock.unlock() }
        guard !stopped, source == nil else { return }
        allowed = identity
        let source = DispatchSource.makeReadSource(fileDescriptor: listener, queue: queue)
        let fd = listener
        source.setEventHandler { [weak self] in self?.acceptPending(fd) }
        source.setCancelHandler { close(fd) }
        self.source = source
        source.resume()
    }

    /// Soketi ve klasörü siler, bağlantıları keser, anahtarı bırakır. Birden çok kez çağrılabilir.
    func stop() {
        lock.lock()
        guard !stopped else {
            lock.unlock()
            return
        }
        stopped = true
        let current = source
        source = nil
        let currentKey = key
        key = nil
        allowed = nil
        // Bağlantılar kilit altında kesilir: hizmet iş parçacığı fd'yi kilit altında kapatır, numara yeniden kullanılamaz.
        for fd in connections { shutdown(fd, SHUT_RDWR) }
        lock.unlock()
        currentKey?.wipe()
        if let current {
            current.cancel()
        } else {
            close(listener)
        }
        unlink(socketPath)
        rmdir(directory)
    }

    private func acceptPending(_ listener: Int32) {
        while true {
            let fd = accept(listener, nil, nil)
            if fd < 0 {
                if errno == EINTR { continue }
                return
            }
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) & ~O_NONBLOCK)
            var one: Int32 = 1
            _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            guard peerIsAllowed(fd) else {
                lock.withLock { counts.rejectedPeers += 1 }
                close(fd)
                continue
            }
            let admitted: Bool = lock.withLock {
                guard !stopped, connections.count < Self.maxConnections else { return false }
                connections.insert(fd)
                return true
            }
            guard admitted else {
                close(fd)
                continue
            }
            Thread.detachNewThread { [self] in self.serve(fd) }
        }
    }

    /// Karşı uç: aynı kullanıcı ve izinli sürecin kendisi (denetim belirtecindeki pid, başlangıç zamanı ve yol).
    private func peerIsAllowed(_ fd: Int32) -> Bool {
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid(), let peer = PeerCredentials.read(from: fd),
              peer.effectiveUID == getuid(), let expected = lock.withLock({ allowed }),
              let live = ProcessInfoReader.identity(of: peer.pid) else { return false }
        return live.sameProcess(as: expected)
    }

    private func serve(_ fd: Int32) {
        defer {
            lock.withLock {
                connections.remove(fd)
                close(fd)
            }
        }
        var receive = timeval(tv_sec: 10, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &receive, socklen_t(MemoryLayout<timeval>.size))
        var send = timeval(tv_sec: 5, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &send, socklen_t(MemoryLayout<timeval>.size))
        while true {
            guard let header = Self.read(fd, count: 4) else { return }
            let length = Int(header[0]) << 24 | Int(header[1]) << 16 | Int(header[2]) << 8 | Int(header[3])
            guard length >= 1, length <= Self.maxMessageBytes, let message = Self.read(fd, count: length) else { return }
            let reply = handle(message)
            var frame = WireWriter()
            frame.string(reply)
            guard Self.write(fd, frame.bytes) else { return }
        }
    }

    /// Tek iletinin yanıtı (uzunluk öneki olmadan).
    func handle(_ message: [UInt8]) -> [UInt8] {
        let reply = answer(message)
        lock.withLock {
            switch reply.first {
            case Self.identitiesAnswer: counts.identityAnswers += 1
            case Self.signResponse: counts.signatures += 1
            default: counts.failures += 1
            }
        }
        return reply
    }

    private func answer(_ message: [UInt8]) -> [UInt8] {
        guard let type = message.first, let key = lock.withLock({ stopped ? nil : self.key }) else { return [Self.failure] }
        switch type {
        case Self.requestIdentities:
            guard message.count == 1 else { return [Self.failure] }
            var writer = WireWriter()
            writer.byte(Self.identitiesAnswer)
            writer.u32(1)
            writer.string(key.publicBlob)
            writer.string("")
            return writer.bytes
        case Self.signRequest:
            return message.withUnsafeBytes { raw -> [UInt8] in
                var reader = WireReader(UnsafeRawBufferPointer(rebasing: raw[1...]))
                guard let blob = try? reader.string(max: Self.maxMessageBytes),
                      let data = try? reader.string(max: Self.maxMessageBytes),
                      let flags = try? reader.u32(), reader.isAtEnd,
                      blob.elementsEqual(key.publicBlob),
                      let signature = key.sign(Data(data), flags: flags) else { return [Self.failure] }
                var writer = WireWriter()
                writer.byte(Self.signResponse)
                writer.string(signature)
                return writer.bytes
            }
        default:
            return [Self.failure]
        }
    }

    private static func read(_ fd: Int32, count: Int) -> [UInt8]? {
        var buffer = [UInt8](repeating: 0, count: count)
        var offset = 0
        while offset < count {
            let got = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress! + offset, count - offset) }
            if got < 0, errno == EINTR { continue }
            guard got > 0 else { return nil }
            offset += got
        }
        return buffer
    }

    private static func write(_ fd: Int32, _ bytes: [UInt8]) -> Bool {
        bytes.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let written = Darwin.write(fd, raw.baseAddress! + offset, raw.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                offset += written
            }
            return true
        }
    }
}
