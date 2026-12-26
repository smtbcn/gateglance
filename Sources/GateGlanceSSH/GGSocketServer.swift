import Darwin
import Foundation
import GateGlanceCore

/// gg-ssh'ten gelen tek satırlık istek.
enum GGRequest: Equatable {
    /// `hazirla <ad>`
    case prepare(alias: String)
    /// `askpass <numara: 32 onaltılık> <istem: onaltılık>`
    case askpass(nonce: String, prompt: String)
    /// `engellendi <ad>`: gg-ssh kapalı bir sunucu için ssh'ı durdurdu. Yalnız hareket kaydı içindir; hiçbir erişim
    /// kararını, engeli ya da durumu değiştirmez.
    case blocked(alias: String)

    static func parse(_ line: [UInt8]) -> GGRequest? {
        let parts = line.split(separator: UInt8(ascii: " "), omittingEmptySubsequences: false)
        guard let command = parts.first else { return nil }
        switch String(decoding: command, as: UTF8.self) {
        case "hazirla" where parts.count == 2:
            let alias = String(decoding: parts[1], as: UTF8.self)
            return SSHConfigValues.isValidAlias(alias) ? .prepare(alias: alias) : nil
        case "engellendi" where parts.count == 2:
            let alias = String(decoding: parts[1], as: UTF8.self)
            return SSHConfigValues.isValidAlias(alias) ? .blocked(alias: alias) : nil
        case "askpass" where parts.count == 3:
            let nonce = String(decoding: parts[1], as: UTF8.self)
            guard AskpassNonce.isValid(nonce), let prompt = decodeHex(Array(parts[2])), prompt.count <= 512 else { return nil }
            return .askpass(nonce: nonce, prompt: String(decoding: prompt, as: UTF8.self))
        default:
            return nil
        }
    }

    private static func decodeHex(_ bytes: [UInt8]) -> [UInt8]? {
        guard bytes.count % 2 == 0 else { return nil }
        func value(_ byte: UInt8) -> UInt8? {
            switch byte {
            case 0x30...0x39: return byte - 0x30
            case 0x61...0x66: return byte - 0x61 + 10
            default: return nil
            }
        }
        var result: [UInt8] = []
        result.reserveCapacity(bytes.count / 2)
        var index = 0
        while index < bytes.count {
            guard let high = value(bytes[index]), let low = value(bytes[index + 1]) else { return nil }
            result.append(high << 4 | low)
            index += 2
        }
        return result
    }
}

enum AskpassNonce {
    static func make() -> String { PrivateFiles.randomToken(16) }

    static func isValid(_ text: String) -> Bool {
        text.utf8.count == 32 && text.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
    }
}

/// İsteklerin uygulamadaki karşılıkları.
struct GGSocketHandlers: Sendable {
    /// Ad kayıtlıysa ayar dosyasını yazar ve true döner. Uzun sürecekse önce `wait()` çağrılır ("bekle" gider).
    /// `peer` gg-ssh'in kendisidir (hareket kaydı için ssh süreci buradan bulunur); karar vermede kullanılmaz.
    var prepare: @Sendable (_ peer: PeerCredentials, _ alias: String, _ wait: @escaping @Sendable () -> Void) async -> Bool
    /// Bütün denetimler geçerse yanıtlanacak sır; değilse nil.
    var askpass: @Sendable (_ peer: PeerCredentials, _ nonce: String, _ prompt: String) async -> Secret?
    /// `engellendi`: yalnız kayıt tutar, hemen döner ("tamam" yanıtı dönüşten sonra gider).
    var blocked: @Sendable (_ peer: PeerCredentials, _ alias: String) async -> Void

    init(
        prepare: @escaping @Sendable (_ peer: PeerCredentials, _ alias: String, _ wait: @escaping @Sendable () -> Void) async -> Bool,
        askpass: @escaping @Sendable (_ peer: PeerCredentials, _ nonce: String, _ prompt: String) async -> Secret?,
        blocked: @escaping @Sendable (_ peer: PeerCredentials, _ alias: String) async -> Void = { _, _ in }
    ) {
        self.prepare = prepare
        self.askpass = askpass
        self.blocked = blocked
    }
}

/// `~/.gateglance/s` unix soketi. Karşı uç aynı kullanıcı olmalı; istek boyutu ve okuma süresi sınırlıdır.
///
/// İki ayrı sayaç vardır: okuma yuvası (`maxConnections`) yalnız istek satırı okunurken tutulur, istek ayrıştırılınca
/// işleyici beklenmeden bırakılır. İşleyiciyi bekleyenler (ör. ana bağlantı açılışını bekleyen `hazirla`) ayrı ve
/// yüksek bir sınırla (`maxPending`) sayılır. Böylece boşta bekleyen bağlantılar okuma yuvalarını kısa süre tutabilir
/// ama aynı sunucu için gelen çok sayıda eşzamanlı `ssh` reddedilmez.
final class GGSocketServer: @unchecked Sendable {
    struct Limits: Sendable {
        var maxConnections = 32
        var maxPending = 256
        var maxRequestBytes = 2048
        var requestTimeout: TimeInterval = 2
    }

    let path: String
    let limits: Limits
    private let handlers: GGSocketHandlers
    private let lock = NSLock()
    /// Okuma yuvasındaki bağlantılar.
    private var active = 0
    /// İşleyiciyi bekleyen (ayrıştırılmış) istekler.
    private var pending = 0
    private var source: DispatchSourceRead?
    private let acceptQueue = DispatchQueue(label: "gateglance.ssh.socket")
    private let workQueue = DispatchQueue(label: "gateglance.ssh.socket.work", attributes: .concurrent)
    /// Testler için: reddedilen bağlantı sayısı (yabancı kullanıcı, sınır, bozuk istek).
    private(set) var rejectedCount = 0

