import Foundation

/// Tünelin son bir dakikalık hız geçmişi. Ardışık sayaç okumalarından saniyedeki bayt hızını çıkarır:
/// hız = bayt farkı / iki okuma arasındaki gerçek süre (zamanlayıcının aralığına güvenilmez).
///
/// Güvenilmeyen durumda geçmiş sıfırlanır, sayı uydurulmaz: sayaç geri giderse (tünel yeniden kuruldu), zaman
/// ilerlemezse ya da iki okuma arası `maxGap`'ten uzunsa (uyku, takılma). Sıfırlayan okuma yeni başlangıç olur;
/// ilk hız bir sonraki okumayla gelir. Ölçüm durunca (panel kapandı, tünel kapandı) çağıran boş bir değer atar.
public struct TrafficHistory: Equatable, Sendable {
    /// İki okuma arasındaki hız. Birim: saniyedeki bayt.
    public struct Point: Equatable, Sendable {
        public var time: Date
        public var download: Double
        public var upload: Double

        public init(time: Date, download: Double, upload: Double) {
            self.time = time
            self.download = download
            self.upload = upload
        }
    }

    private struct Sample: Equatable, Sendable {
        var time: Date
        var reading: TrafficReading
    }

    /// Tutulan süre.
    public static let window: TimeInterval = 60
    /// Bundan uzun aralıkta iki okuma birbirine bağlanmaz.
    public static let maxGap: TimeInterval = 10

    /// Eskiden yeniye hız noktaları; hepsi son `window` saniye içindedir.
    public private(set) var points: [Point] = []
    private var last: Sample?

    public init() {}

    /// En son hız; henüz iki okuma yoksa nil ("Ölçülüyor…").
    public var current: Point? { points.last }

    /// Gösterilen noktalardaki en yüksek hız (iki yönün büyüğü).
    public var peak: Double {
        points.reduce(0) { max($0, $1.download, $1.upload) }
    }

    public mutating func add(_ reading: TrafficReading, at time: Date) {
        let sample = Sample(time: time, reading: reading)
        defer { last = sample }
        guard let previous = last else { return }
        let elapsed = time.timeIntervalSince(previous.time)
        guard elapsed > 0, elapsed <= Self.maxGap,
              reading.received >= previous.reading.received, reading.sent >= previous.reading.sent else {
            points = []
            return
        }
        points.append(Point(
            time: time,
            download: Double(reading.received - previous.reading.received) / elapsed,
            upload: Double(reading.sent - previous.reading.sent) / elapsed
        ))
        points.removeAll { time.timeIntervalSince($0.time) > Self.window }
    }

    public mutating func reset() {
        points = []
        last = nil
    }
}

extension TrafficFormat {
    /// Saniyedeki bayt: "0 B/sn", "850 KB/sn", "1,2 MB/sn".
    public static func rate(_ bytesPerSecond: Double) -> String {
        let value = bytesPerSecond.isFinite ? max(0, bytesPerSecond.rounded()) : 0
        return bytes(UInt64(min(value, Double(UInt64.max / 2)))) + "/sn"
    }
}
