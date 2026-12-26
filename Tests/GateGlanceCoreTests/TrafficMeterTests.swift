import Darwin
import XCTest
@testable import GateGlanceCore

final class TrafficMeterTests: XCTestCase {
    private func record(_ name: String, up: Bool = true, rx: UInt64 = 0, tx: UInt64 = 0) -> InterfaceRecord {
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

    // MARK: Ham yanıt ayrıştırma (IFMIB_IFDATA)

    /// Çekirdeğin döndüreceği biçimde bir `ifmibdata` tamponu.
    private func rawReply(name: String, flags: UInt32 = UInt32(IFF_UP), rx: UInt64, tx: UInt64) -> [UInt8] {
        var data = ifmibdata()
        withUnsafeMutableBytes(of: &data.ifmd_name) { bytes in
            for (index, byte) in name.utf8.prefix(bytes.count).enumerated() { bytes[index] = byte }
        }
        data.ifmd_flags = flags
        data.ifmd_data.ifi_ibytes = rx
        data.ifmd_data.ifi_obytes = tx
        return withUnsafeBytes(of: &data) { Array($0) }
    }

    private func parse(_ bytes: [UInt8], as name: String = "ppp0") -> InterfaceRecord? {
        bytes.withUnsafeBytes { InterfaceCounters.parse($0, expectedName: name) }
    }

    func testParsesFullReply() {
        let reply = rawReply(name: "ppp0", rx: 5_000_000_000, tx: 7)
        XCTAssertEqual(parse(reply), InterfaceRecord(name: "ppp0", isUp: true, bytesIn: 5_000_000_000, bytesOut: 7))
    }

    func testValuesAbove4GBAreKept() {
        let big = UInt64(UInt32.max) * 3 + 123
        let record = parse(rawReply(name: "ppp0", rx: big, tx: big + 1))
        XCTAssertEqual(record?.bytesIn, big)
        XCTAssertEqual(record?.bytesOut, big + 1)
        // 64 bitin üst sınırı da bozulmadan okunur.
        XCTAssertEqual(parse(rawReply(name: "ppp0", rx: .max, tx: .max))?.bytesIn, .max)
    }

    func testInterfaceDownFlag() {
        XCTAssertEqual(parse(rawReply(name: "ppp0", flags: 0, rx: 1, tx: 2))?.isUp, false)
    }

    func testShortOrEmptyReplyIsRejected() {
        let reply = rawReply(name: "ppp0", rx: 1, tx: 2)
        XCTAssertNil(parse([]))
        XCTAssertNil(parse([0]))
        XCTAssertNil(parse(Array(reply.prefix(reply.count - 1))))
        XCTAssertNil(parse(Array(reply.prefix(reply.count / 2))))
        XCTAssertNotNil(parse(reply))
    }

    func testLongerReplyIsReadFromTheStart() {
        // Fazladan bayt zararsızdır; okuma yalnız yapı kadarını kullanır.
        XCTAssertEqual(parse(rawReply(name: "ppp0", rx: 9, tx: 8) + [0xFF, 0xFF, 0xFF])?.bytesIn, 9)
    }

    func testReplyForAnotherInterfaceIsRejected() {
        XCTAssertNil(parse(rawReply(name: "ppp1", rx: 1, tx: 2), as: "ppp0"))
        XCTAssertNil(parse(rawReply(name: "ppp0", rx: 1, tx: 2), as: "ppp"))
    }

    func testUnterminatedNameIsRejected() {
        var reply = rawReply(name: "ppp0", rx: 1, tx: 2)
        // Ad alanı (ilk IFNAMSIZ bayt) sonlandırıcısız dolu.
        for index in 0..<Int(IFNAMSIZ) { reply[index] = UInt8(ascii: "p") }
        XCTAssertNil(parse(reply, as: String(repeating: "p", count: Int(IFNAMSIZ))))
        XCTAssertNil(parse(reply, as: "ppp0"))
    }

    func testGarbageNeverCrashes() {
        var generator = SystemRandomNumberGenerator()
        for length in [0, 1, 7, 64, MemoryLayout<ifmibdata>.size - 1, MemoryLayout<ifmibdata>.size, MemoryLayout<ifmibdata>.size + 9] {
            for _ in 0..<50 {
                let bytes = (0..<length).map { _ in UInt8.random(in: 0...255, using: &generator) }
                _ = parse(bytes)
            }
        }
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
        XCTAssertTrue(records.contains { $0.name == "lo0" && $0.isUp })
    }

    func testSystemReaderIsMonotonicOnLoopback() {
        func loopback() -> InterfaceRecord? { SystemInterfaces.read().first { $0.name == "lo0" } }
        guard let first = loopback(), let second = loopback() else { return XCTFail("lo0 okunamadı") }
        XCTAssertGreaterThanOrEqual(second.bytesIn, first.bytesIn)
        XCTAssertGreaterThanOrEqual(second.bytesOut, first.bytesOut)
    }
}
