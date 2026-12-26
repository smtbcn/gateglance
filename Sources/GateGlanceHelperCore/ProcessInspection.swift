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

/// Süreç bilgisi okunamadı. "Süreç yok" ile karıştırılmaz: bilinmeyen durum güvenli sayılmaz.
public enum ProcessInspectionError: Error, Equatable, Sendable {
    /// Süreç listesi alınamadı ya da eksik olabilir.
    case listUnavailable
    /// Süreç var olabilir ama bilgisi okunamadı (izin ya da başka bir hata).
    case unreadable
}

public protocol ProcessInspector: Sendable {
    /// Süreç yoksa (ya da zombiyse) nil. Süreç var olabilir ama bilgisi okunamadıysa
    /// `ProcessInspectionError.unreadable` atar: "okunamadı" hiçbir zaman "süreç yok" sayılmaz.
    func identity(of pid: Int32) throws -> ProcessIdentity?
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

    public func identity(of pid: Int32) throws -> ProcessIdentity? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        errno = 0
        let read = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
        if read != size {
            // Yalnız ESRCH "süreç yok" demektir (zombi de böyle görünür). İzin hatası ya da kısa okuma bilinmiyor sayılır.
            if read <= 0, errno == ESRCH { return nil }
            throw ProcessInspectionError.unreadable
        }
        guard let path = try SystemProcessInspector.lookupPath(of: pid) else { return nil }
        return ProcessIdentity(
            pid: pid, startSeconds: Int64(info.pbi_start_tvsec), startMicroseconds: Int64(info.pbi_start_tvusec),
            path: ProcessPaths.resolved(path)
        )
    }

    /// Okunamayan her durumda nil (yalnız testler ve kaba taramalar için; karar veren kod `lookupPath` kullanır).
    public static func path(of pid: Int32) -> String? {
        try? lookupPath(of: pid)
    }

    /// Süreç yoksa nil; süreç var ama yolu okunamıyorsa (ör. ikili diskte silinmiş, izin) `unreadable` atar.
    static func lookupPath(of pid: Int32) throws -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        errno = 0
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        if length > 0 { return String(cString: buffer) }
        if errno == ESRCH { return nil }
        throw ProcessInspectionError.unreadable
    }
}

/// Dışarıdan (GateGlance'in başlatmadığı) açılmış openfortivpn süreçlerini bulur.
public protocol ExternalScanner: Sendable {
    /// Süreç listesi alınamadıysa ya da bir sürecin ne olduğu okunamadıysa `ProcessInspectionError` atar;
    /// boş liste yalnız "dışarıda VPN yok" demektir.
    func externalPIDs() throws -> [Int32]
}

/// Üretim tarayıcısı: `proc_listallpids` + sürecin ikili adı; adı `openfortivpn` olanlar.
/// Testler bunu kullanmaz (bu Mac'te gerçek VPN açık olabilir); süzgeç mantığı enjekte edilen listeyle denenir.
public struct SystemExternalScanner: ExternalScanner {
    private let listPIDs: @Sendable () throws -> [Int32]
    private let nameOf: @Sendable (Int32) throws -> String?

    /// `nameOf`: süreç yoksa nil, var ama okunamıyorsa hata.
    public init(
        listPIDs: @escaping @Sendable () throws -> [Int32] = { try SystemExternalScanner.allPIDs() },
        nameOf: @escaping @Sendable (Int32) throws -> String? = { try SystemExternalScanner.executableName(of: $0) }
    ) {
        self.listPIDs = listPIDs
        self.nameOf = nameOf
    }

    public func externalPIDs() throws -> [Int32] {
        try listPIDs().filter { pid in
            // Listelenip okunmadan ölen süreç (nil) atlanır; okunamayan süreç taramayı düşürür.
            guard pid > 0, let name = try nameOf(pid) else { return false }
            return Self.isOpenfortivpn(name: name)
        }
    }

    /// Sürecin ikili adı: yol okunabiliyorsa son bileşeni; okunamıyorsa (ör. paket güncellemesi ikiliyi silmiş)
    /// çekirdeğin tuttuğu süreç adı. Süreç yoksa nil; var olduğu hâlde adı da okunamıyorsa `unreadable` atar.
    public static func executableName(of pid: Int32) throws -> String? {
        do {
            guard let path = try SystemProcessInspector.lookupPath(of: pid) else { return nil }
            return (path as NSString).lastPathComponent
        } catch {
            // `proc_name` 2 * MAXCOMLEN bayt kopyalar ve sonlandırıcı koymayabilir: bir bayt fazla, sıfırla dolu.
            var name = [CChar](repeating: 0, count: 2 * Int(MAXCOMLEN) + 1)
            errno = 0
            if proc_name(pid, &name, UInt32(name.count)) > 0 { return String(cString: name) }
            if errno == ESRCH { return nil }
            throw ProcessInspectionError.unreadable
        }
    }

    static func isOpenfortivpn(name: String) -> Bool {
        name == "openfortivpn"
    }

    /// `proc_listallpids` süreç SAYISI döner (bayt değil). Dönüş tampon kapasitesine sığmışsa tam liste,
    /// kapasiteye eşit ya da büyükse kesilmiş olabilir: tampon büyütülüp yeniden denenir.
    public static func allPIDs() throws -> [Int32] {
        try collectPIDs(initialCapacity: Int(max(proc_listallpids(nil, 0), 0)) + 64) { buffer, bytes in
            proc_listallpids(buffer, bytes)
        }
    }

    /// `call(tampon, bayt)` süreç sayısı döndürür. Dönüş her zaman tampon kapasitesiyle sınırlanır.
    static func collectPIDs(
        initialCapacity: Int,
        maxAttempts: Int = 10,
        call: (UnsafeMutablePointer<Int32>?, Int32) -> Int32
    ) throws -> [Int32] {
        var capacity = max(initialCapacity, 64)
        for _ in 0..<maxAttempts {
            var pids = [Int32](repeating: 0, count: capacity)
            let count = Int(call(&pids, Int32(capacity * MemoryLayout<Int32>.size)))
            // Hata (-1) ya da sıfır süreç (en az launchd ve bu süreç vardır): liste yok, boş liste değil.
            guard count > 0 else { throw ProcessInspectionError.listUnavailable }
            if count < capacity { return Array(pids.prefix(min(count, capacity))) }
            capacity *= 2  // sığmamış olabilir: büyüt
        }
        throw ProcessInspectionError.listUnavailable  // hâlâ kesilmiş olabilir
    }
}
