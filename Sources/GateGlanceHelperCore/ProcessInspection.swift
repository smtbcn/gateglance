import Darwin
import Foundation

/// Bir sürecin kimliği: pid tek başına yetmez (yeniden kullanılır); başlangıç zamanı ve ikili yolu da eşleşmelidir.
public struct ProcessIdentity: Codable, Equatable, Sendable {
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

    public var startDate: Date {
        Date(timeIntervalSince1970: TimeInterval(startSeconds) + TimeInterval(startMicroseconds) / 1_000_000)
    }

    /// Başlangıç zamanı bilinmiyorsa (-1) yalnız yol karşılaştırılır.
    func matches(_ other: ProcessIdentity) -> Bool {
        pid == other.pid && path == other.path
            && (startSeconds < 0 || other.startSeconds < 0
                || (startSeconds == other.startSeconds && startMicroseconds == other.startMicroseconds))
    }
}

public protocol ProcessInspector: Sendable {
    /// Süreç yoksa (ya da ölü/zombiyse) nil.
    func identity(of pid: Int32) -> ProcessIdentity?
}

public enum ProcessPaths {
    /// Simge bağlarını çözülmüş mutlak yol (karşılaştırma için).
    public static func resolved(_ path: String) -> String {
        guard let real = realpath(path, nil) else { return path }
        defer { free(real) }
        return String(cString: real)
    }
}

public struct SystemProcessInspector: ProcessInspector {
    public init() {}

    public func identity(of pid: Int32) -> ProcessIdentity? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        guard let path = SystemProcessInspector.path(of: pid) else { return nil }
        return ProcessIdentity(
            pid: pid, startSeconds: Int64(info.pbi_start_tvsec), startMicroseconds: Int64(info.pbi_start_tvusec),
            path: ProcessPaths.resolved(path)
        )
    }

    public static func path(of pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }
}

/// Dışarıdan (GateGlance'in başlatmadığı) açılmış openfortivpn süreçlerini bulur.
public protocol ExternalScanner: Sendable {
    func externalPIDs() -> [Int32]
}

/// Üretim tarayıcısı: `proc_listallpids` + `proc_pidpath`; ikili adı `openfortivpn` olanlar.
/// Testler bunu kullanmaz (bu Mac'te gerçek VPN açık olabilir); süzgeç mantığı enjekte edilen listeyle denenir.
public struct SystemExternalScanner: ExternalScanner {
    private let listPIDs: @Sendable () -> [Int32]
    private let pathOf: @Sendable (Int32) -> String?

    public init(
        listPIDs: @escaping @Sendable () -> [Int32] = { SystemExternalScanner.allPIDs() },
        pathOf: @escaping @Sendable (Int32) -> String? = { SystemProcessInspector.path(of: $0) }
    ) {
        self.listPIDs = listPIDs
        self.pathOf = pathOf
    }

    public func externalPIDs() -> [Int32] {
        listPIDs().filter { pid in
            guard pid > 0, let path = pathOf(pid) else { return false }
            return Self.isOpenfortivpn(path: path)
        }
    }

    static func isOpenfortivpn(path: String) -> Bool {
        (path as NSString).lastPathComponent == "openfortivpn"
    }

    /// `proc_listallpids` süreç SAYISI döner (bayt değil). Dönüş tampon kapasitesine sığmışsa tam liste,
    /// kapasiteye eşit ya da büyükse kesilmiş olabilir: tampon büyütülüp yeniden denenir.
    public static func allPIDs() -> [Int32] {
        collectPIDs(initialCapacity: Int(max(proc_listallpids(nil, 0), 0)) + 64) { buffer, bytes in
            proc_listallpids(buffer, bytes)
        }
    }

    /// `call(tampon, bayt)` süreç sayısı döndürür. Dönüş her zaman tampon kapasitesiyle sınırlanır.
    static func collectPIDs(
        initialCapacity: Int,
        maxAttempts: Int = 10,
        call: (UnsafeMutablePointer<Int32>?, Int32) -> Int32
    ) -> [Int32] {
        var capacity = max(initialCapacity, 64)
        for _ in 0..<maxAttempts {
            var pids = [Int32](repeating: 0, count: capacity)
            let count = Int(call(&pids, Int32(capacity * MemoryLayout<Int32>.size)))
            guard count > 0 else { return [] }
            if count < capacity { return Array(pids.prefix(min(count, capacity))) }
            capacity *= 2  // sığmamış olabilir: büyüt
        }
        return []
    }
}
