import XCTest
@testable import GateGlanceCore

final class TrafficHistoryTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    private func reading(_ received: UInt64, _ sent: UInt64) -> TrafficReading {
        TrafficReading(received: received, sent: sent)
    }

    func testFirstReadingGivesNoRate() {
        var history = TrafficHistory()
        history.add(reading(1000, 100), at: start)
        XCTAssertNil(history.current)
        XCTAssertEqual(history.peak, 0)
    }

    func testRateIsByteDifferenceOverRealElapsedTime() {
        var history = TrafficHistory()
        history.add(reading(1000, 100), at: start)
        // Zamanlayıcı 2 sn istedi ama okuma 2,5 sn sonra geldi: hız gerçek süreye bölünür.
        history.add(reading(1000 + 5000, 100 + 1250), at: start.addingTimeInterval(2.5))
        XCTAssertEqual(history.current?.download ?? 0, 2000, accuracy: 0.001)
        XCTAssertEqual(history.current?.upload ?? 0, 500, accuracy: 0.001)
        XCTAssertEqual(history.peak, 2000, accuracy: 0.001)
    }

    func testKeepsOnlyLastMinute() {
        var history = TrafficHistory()
        var total: UInt64 = 0
        for step in 0...50 {
            history.add(reading(total, total), at: start.addingTimeInterval(Double(step) * 2))
            total += 200
        }
        // 100 sn boyunca 2 sn aralıkla okuma: yalnız son 60 sn kalır.
        XCTAssertEqual(history.points.count, 31)
        let newest = history.points.last!.time
        XCTAssertTrue(history.points.allSatisfy { newest.timeIntervalSince($0.time) <= TrafficHistory.window })
        XCTAssertEqual(newest.timeIntervalSince(history.points.first!.time), 60, accuracy: 0.001)
        XCTAssertEqual(history.current?.download ?? 0, 100, accuracy: 0.001)
    }

    func testCounterGoingBackwardsResetsHistory() {
        var history = TrafficHistory()
        history.add(reading(1000, 1000), at: start)
        history.add(reading(3000, 2000), at: start.addingTimeInterval(2))
        XCTAssertNotNil(history.current)
        // Tünel yeniden kuruldu: sayaç küçüldü.
        history.add(reading(10, 2500), at: start.addingTimeInterval(4))
        XCTAssertNil(history.current)
        XCTAssertTrue(history.points.isEmpty)
        // Sıfırlayan okuma yeni başlangıçtır: sonraki okumayla hız yeniden gelir.
        history.add(reading(210, 2700), at: start.addingTimeInterval(6))
        XCTAssertEqual(history.current?.download ?? 0, 100, accuracy: 0.001)
        // Yalnız gönderilen sayaç geri giderse de sıfırlanır.
        history.add(reading(410, 100), at: start.addingTimeInterval(8))
        XCTAssertNil(history.current)
    }

    func testTimeNotAdvancingResetsHistory() {
        var history = TrafficHistory()
        history.add(reading(0, 0), at: start)
        history.add(reading(100, 100), at: start.addingTimeInterval(2))
        history.add(reading(200, 200), at: start.addingTimeInterval(2))
        XCTAssertNil(history.current)
        history.add(reading(300, 300), at: start.addingTimeInterval(1))
        XCTAssertNil(history.current, "geri giden saat de güvenilmez")
    }

    func testLongGapResetsHistory() {
        var history = TrafficHistory()
        history.add(reading(0, 0), at: start)
        history.add(reading(2000, 0), at: start.addingTimeInterval(2))
        history.add(reading(4000, 0), at: start.addingTimeInterval(12))
        XCTAssertEqual(history.current?.download ?? 0, 200, accuracy: 0.001, "tam 10 sn aralık bağlanır")
        history.add(reading(6000, 0), at: start.addingTimeInterval(22.5))
        XCTAssertNil(history.current, "10 sn'den uzun aralık bağlanmaz")
        XCTAssertTrue(history.points.isEmpty)
    }

    func testResetDropsEverythingIncludingBaseline() {
        var history = TrafficHistory()
        history.add(reading(0, 0), at: start)
        history.add(reading(100, 100), at: start.addingTimeInterval(2))
        history.reset()
        XCTAssertEqual(history, TrafficHistory())
        // Eski okuma taban olarak kalmadı: ilk okuma yine hız vermez.
        history.add(reading(500, 500), at: start.addingTimeInterval(4))
        XCTAssertNil(history.current)
    }

    func testRateFormat() {
        XCTAssertEqual(TrafficFormat.rate(0), "0 B/sn")
        XCTAssertEqual(TrafficFormat.rate(-5), "0 B/sn")
        XCTAssertEqual(TrafficFormat.rate(512), "512 B/sn")
        XCTAssertEqual(TrafficFormat.rate(1_258_291), "1,2 MB/sn")
        XCTAssertEqual(TrafficFormat.rate(.infinity), "0 B/sn")
        XCTAssertEqual(TrafficFormat.rate(.nan), "0 B/sn")
    }

    func testSimulatedTrafficNeverGoesBackwardsAndVaries() {
        let since = start
        var previous = SimulatedTraffic.reading(since: since, now: since.addingTimeInterval(-300))
        var rates: [Double] = []
        for second in stride(from: -200.0, through: 300, by: 2) {
            let next = SimulatedTraffic.reading(since: since, now: since.addingTimeInterval(second))
            XCTAssertGreaterThanOrEqual(next.received, previous.received)
            XCTAssertGreaterThanOrEqual(next.sent, previous.sent)
            rates.append(Double(next.received - previous.received) / 2)
            previous = next
        }
        XCTAssertGreaterThan(rates.max()! - rates.min()!, 100_000, "grafik düz çizgi olmamalı")
    }
}
