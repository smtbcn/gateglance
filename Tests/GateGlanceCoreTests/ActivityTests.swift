import XCTest
@testable import GateGlanceCore

final class ActivityTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    private let vpn = UUID()
    private let server = UUID()

    private func event(_ kind: ActivityEvent.Kind, subject: UUID? = nil, program: String? = nil, at seconds: TimeInterval) -> ActivityEvent {
        ActivityEvent(subject: subject ?? (kind.isVPN ? vpn : server), kind: kind, program: program, date: base.addingTimeInterval(seconds))
    }

    func testNewestComesFirstEvenWhenAddedOutOfOrder() {
        var log = ActivityLog()
        log.add(event(.vpnConnected, at: 10))
        log.add(event(.serverEntered, program: "Claude", at: 30))
        log.add(event(.vpnDropped, at: 20))
        XCTAssertEqual(log.events.map(\.kind), [.serverEntered, .vpnDropped, .vpnConnected])
    }

    func testSameDateNewcomerGoesFirst() {
        var log = ActivityLog()
        log.add(event(.vpnConnected, at: 10))
        log.add(event(.vpnDisconnected, at: 10))
        XCTAssertEqual(log.events.map(\.kind), [.vpnDisconnected, .vpnConnected])
    }

    func testKeepsAtMostFiftyAndDropsOldest() {
        var log = ActivityLog()
        for index in 0..<60 { log.add(event(.serverEntered, program: "p\(index)", at: Double(index))) }
        XCTAssertEqual(log.events.count, ActivityLog.limit)
        XCTAssertEqual(log.events.first?.program, "p59")
        XCTAssertEqual(log.events.last?.program, "p10")
        // Çok eski bir kayıt dolu listeye girmez.
        log.add(event(.vpnConnected, at: -100))
        XCTAssertEqual(log.events.count, ActivityLog.limit)
        XCTAssertFalse(log.events.contains { $0.kind == .vpnConnected })
    }

    func testInitSortsAndTrims() {
        let events = (0..<70).map { event(.serverEntered, program: "p\($0)", at: Double($0)) }
        let log = ActivityLog(events: events)
        XCTAssertEqual(log.events.count, 50)
        XCTAssertEqual(log.events.first?.program, "p69")
    }

    func testLastEntryIsNewestEntryOfThatServer() {
        let other = UUID()
        var log = ActivityLog()
        XCTAssertNil(log.lastEntry(for: server))
        log.add(event(.serverEntered, program: "Terminal", at: 10))
        log.add(event(.serverEntered, program: "Claude", at: 50))
        log.add(event(.serverBlocked, program: "Terminal", at: 90))
        log.add(event(.serverEntered, subject: other, at: 100))
        XCTAssertEqual(log.lastEntry(for: server), base.addingTimeInterval(50), "engellenen deneme giriş sayılmaz")
        XCTAssertEqual(log.lastEntry(for: other), base.addingTimeInterval(100))
        XCTAssertNil(log.lastEntry(for: vpn))
    }

    func testClear() {
        var log = ActivityLog(events: [event(.vpnConnected, at: 1)])
        log.clear()
        XCTAssertTrue(log.events.isEmpty)
        XCTAssertNil(log.lastEntry(for: server))
    }

    func testEventsRoundTripThroughJSON() throws {
        let events = [event(.serverBlocked, program: "Terminal", at: 5), event(.vpnDropped, at: 7)]
        let data = try JSONEncoder().encode(events)
        XCTAssertEqual(try JSONDecoder().decode([ActivityEvent].self, from: data), events)
    }

    func testTexts() {
        func text(_ event: ActivityEvent, _ name: String?) -> String { ActivityPresentation.text(event, name: name) }
        XCTAssertEqual(text(event(.vpnConnected, at: 0), "Ofis VPN"), "Ofis VPN bağlandı")
        XCTAssertEqual(text(event(.vpnDisconnected, at: 0), "Ofis VPN"), "Ofis VPN kapandı")
        XCTAssertEqual(text(event(.vpnDropped, at: 0), "Ofis VPN"), "Ofis VPN koptu")
        XCTAssertEqual(text(event(.serverEntered, program: "Claude", at: 0), "sunucu1"), "sunucu1 · Claude girdi")
        XCTAssertEqual(text(event(.serverEntered, at: 0), "sunucu1"), "sunucu1 · girildi")
        XCTAssertEqual(text(event(.serverBlocked, program: "Terminal", at: 0), "sunucu1"), "sunucu1 · giriş engellendi (Terminal)")
        XCTAssertEqual(text(event(.serverBlocked, at: 0), "sunucu1"), "sunucu1 · giriş engellendi")
    }

    func testDeletedRecordName() {
        XCTAssertEqual(ActivityPresentation.text(event(.vpnConnected, at: 0), name: nil), "Silinmiş kayıt · bağlandı")
        XCTAssertEqual(ActivityPresentation.text(event(.vpnDisconnected, at: 0), name: nil), "Silinmiş kayıt · kapandı")
        XCTAssertEqual(ActivityPresentation.text(event(.vpnDropped, at: 0), name: nil), "Silinmiş kayıt · koptu")
        XCTAssertEqual(ActivityPresentation.text(event(.serverBlocked, program: "Terminal", at: 0), name: nil), "Silinmiş kayıt · giriş engellendi (Terminal)")
        XCTAssertEqual(ActivityPresentation.text(event(.serverEntered, program: "Claude", at: 0), name: nil), "Silinmiş kayıt · Claude girdi")
    }

    func testClockText() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Istanbul")!
        func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
            calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
        }
        let now = date(2026, 12, 26, 15, 0)
        func text(_ value: Date) -> String { ClockText.short(value, now: now, calendar: calendar) }
        XCTAssertEqual(text(date(2026, 12, 26, 0, 5)), "00:05")
        XCTAssertEqual(text(date(2026, 12, 25, 23, 59)), "dün 23:59")
        XCTAssertEqual(text(date(2026, 12, 24, 14, 20)), "24 Ara 14:20")
        XCTAssertEqual(text(date(2026, 1, 3, 9, 7)), "3 Oca 09:07")
        XCTAssertEqual(text(date(2025, 12, 24, 14, 20)), "24 Ara 2025 14:20")
        // Ay başında "dün" önceki ayın son günüdür.
        XCTAssertEqual(ClockText.short(date(2026, 11, 30, 10, 0), now: date(2026, 12, 1, 8, 0), calendar: calendar), "dün 10:00")
    }

    // MARK: Aynı kaydın birleşmesi

    func testSameSubjectKindAndProgramWithinTwoSecondsCollapses() {
        var log = ActivityLog()
        XCTAssertTrue(log.add(event(.serverEntered, program: "Claude", at: 10)))
        XCTAssertFalse(log.add(event(.serverEntered, program: "Claude", at: 11.5)))
        XCTAssertFalse(log.add(event(.serverEntered, program: "Claude", at: 8.5)), "iki yönde de 2 sn")
        XCTAssertEqual(log.events.count, 1)
        XCTAssertTrue(log.add(event(.serverEntered, program: "Claude", at: 12.5)), "2 sn'den sonra yeni kayıt")
        XCTAssertTrue(log.add(event(.serverEntered, program: "Codex", at: 12.6)), "başka program ayrı kayıt")
        XCTAssertTrue(log.add(event(.serverBlocked, program: "Claude", at: 12.7)), "başka tür ayrı kayıt")
        XCTAssertTrue(log.add(event(.serverEntered, subject: UUID(), program: "Claude", at: 12.8)), "başka sunucu ayrı kayıt")
        XCTAssertTrue(log.add(event(.serverEntered, program: nil, at: 12.9)), "adsız ile adlı ayrı kayıt")
        XCTAssertEqual(log.events.count, 6)
    }

    // MARK: VPN geçişleri

    private func status(_ state: TunnelState, profile: UUID? = nil) -> TunnelStatus {
        TunnelStatus(state: state, profileID: profile ?? (state == .off ? nil : vpn))
    }

    private func run(_ states: [TunnelStatus]) -> [ActivityEvent.Kind] {
        var detector = VPNEventDetector()
        return states.compactMap { detector.observe($0)?.kind }
    }

    func testFirstStatusIsNeverAnEvent() {
        XCTAssertEqual(run([status(.on(since: base))]), [], "uygulama zaten açık tünelle başladı")
        XCTAssertEqual(run([status(.dropped)]), [])
        XCTAssertEqual(run([status(.off)]), [])
    }

    func testConnectThenDisconnect() {
        let kinds = run([status(.off), status(.connecting), status(.on(since: base)), status(.disconnecting), status(.off)])
        XCTAssertEqual(kinds, [.vpnConnected, .vpnDisconnected], "kapanış yalnız bir kez sayılır")
    }

    func testDropAfterOpenTunnelAndReconnect() {
        let kinds = run([status(.off), status(.on(since: base)), status(.dropped), status(.connecting), status(.on(since: base)), status(.off)])
        XCTAssertEqual(kinds, [.vpnConnected, .vpnDropped, .vpnConnected, .vpnDisconnected])
    }

    func testFailedConnectIsNotDisconnected() {
        let kinds = run([status(.off), status(.connecting), status(.failed(.wrongPassword)), status(.off)])
        XCTAssertEqual(kinds, [], "hiç açılmayan tünelin başarısızlığı kapanış değildir")
        XCTAssertEqual(run([status(.off), status(.connecting), status(.off)]), [], "bağlanırken iptal de kapanış değildir")
    }

    func testOpenTunnelFailingCountsAsDropped() {
        XCTAssertEqual(run([status(.on(since: base)), status(.failed(.other("x")))]), [.vpnDropped], "ilk durum yalnız başlangıç; sonraki geçiş sayılır")
        XCTAssertEqual(run([status(.off), status(.on(since: base)), status(.failed(.other("x")))]), [.vpnConnected, .vpnDropped])
    }

    func testRebaseAndHelperLossMakeNextStatusABaseline() {
        var detector = VPNEventDetector()
        XCTAssertNil(detector.observe(status(.off)))
        XCTAssertNotNil(detector.observe(status(.on(since: base))))
        detector.rebase()
        XCTAssertNil(detector.observe(status(.on(since: base))), "yeniden bağlanınca ilk durum olay değil")
        XCTAssertEqual(detector.observe(status(.off))?.kind, .vpnDisconnected, "sonraki gerçek geçiş sayılır")
        // Yardımcı bağlantısı koptu: tünelin akıbeti bilinmez, sıradaki durum başlangıç olur.
        _ = detector.observe(status(.on(since: base)))
        XCTAssertNil(detector.observe(TunnelStatus(state: .failed(.helperMissing))))
        XCTAssertNil(detector.observe(status(.off)))
    }

    func testEventSubjectIsTheProfileThatOpenedOrClosed() {
        var detector = VPNEventDetector()
        let other = UUID()
        _ = detector.observe(status(.off))
        XCTAssertEqual(detector.observe(status(.on(since: base), profile: other))?.subject, other)
        XCTAssertEqual(detector.observe(TunnelStatus(state: .dropped, profileID: nil))?.subject, other, "kapanışta önceki profil")
        XCTAssertNil(detector.observe(TunnelStatus(state: .on(since: base), profileID: nil)), "profilsiz bağlanma kaydı konusuz olamaz")
    }
}