    init(path: String, limits: Limits = Limits(), handlers: GGSocketHandlers) {
        self.path = path
        self.limits = limits
        self.handlers = handlers
    }

    enum StartError: Error, Equatable {
        case pathTooLong
        case alreadyRunning
        case socket(Int32)
    }

    /// Soketi açar. Yolda dinleyen bir süreç varsa (başka bir uygulama örneği) başlamaz; ölü soket dosyası silinir.
    func start() throws {
        var address = sockaddr_un()
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw StartError.pathTooLong }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (index, byte) in bytes.enumerated() { raw[index] = byte }
            raw[bytes.count] = 0
        }
        if let info = PrivateFiles.lstatInfo(path) {
            guard (info.st_mode & S_IFMT) == S_IFSOCK else { throw StartError.socket(EEXIST) }
            if Self.isListening(&address) { throw StartError.alreadyRunning }
            unlink(path)
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw StartError.socket(errno) }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 64) == 0 else {
            let error = errno
            close(fd)
            unlink(path)
            throw StartError.socket(error)
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        source.setEventHandler { [weak self] in self?.acceptPending(fd) }
        source.setCancelHandler { close(fd) }
        lock.lock()
        self.source = source
        lock.unlock()
        source.resume()
    }

    func stop() {
        lock.lock()
        let current = source
        source = nil
        lock.unlock()
        guard let current else { return }
        current.cancel()
        unlink(path)
    }

    private static func isListening(_ address: inout sockaddr_un) -> Bool {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        return result == 0
    }

    private func acceptPending(_ listener: Int32) {
        while true {
            let fd = accept(listener, nil, nil)
            if fd < 0 {
                if errno == EINTR { continue }
                return  // EAGAIN: kuyruk boş
            }
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) & ~O_NONBLOCK)
            var one: Int32 = 1
            _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            var uid: uid_t = 0
            var gid: gid_t = 0
            guard getpeereid(fd, &uid, &gid) == 0, uid == getuid(), let peer = PeerCredentials.read(from: fd),
                  peer.effectiveUID == getuid() else {
                reject(fd)
                continue
            }
            lock.lock()
            let admitted = active < limits.maxConnections
            if admitted { active += 1 }
            lock.unlock()
            guard admitted else {
                reject(fd)
                continue
            }
            workQueue.async { [self] in self.serve(fd, peer: peer) }
        }
    }

    private func reject(_ fd: Int32) {
        lock.lock()
        rejectedCount += 1
        lock.unlock()
        close(fd)
    }

    private func finish(_ fd: Int32) {
        close(fd)
        lock.lock()
        active -= 1
        lock.unlock()
    }

    private func serve(_ fd: Int32, peer: PeerCredentials) {
        guard let line = readRequest(fd), let request = GGRequest.parse(line) else {
            lock.lock()
            rejectedCount += 1
            lock.unlock()
            finish(fd)
            return
        }
        // Okuma yuvası bırakılır; işleyiciyi bekleme ayrı sayaçla sınırlıdır.
        lock.lock()
        let admitted = pending < limits.maxPending
        if admitted {
            pending += 1
            active -= 1
        } else {
            rejectedCount += 1
        }
        lock.unlock()
        guard admitted else {
            finish(fd)
            return
        }
        let handlers = self.handlers
        Task.detached { [self] in
            switch request {
            case .prepare(let alias):
                let yes = await handlers.prepare(peer, alias) { Self.send(fd, "bekle\n") }
                Self.send(fd, yes ? "evet\n" : "hayir\n")
            case .blocked(let alias):
                await handlers.blocked(peer, alias)
                Self.send(fd, "tamam\n")
            case .askpass(let nonce, let prompt):
                if let secret = await handlers.askpass(peer, nonce, prompt) {
                    if Self.send(fd, "evet\n") {
                        secret.withUnsafeBytes { raw in _ = Self.send(fd, raw) }
                    }
                } else {
                    Self.send(fd, "hayir\n")
                }
            }
            self.finishPending(fd)
        }
    }

    private func finishPending(_ fd: Int32) {
        close(fd)
        lock.lock()
        pending -= 1
        lock.unlock()
    }

    /// Satır sonuna kadar okur; süre ya da boyut sınırı aşılırsa nil.
    private func readRequest(_ fd: Int32) -> [UInt8]? {
        let deadline = Date().addingTimeInterval(limits.requestTimeout)
        var line: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 512)
        while true {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { return nil }
            var timeout = timeval(tv_sec: Int(remaining), tv_usec: Int32((remaining - Double(Int(remaining))) * 1_000_000))
            _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return nil }
            if let newline = buffer[0..<count].firstIndex(of: 0x0A) {
                line.append(contentsOf: buffer[0..<newline])
                // Satırdan sonra veri gelmemeli; gelirse yok sayılır (yanıt tek satıra verilir).
                return line.count <= limits.maxRequestBytes ? line : nil
            }
            line.append(contentsOf: buffer[0..<count])
            guard line.count <= limits.maxRequestBytes else { return nil }
        }
    }

    @discardableResult
    private static func send(_ fd: Int32, _ text: String) -> Bool {
        Array(text.utf8).withUnsafeBytes { send(fd, $0) }
    }

    @discardableResult
    private static func send(_ fd: Int32, _ raw: UnsafeRawBufferPointer) -> Bool {
        guard let base = raw.baseAddress, raw.count > 0 else { return true }
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var offset = 0
        while offset < raw.count {
            let written = write(fd, base + offset, raw.count - offset)
            if written < 0 {
                if errno == EINTR { continue }
                return false
            }
            offset += written
        }
        return true
    }
}
