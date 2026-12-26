import XCTest
@testable import GateGlanceCore

final class ClickActionTests: XCTestCase {
    private let since = Date(timeIntervalSince1970: 0)

    private func decide(_ state: TunnelState, profile: Bool = true, password: Bool = true) -> ClickAction {
        ClickAction.decide(state: state, hasProfile: profile, defaultHasPassword: password)
    }

    func testTable() {
        let cases: [(String, TunnelState, ClickAction)] = [
            ("kapalı", .off, .connect),
            ("koptu", .dropped, .connect),
            ("açılıyor", .connecting, .disconnect),
            ("açık", .on(since: since), .disconnect),
            ("kapanıyor", .disconnecting, .nothing),
            ("yanlış şifre", .failed(.wrongPassword), .showPanel),
            ("sertifika", .failed(.certificateChanged(old: [], new: nil)), .showPanel),
            ("doğrulama kodu", .failed(.otpRequired), .showPanel),
            ("yardımcı yok", .failed(.helperMissing), .showPanel),
            ("ulaşılamadı", .failed(.unreachable), .connect),
            ("zaten çalışıyor", .failed(.alreadyRunning), .connect),
            ("diğer hata", .failed(.other("x")), .connect),
            ("dışarıdan", .external, .showPanel),
        ]
        for (name, state, expected) in cases {
            XCTAssertEqual(decide(state), expected, name)
        }
    }

    func testNoProfileOpensNewProfile() {
        for state in [TunnelState.off, .dropped, .failed(.wrongPassword), .failed(.unreachable), .failed(.helperMissing)] {
            XCTAssertEqual(decide(state, profile: false, password: false), .newProfile, "\(state)")
        }
    }

    func testExternalWinsOverMissingProfile() {
        XCTAssertEqual(decide(.external, profile: false, password: false), .showPanel)
    }

    func testMissingPasswordOpensPanelInsteadOfConnecting() {
        XCTAssertEqual(decide(.off, password: false), .showPanel)
        XCTAssertEqual(decide(.dropped, password: false), .showPanel)
        XCTAssertEqual(decide(.failed(.unreachable), password: false), .showPanel)
        XCTAssertEqual(decide(.failed(.other("x")), password: false), .showPanel)
    }

    func testActiveTunnelCanAlwaysBeClosed() {
        XCTAssertEqual(decide(.connecting, profile: false, password: false), .disconnect)
        XCTAssertEqual(decide(.on(since: since), password: false), .disconnect)
    }
}
