import Darwin
import Foundation

/// Bir ağ arayüzünün 64 bitlik sayaç kaydı (`IFMIB_IFDATA` / `if_data64`).
public struct InterfaceRecord: Equatable, Sendable {
    public var name: String
    public var isUp: Bool
    public var bytesIn: UInt64
    public var bytesOut: UInt64

    public init(name: String, isUp: Bool, bytesIn: UInt64, bytesOut: UInt64) {
        self.name = name
        self.isUp = isUp
        self.bytesIn = bytesIn
        self.bytesOut = bytesOut
    }
}

/// Bu uygulamanın tüneline ait ppp arayüzünü seçer. Yanlış arayüzü göstermektense hiçbirini göstermez:
/// tam bir açık ppp arayüzü varsa o, hiç ya da birden çok varsa nil.
public enum TunnelInterface {
    public static func isPPP(_ name: String) -> Bool {
        guard name.hasPrefix("ppp"), name.count > 3 else { return false }
        return name.dropFirst(3).allSatisfy { $0.isASCII && $0.isNumber }
    }

    public static func select(_ records: [InterfaceRecord]) -> InterfaceRecord? {
        let candidates = records.filter { isPPP($0.name) && $0.isUp }
        return candidates.count == 1 ? candidates[0] : nil
    }
}

/// Okunan toplam bayt sayıları.
public struct TrafficReading: Equatable, Sendable {
    public var received: UInt64
    public var sent: UInt64

    public init(received: UInt64, sent: UInt64) {
        self.received = received
        self.sent = sent
    }
}

/// `sysctl(IFMIB_IFDATA)` yanıtı (`ifmibdata`) ayrıştırıcısı. Tamponun uzunluğu ve adı denetlenir; bozuk ya da
/// kısa yanıttan sayı üretilmez.
///
/// Neden bu yol: root olmayan süreçte `getifaddrs` ve `sysctl(NET_RT_IFLIST2)` sayaçları 32 bite kesip 1 KB'a
/// yuvarlar (4 GB'ı aşan arayüzde baştan başlar). `IFMIB_IFDATA` / `IFDATA_GENERAL` tam 64 bit ve bayt hassasiyetiyle
/// verir (macOS 27'de ölçüldü, `netstat -ib` ile aynı).
public enum InterfaceCounters {
    /// `bytes` tam bir `ifmibdata` taşımıyorsa ya da içindeki ad `expectedName` değilse nil.
    public static func parse(_ bytes: UnsafeRawBufferPointer, expectedName: String) -> InterfaceRecord? {
        guard bytes.count >= MemoryLayout<ifmibdata>.size else { return nil }
        let data = bytes.loadUnaligned(as: ifmibdata.self)
        let nameBytes = withUnsafeBytes(of: data.ifmd_name) { Array($0) }
        // Ad sonlandırılmış olmalı; sonlandırıcı yoksa yanıt bozuktur.
        guard let end = nameBytes.firstIndex(of: 0),
              String(decoding: nameBytes[..<end], as: UTF8.self) == expectedName else { return nil }
        return InterfaceRecord(
            name: expectedName,
            isUp: data.ifmd_flags & UInt32(IFF_UP) != 0,
            bytesIn: data.ifmd_data.ifi_ibytes,
            bytesOut: data.ifmd_data.ifi_obytes
        )
    }
}

/// Sistemin arayüz sayaçlarını okur (yalnız okuma; ağa ve VPN sürecine dokunmaz).
public enum SystemInterfaces {
    public static func read() -> [InterfaceRecord] {
        guard let list = if_nameindex() else { return [] }
        defer { if_freenameindex(list) }

        var records: [InterfaceRecord] = []
        var cursor = list
        while cursor.pointee.if_index != 0, let namePointer = cursor.pointee.if_name {
            defer { cursor += 1 }
            let name = String(cString: namePointer)
            var mib: [Int32] = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFDATA, Int32(cursor.pointee.if_index), IFDATA_GENERAL]
            var buffer = [UInt8](repeating: 0, count: MemoryLayout<ifmibdata>.size)
            var length = buffer.count
            guard sysctl(&mib, UInt32(mib.count), &buffer, &length, nil, 0) == 0, length <= buffer.count else { continue }
            let record = buffer.withUnsafeBytes { InterfaceCounters.parse(UnsafeRawBufferPointer(rebasing: $0.prefix(length)), expectedName: name) }
            if let record { records.append(record) }
        }
        return records
    }
}

/// Deneme kipi için sahte, geçen süreyle artan sayaçlar. Hız dalgalıdır ki grafik canlı görünsün; sayaç tünel
/// açılmadan `lead` saniye önceden sayıyormuş gibi tanımlıdır, böylece açılışta geçmiş de doldurulabilir.
public enum SimulatedTraffic {
    /// Tünel açılmadan önceki varsayımsal süre (saniye).
    public static let lead: TimeInterval = 120

    public static func reading(since: Date, now: Date) -> TrafficReading {
        let u = max(-lead, now.timeIntervalSince(since)) + lead
        // Hızın çözümlü integrali (hız her zaman > 0 olduğundan sayaç hiç geri gitmez).
        let down = 1_100_000 * (u + 0.55 * 6 * (1 - cos(u / 6)) + 0.2 * 1.7 * (cos(1) - cos(u / 1.7 + 1)))
        let up = 140_000 * (u + 0.7 * 4.5 * (cos(2) - cos(u / 4.5 + 2)) + 0.15 * 1.3 * (1 - cos(u / 1.3)))
        return TrafficReading(received: UInt64(down) + 1_310_000, sent: UInt64(up) + 240_000)
    }
}

/// Panelde gösterilen sayı ve süre biçimleri. Arayüz dili Türkçe olduğundan ondalık ayracı virgüldür.
public enum TrafficFormat {
    /// 0 B, 512 B, 1,5 KB, 12 MB, 1,2 GB (1024 tabanı).
    public static func bytes(_ count: UInt64) -> String {
        if count < 1024 { return "\(count) B" }
        let units = ["KB", "MB", "GB", "TB"]
        var value = Double(count) / 1024
        var unit = 0
        while value >= 1024, unit < units.count - 1 {
            value /= 1024
            unit += 1
        }
        // Gösterilecek haneye yuvarlandıktan sonra 1024'e ulaşırsa bir üst birime geç.
        if value >= 1023.5, unit < units.count - 1 {
            value /= 1024
            unit += 1
        }
        let text = value < 10 ? String(format: "%.1f", value) : String(format: "%.0f", value)
        return text.replacingOccurrences(of: ".", with: ",") + " " + units[unit]
    }

    /// Dakika çözünürlüğü: ilk dakika "az önce", sonra "5 dk", "1 sa 5 dk", "2 g 3 sa".
    public static func duration(since: Date, now: Date) -> String {
        let minutes = Int(max(0, now.timeIntervalSince(since))) / 60
        if minutes < 1 { return "az önce" }
        if minutes < 60 { return "\(minutes) dk" }
        let hours = minutes / 60
        if hours < 24 {
            let rest = minutes % 60
            return rest == 0 ? "\(hours) sa" : "\(hours) sa \(rest) dk"
        }
        let days = hours / 24
        let restHours = hours % 24
        return restHours == 0 ? "\(days) g" : "\(days) g \(restHours) sa"
    }
}
