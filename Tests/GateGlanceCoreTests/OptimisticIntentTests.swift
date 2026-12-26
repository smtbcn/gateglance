import XCTest
@testable import GateGlanceCore

/// Tek tıkla anahtar: hizmet yanıtı gelmeden kartın göstereceği durum ve bu durumun ne zaman bırakılacağı.
final class OptimisticIntentTests: XCTestCase {
    private let a = UUID()
    private let b = UUID()
    private let since = Date(timeIntervalSince1970: 1_000)

    private func status(_ state: TunnelState, _ id: UUID?) -> TunnelStatus {
        TunnelStatus(state: state, profileID: id)
    }

    // MARK: Gösterim

    func testConnectShowsConnectingImmediatelyFromIdleStates() {
        for state in [TunnelState.off, .dropped, .failed(.unreachable), .failed(.wrongPassword)] {
            let shown = OptimisticIntent.connect(a).display(over: status(state, state == .off ? nil : a))
            XCTAssertEqual(shown, status(.connecting, a), "\(state)")
        }
    }

    func testConnectDoesNotHideRealActiveOrExternalStates() {
        let on = status(.on(since: since), a)
        XCTAssertEqual(OptimisticIntent.connect(a).display(over: on), on)
        let external = status(.external, nil)
        XCTAssertEqual(OptimisticIntent.connect(a).display(over: external), external)
        let closing = status(.disconnecting, b)
        XCTAssertEqual(OptimisticIntent.connect(a).display(over: closing), closing)
    }

    func testDisconnectShowsClosingImmediately() {
        XCTAssertEqual(OptimisticIntent.disconnect.display(over: status(.on(since: since), a)), status(.disconnecting, a))
        XCTAssertEqual(OptimisticIntent.disconnect.display(over: status(.connecting, a)), status(.disconnecting, a))
    }

    func testDisconnectLeavesIdleStatesAlone() {
        for state in [TunnelState.off, .dropped, .failed(.otpRequired), .external] {
            let real = status(state, a)
            XCTAssertEqual(OptimisticIntent.disconnect.display(over: real), real, "\(state)")
        }
    }

    // MARK: Bırakma

    func testConnectSettlesWhenServiceReportsProgressOrResult() {
        let off = status(.off, nil)
        XCTAssertTrue(OptimisticIntent.connect(a).isSettled(by: status(.connecting, a), previous: off))
        XCTAssertTrue(OptimisticIntent.connect(a).isSettled(by: status(.on(since: since), a), previous: off))
        XCTAssertTrue(OptimisticIntent.connect(a).isSettled(by: status(.failed(.wrongPassword), a), previous: off))
        XCTAssertTrue(OptimisticIntent.connect(a).isSettled(by: status(.external, nil), previous: off))
    }

    /// Aynı durum yeniden gelirse (ör. yenileme) iyimser gösterim sürer; aksi halde anahtar geri sıçrar.
    func testRepeatedStatusDoesNotSettle() {
        let off = status(.off, nil)
        XCTAssertFalse(OptimisticIntent.connect(a).isSettled(by: off, previous: off))
        let on = status(.on(since: since), a)
        XCTAssertFalse(OptimisticIntent.disconnect.isSettled(by: on, previous: on))
    }

    /// Geçişte önce eski profil kapanır; bu "kapalı" bilgisi yeni profilin "Bağlanıyor…" gösterimini bozmaz.
    func testSwitchingKeepsConnectingWhileOldTunnelCloses() {
        let intent = OptimisticIntent.connect(a)
        XCTAssertFalse(intent.isSettled(by: status(.off, nil), previous: status(.disconnecting, b)))
        XCTAssertFalse(intent.isSettled(by: status(.dropped, b), previous: status(.on(since: since), b)))
        XCTAssertEqual(intent.display(over: status(.off, nil)), status(.connecting, a))
    }

    func testConnectForOtherProfileDoesNotSettle() {
        XCTAssertFalse(OptimisticIntent.connect(a).isSettled(by: status(.connecting, b), previous: status(.off, nil)))
    }

    func testDisconnectSettlesOnClosingOrClosed() {
        let on = status(.on(since: since), a)
        XCTAssertTrue(OptimisticIntent.disconnect.isSettled(by: status(.disconnecting, a), previous: on))
        XCTAssertTrue(OptimisticIntent.disconnect.isSettled(by: status(.off, nil), previous: on))
        XCTAssertTrue(OptimisticIntent.disconnect.isSettled(by: status(.dropped, a), previous: on))
        XCTAssertFalse(OptimisticIntent.disconnect.isSettled(by: status(.on(since: since.addingTimeInterval(1)), a), previous: status(.connecting, a)))
    }

    func testTimeoutIsBounded() {
        XCTAssertGreaterThan(OptimisticIntent.timeout, .seconds(2))
        XCTAssertLessThanOrEqual(OptimisticIntent.timeout, .seconds(30))
    }
}
