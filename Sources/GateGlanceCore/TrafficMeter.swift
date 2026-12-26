import Darwin
import Foundation

/// Bir ağ arayüzünün sayaç kaydı (`getifaddrs` / `if_data`). Sayaçlar çekirdekte 32 bittir.
public struct InterfaceRecord: Equatable, Sendable {
    public var name: String
    public var isUp: Bool
    public var bytesIn: UInt32
    public var bytesOut: UInt32

    public init(name: String, isUp: Bool, bytesIn: UInt32, bytesOut: UInt32) {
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

/// 32 bitlik çekirdek sayaçlarını 64 bitte toplar; sayaç başa sararsa farkı doğru ekler.
/// Arayüz adı değişirse (yeni tünel) sıfırdan başlar.
public struct TrafficAccumulator: Equatable, Sendable {
    private var interface: String?
    private var lastIn: UInt32 = 0
    private var lastOut: UInt32 = 0
    private var totalIn: UInt64 = 0
    private var totalOut: UInt64 = 0

    public init() {}

    public mutating func reset() { self = TrafficAccumulator() }

    public mutating func update(_ record: InterfaceRecord) -> TrafficReading {
        if interface != record.name {
            self = TrafficAccumulator()
            interface = record.name
            totalIn = UInt64(record.bytesIn)
            totalOut = UInt64(record.bytesOut)
        } else {
            // Sararsa `&-` doğru farkı verir (32 bit işaretsiz aritmetik).
            totalIn += UInt64(record.bytesIn &- lastIn)
            totalOut += UInt64(record.bytesOut &- lastOut)
        }
        lastIn = record.bytesIn
        lastOut = record.bytesOut
        return TrafficReading(received: totalIn, sent: totalOut)
    }
}

/// Sistemin arayüz sayaçlarını okur (yalnız okuma; ağa ve VPN sürecine dokunmaz).
public enum SystemInterfaces {
    public static func read() -> [InterfaceRecord] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }

        var records: [InterfaceRecord] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            guard let address = entry.pointee.ifa_addr, Int32(address.pointee.sa_family) == AF_LINK,
                  let raw = entry.pointee.ifa_data else { continue }
            let data = raw.assumingMemoryBound(to: if_data.self).pointee
            records.append(InterfaceRecord(
                name: String(cString: entry.pointee.ifa_name),
                isUp: entry.pointee.ifa_flags & UInt32(IFF_UP) != 0,
                bytesIn: data.ifi_ibytes,
                bytesOut: data.ifi_obytes
            ))
        }
        return records
    }
}

/// Deneme kipi için sahte, geçen süreyle artan sayaçlar.
public enum SimulatedTraffic {
    public static func reading(since: Date, now: Date) -> TrafficReading {
        let seconds = UInt64(max(0, now.timeIntervalSince(since)))
        return TrafficReading(received: seconds * 94_000 + 1_310_000, sent: seconds * 21_500 + 240_000)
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
