import XCTest
@testable import GateGlanceCore

final class TrafficMeterTests: XCTestCase {
    private func record(_ name: String, up: Bool = true, rx: UInt32 = 0, tx: UInt32 = 0) -> InterfaceRecord {
        InterfaceRecord(name: name, isUp: up, bytesIn: rx, bytesOut: tx)
    }

    // MARK: Arayüz seçimi

    func testPPPNames() {
        XCTAssertTrue(TunnelInterface.isPPP("ppp0"))
        XCTAssertTrue(TunnelInterface.isPPP("ppp12"))
        XCTAssertFalse(TunnelInterface.isPPP("ppp"))
        XCTAssertFalse(TunnelInterface.isPPP("pppx"))
        XCTAssertFalse(TunnelInterface.isPPP("utun3"))
        XCTAssertFalse(TunnelInterface.isPPP("en0"))
        XCTAssertFalse(TunnelInterface.isPPP("xppp0"))
    }

    func testSingleUpPPPIsSelected() {
        let records = [record("lo0"), record("en0"), record("ppp0", rx: 5, tx: 7), record("utun1")]
        XCTAssertEqual(TunnelInterface.select(records)?.name, "ppp0")
    }

    func testNoPPPSelectsNothing() {
        XCTAssertNil(TunnelInterface.select([record("lo0"), record("en0")]))
        XCTAssertNil(TunnelInterface.select([]))
    }

    func testSeveralPPPSelectsNothing() {
        XCTAssertNil(TunnelInterface.select([record("ppp0"), record("ppp1")]))
    }

    func testDownPPPIsIgnored() {
        XCTAssertNil(TunnelInterface.select([record("ppp0", up: false)]))
        // Biri kapalıysa tek açık olan seçilir.
        XCTAssertEqual(TunnelInterface.select([record("ppp0", up: false), record("ppp1")])?.name, "ppp1")
    }

    // MARK: Toplama

    func testAccumulatorFirstSampleIsRaw() {
        var accumulator = TrafficAccumulator()
        XCTAssertEqual(accumulator.update(record("ppp0", rx: 1000, tx: 200)), TrafficReading(received: 1000, sent: 200))
    }

    func testAccumulatorAddsDeltas() {
        var accumulator = TrafficAccumulator()
        _ = accumulator.update(record("ppp0", rx: 1000, tx: 200))
        XCTAssertEqual(accumulator.update(record("ppp0", rx: 1500, tx: 260)), TrafficReading(received: 1500, sent: 260))
    }

    func testAccumulatorHandlesWraparound() {
        var accumulator = TrafficAccumulator()
        _ = accumulator.update(record("ppp0", rx: UInt32.max - 99, tx: 10))
        let reading = accumulator.update(record("ppp0", rx: 50, tx: 30))
        // 100 bayt (sarmaya kadar) + 50 bayt.
        XCTAssertEqual(reading.received, UInt64(UInt32.max - 99) + 150)
        XCTAssertEqual(reading.sent, 30)
    }

    func testAccumulatorResetsWhenInterfaceChanges() {
        var accumulator = TrafficAccumulator()
        _ = accumulator.update(record("ppp0", rx: 9000, tx: 9000))
        XCTAssertEqual(accumulator.update(record("ppp1", rx: 10, tx: 20)), TrafficReading(received: 10, sent: 20))
    }

    func testAccumulatorReset() {
        var accumulator = TrafficAccumulator()
        _ = accumulator.update(record("ppp0", rx: 9000, tx: 9000))
        accumulator.reset()
        XCTAssertEqual(accumulator.update(record("ppp0", rx: 5, tx: 6)), TrafficReading(received: 5, sent: 6))
    }

    // MARK: Biçim

    func testByteFormat() {
        XCTAssertEqual(TrafficFormat.bytes(0), "0 B")
        XCTAssertEqual(TrafficFormat.bytes(512), "512 B")
        XCTAssertEqual(TrafficFormat.bytes(1023), "1023 B")
        XCTAssertEqual(TrafficFormat.bytes(1024), "1,0 KB")
        XCTAssertEqual(TrafficFormat.bytes(1536), "1,5 KB")
        XCTAssertEqual(TrafficFormat.bytes(10 * 1024), "10 KB")
        XCTAssertEqual(TrafficFormat.bytes(128 * 1024 * 1024), "128 MB")
        XCTAssertEqual(TrafficFormat.bytes(UInt64(1.2 * 1024 * 1024 * 1024)), "1,2 GB")
        // Yuvarlama sonunda "1024 KB" yazılmaz.
        XCTAssertEqual(TrafficFormat.bytes(1024 * 1024 - 1), "1,0 MB")
    }

    func testDurationHasMinuteResolution() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        func text(_ seconds: TimeInterval) -> String { TrafficFormat.duration(since: start, now: start.addingTimeInterval(seconds)) }
        XCTAssertEqual(text(0), "az önce")
        XCTAssertEqual(text(59), "az önce")
        XCTAssertEqual(text(60), "1 dk")
        XCTAssertEqual(text(119), "1 dk")
        XCTAssertEqual(text(59 * 60 + 59), "59 dk")
        XCTAssertEqual(text(3600), "1 sa")
        XCTAssertEqual(text(3600 + 5 * 60 + 30), "1 sa 5 dk")
        XCTAssertEqual(text(86_400), "1 g")
        XCTAssertEqual(text(86_400 + 3 * 3600), "1 g 3 sa")
    }

    func testDurationNeverNegative() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(TrafficFormat.duration(since: start, now: start.addingTimeInterval(-30)), "az önce")
    }

    func testSimulatedTrafficGrowsWithTime() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let early = SimulatedTraffic.reading(since: start, now: start)
        let later = SimulatedTraffic.reading(since: start, now: start.addingTimeInterval(120))
        XCTAssertGreaterThan(later.received, early.received)
        XCTAssertGreaterThan(later.sent, early.sent)
    }

    // MARK: Sistem okuyucu

    func testSystemReaderSeesLoopback() {
        let records = SystemInterfaces.read()
        XCTAssertTrue(records.contains { $0.name == "lo0" })
    }
}
