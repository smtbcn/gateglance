import Darwin
import Foundation

/// Bir sürecin açık unix soketleri (yerel ölçüm için). Yalnız çekirdeğin süreç tablosundan okunur: komut satırı, ortam,
/// `ps` ya da `lsof` kullanılmaz.
struct UnixSocketInfo: Equatable, Sendable {
    /// Soketin kendi bağlandığı (bind) yol; bağlanmamışsa boş.
    var local: String
    /// Karşı ucun yolu (soket bir sunucu soketine bağlanmışsa onun yolu); yoksa boş.
    var peer: String
    /// Bağlı mı (kabul edilmiş ya da bağlanmış); dinleyen soket değil.
    var connected: Bool
}

/// Ana bağlantının kontrol soketine bağlı oturumları sayar. Ölçüm bilgi amaçlıdır; erişim kararında kullanılmaz.
///
/// ssh ana süreci kontrol soketini önce `<ControlPath>.<16 karakter>` adıyla bağlar, sonra asıl ada taşır; çekirdek
/// soketin bağlandığı adı değiştirmez. Bu yüzden eşleşme "ControlPath'in kendisi ya da `ControlPath.` ile başlayan yol"dur.
/// Ana süreçte bağlı sayılan her kabul edilmiş soket bir `ssh` istemcisidir. Bir ssh sürecinin "gerçekten bağlı" olması,
/// kendi soketlerinden birinin bu kontrol soketine bağlanmış olmasıdır (yapılandırmayı yalnız okuyan `ssh -G` bağlanmaz).
enum LocalSessionProbe {
    /// Bir sürecin açık dosya numarası üst sınırı (kötü niyetli ya da bozuk süreçte döngü olmasın).
    static let maxDescriptors = 4096

    /// Yol kontrol soketine ait mi.
    static func matches(_ path: String, controlPath: String) -> Bool {
        guard !path.isEmpty, !controlPath.isEmpty else { return false }
        return path == controlPath || path.hasPrefix(controlPath + ".")
    }

    /// Ana süreçte kontrol soketinden kabul edilmiş bağlı soket sayısı.
    static func sessionCount(in sockets: [UnixSocketInfo], controlPath: String) -> Int {
        sockets.filter { $0.connected && matches($0.local, controlPath: controlPath) }.count
    }

    /// İstemci sürecin soketlerinden biri kontrol soketine bağlı mı.
    static func isConnected(_ sockets: [UnixSocketInfo], controlPath: String) -> Bool {
        sockets.contains { $0.connected && matches($0.peer, controlPath: controlPath) }
    }

    /// Sürecin unix soketleri. Süreç kimliği (pid + başlangıç zamanı) okumadan önce ve sonra doğrulanır; değişmişse ya da
    /// okunamıyorsa nil (sayı uydurulmaz).
    static func sockets(of identity: SSHProcessIdentity) -> [UnixSocketInfo]? {
        guard let before = ProcessInfoReader.identity(of: identity.pid), before.sameStart(as: identity),
              let result = readSockets(pid: identity.pid),
              let after = ProcessInfoReader.identity(of: identity.pid), after.sameStart(as: identity) else { return nil }
        return result
    }

    private static func readSockets(pid: Int32) -> [UnixSocketInfo]? {
        let size = MemoryLayout<proc_fdinfo>.size
        var capacity = 64
        var descriptors: [proc_fdinfo] = []
        while true {
            descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: capacity)
            let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &descriptors, Int32(capacity * size))
            guard bytes > 0 else { return nil }
            let count = Int(bytes) / size
            if count < capacity {
                descriptors = Array(descriptors.prefix(count))
                break
            }
            capacity *= 2
            guard capacity <= maxDescriptors * 2 else { return nil }
        }
        var result: [UnixSocketInfo] = []
        for descriptor in descriptors.prefix(maxDescriptors) where descriptor.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var info = socket_fdinfo()
            let infoSize = Int32(MemoryLayout<socket_fdinfo>.size)
            // Süreç bu sırada bir soketi kapatmış olabilir: o numara atlanır.
            guard proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDSOCKETINFO, &info, infoSize) == infoSize,
                  info.psi.soi_kind == Int32(SOCKINFO_UN) else { continue }
            let unix = info.psi.soi_proto.pri_un
            var local = unix.unsi_addr.ua_sun
            var peer = unix.unsi_caddr.ua_sun
            result.append(UnixSocketInfo(local: path(&local), peer: path(&peer), connected: unix.unsi_conn_so != 0))
        }
        return result
    }

    private static func path(_ address: inout sockaddr_un) -> String {
        var raw = address.sun_path
        return withUnsafeBytes(of: &raw) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}
