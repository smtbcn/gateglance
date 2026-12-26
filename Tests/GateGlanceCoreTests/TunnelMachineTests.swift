import XCTest
@testable import GateGlanceCore

final class TunnelMachineTests: XCTestCase {
    private let id = UUID()
    private let other = UUID()
    private let now = Date(timeIntervalSince1970: 1_000)
    private let old = [String(repeating: "0f", count: 32)]
    private let digest = String(repeating: "ab12", count: 16)

    private func machine(after events: [TunnelEvent]) -> TunnelMachine {
        var machine = TunnelMachine()
        for event in events { machine.handle(event, at: now) }
        return machine
    }

    private var connect: TunnelEvent { .connectRequested(profileID: id, knownCerts: old) }
    private var upLines: [TunnelEvent] {
        ["INFO:  Connected to gateway.", "INFO:  Authenticated.", "INFO:  Tunnel is up and running."].map { .logLine($0) }
    }

    func testStartsOff() {
        XCTAssertEqual(TunnelMachine().status, .off)
    }

    func testHappyPath() {
        var machine = TunnelMachine()
        XCTAssertEqual(machine.handle(connect, at: now), TunnelStatus(state: .connecting, profileID: id))
        machine.handle(.logLine("INFO:  Connected to gateway."), at: now)
        XCTAssertEqual(machine.status.state, .connecting)
        machine.handle(.logLine("INFO:  Authenticated."), at: now)
        XCTAssertEqual(machine.status.state, .connecting)
        machine.handle(.logLine("INFO:  Tunnel is up and running."), at: now)
        XCTAssertEqual(machine.status, TunnelStatus(state: .on(since: now), profileID: id))
        machine.handle(.disconnectRequested, at: now)
        XCTAssertEqual(machine.status, TunnelStatus(state: .disconnecting, profileID: id))
        machine.handle(.logLine("INFO:  Closed connection to gateway."), at: now)
        XCTAssertEqual(machine.status.state, .disconnecting)
        machine.handle(.processExited(code: 0), at: now)
        XCTAssertEqual(machine.status, .off)
    }

    func testDisconnectWhileConnectingIsNotAnError() {
        var machine = machine(after: [connect, .logLine("INFO:  Connected to gateway.")])
        machine.handle(.disconnectRequested, at: now)
        XCTAssertEqual(machine.status, TunnelStatus(state: .disconnecting, profileID: id))
        machine.handle(.processExited(code: 143), at: now)
        XCTAssertEqual(machine.status, .off)
    }

    func testDisconnectWhileConnectingWithErrorSeenStillEndsOff() {
        var machine = machine(after: [connect, .logLine("ERROR:  Could not authenticate to gateway. Please check the password, client certificate, etc.")])
        machine.handle(.disconnectRequested, at: now)
        machine.handle(.processExited(code: 1), at: now)
        XCTAssertEqual(machine.status, .off)
    }

    func testUnexpectedExitWhileOnDrops() {
        var machine = machine(after: [connect] + upLines)
        machine.handle(.processExited(code: nil), at: now)
        XCTAssertEqual(machine.status, TunnelStatus(state: .dropped, profileID: id))
    }

    func testLinkLostWhileOnDrops() {
        var machine = machine(after: [connect] + upLines)
        machine.handle(.linkLost, at: now)
        XCTAssertEqual(machine.status.state, .dropped)
        // Süreç sonradan çıksa da durum değişmez.
        machine.handle(.processExited(code: 0), at: now)
        XCTAssertEqual(machine.status.state, .dropped)
    }

    func testDoesNotReconnectByItself() {
        var machine = machine(after: [connect] + upLines + [.linkLost])
        for event in [TunnelEvent.logLine("INFO:  Connected to gateway."), .logLine("INFO:  Tunnel is up and running."), .processExited(code: 0), .externalGone, .linkLost] {
            machine.handle(event, at: now)
            XCTAssertEqual(machine.status, TunnelStatus(state: .dropped, profileID: id))
        }
    }

    func testWrongPasswordFailsOnExit() {
        var machine = machine(after: [connect, .logLine("INFO:  Connected to gateway."),
                                      .logLine("ERROR:  Could not authenticate to gateway. Please check the password, client certificate, etc.")])
        XCTAssertEqual(machine.status.state, .connecting)
        machine.handle(.processExited(code: 1), at: now)
        XCTAssertEqual(machine.status, TunnelStatus(state: .failed(.wrongPassword), profileID: id))
    }

    func testCertificateChangedCollectsOldAndNew() {
        var machine = machine(after: [connect, .logLine("INFO:  Connected to gateway."),
                                      .logLine("ERROR:  Gateway certificate validation failed, and the certificate digest is not in the local whitelist. If you trust it, rerun with:"),
                                      .logLine("ERROR:      --trusted-cert \(digest)"),
                                      .logLine("ERROR:      trusted-cert = \(String(repeating: "11", count: 32))")])
        machine.handle(.processExited(code: 1), at: now)
        XCTAssertEqual(machine.status.state, .failed(.certificateChanged(old: old, new: digest)))
    }

    func testCertificateChangedWithoutDigest() {
        var machine = machine(after: [connect, .logLine("ERROR:  Gateway certificate validation failed, and the certificate digest is not in the local whitelist.")])
        machine.handle(.processExited(code: 1), at: now)
        XCTAssertEqual(machine.status.state, .failed(.certificateChanged(old: old, new: nil)))
    }

    func testDigestBeforeCertificateFailureIsIgnored() {
        var machine = machine(after: [connect, .logLine("INFO:  \(digest)"),
                                      .logLine("ERROR:  Gateway certificate validation failed, and the certificate digest is not in the local whitelist.")])
        machine.handle(.processExited(code: 1), at: now)
        XCTAssertEqual(machine.status.state, .failed(.certificateChanged(old: old, new: nil)))
    }

    func testOtpRequired() {
        var machine = machine(after: [connect, .logLine("ERROR:  Two-factor authentication token needed.")])
        machine.handle(.processExited(code: 1), at: now)
        XCTAssertEqual(machine.status.state, .failed(.otpRequired))
    }

    func testExitWithoutAnyErrorBeforeGatewayIsUnreachable() {
        var machine = machine(after: [connect])
        machine.handle(.processExited(code: 1), at: now)
        XCTAssertEqual(machine.status.state, .failed(.unreachable))
    }

    func testExitWithoutErrorAfterGatewayIsOther() {
        var machine = machine(after: [connect, .logLine("INFO:  Connected to gateway.")])
        machine.handle(.processExited(code: 1), at: now)
        guard case .failed(.other) = machine.status.state else { return XCTFail("\(machine.status)") }
    }

    func testRetryAfterFailureStartsClean() {
        var machine = machine(after: [connect, .logLine("ERROR:  Could not authenticate to gateway. Please check the password, client certificate, etc."), .processExited(code: 1)])
        machine.handle(.connectRequested(profileID: other, knownCerts: []), at: now)
        XCTAssertEqual(machine.status, TunnelStatus(state: .connecting, profileID: other))
        machine.handle(.processExited(code: 1), at: now)
        XCTAssertEqual(machine.status.state, .failed(.unreachable))  // eski hata taşınmadı
    }

    func testDisconnectDismissesDroppedAndFailed() {
        var dropped = machine(after: [connect] + upLines + [.linkLost])
        dropped.handle(.disconnectRequested, at: now)
        XCTAssertEqual(dropped.status, .off)
        var failed = machine(after: [connect, .processExited(code: 1)])
        failed.handle(.disconnectRequested, at: now)
        XCTAssertEqual(failed.status, .off)
    }

    // MARK: Dışarıdan açık

    func testExternalAppearsAndGoes() {
        var machine = TunnelMachine()
        machine.handle(.externalAppeared, at: now)
        XCTAssertEqual(machine.status, TunnelStatus(state: .external, profileID: nil))
        machine.handle(.externalGone, at: now)
        XCTAssertEqual(machine.status, .off)
    }

    func testConnectRequestIsRejectedWhileExternal() {
        var machine = machine(after: [.externalAppeared])
        machine.handle(connect, at: now)
        XCTAssertEqual(machine.status.state, .external)
        machine.handle(.disconnectRequested, at: now)
        XCTAssertEqual(machine.status.state, .external)
        machine.handle(.processExited(code: 0), at: now)
        XCTAssertEqual(machine.status.state, .external)
    }

    func testExternalDoesNotOverrideOwnTunnel() {
        var machine = machine(after: [connect] + upLines)
        machine.handle(.externalAppeared, at: now)
        XCTAssertEqual(machine.status.state, .on(since: now))
        XCTAssertEqual(machine.status.profileID, id)
        XCTAssertTrue(machine.status.externalAlongside, "kendi tüneli açıkken dışarıda başka VPN: yalnız uyarı")
    }

    func testExternalAlongsideIsClearedWhenItGoesOrOwnTunnelEnds() {
        var machine = machine(after: [connect] + upLines + [.externalAppeared])
        machine.handle(.externalGone, at: now)
        XCTAssertEqual(machine.status, TunnelStatus(state: .on(since: now), profileID: id))
        machine.handle(.externalAppeared, at: now)
        machine.handle(.processExited(code: nil), at: now)
        XCTAssertEqual(machine.status.state, .dropped)
        XCTAssertFalse(machine.status.externalAlongside, "kendi tüneli bitince uyarı kalkar")
        machine.handle(.externalAppeared, at: now)
        XCTAssertEqual(machine.status, TunnelStatus(state: .external, profileID: nil))
    }

    /// Eski yardımcının gönderdiği durumda alan yoktur: çözülür, uyarı kapalı sayılır.
    func testStatusWithoutAlongsideFieldDecodes() throws {
        var status = TunnelStatus(state: .on(since: now), profileID: id)
        let encoded = try JSONEncoder().encode(status)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object.removeValue(forKey: "externalAlongside")
        let old = try JSONSerialization.data(withJSONObject: object)
        XCTAssertEqual(try JSONDecoder().decode(TunnelStatus.self, from: old), status)
        status.externalAlongside = true
        XCTAssertEqual(try JSONDecoder().decode(TunnelStatus.self, from: JSONEncoder().encode(status)), status)
    }

    // MARK: Geçersiz olaylar durumu bozmaz

    func testInvalidEventsLeaveStateUnchanged() {
        let events: [TunnelEvent] = [
            .disconnectRequested, .processExited(code: 0), .externalGone, .linkLost,
            .logLine("INFO:  Tunnel is up and running."), .logLine("garbage"), .logLine(""),
        ]
        var machine = TunnelMachine()
        for event in events {
            machine.handle(event, at: now)
            XCTAssertEqual(machine.status, .off, "\(event)")
        }
    }

    func testSecondConnectWhileBusyIsIgnored() {
        var machine = machine(after: [connect])
        machine.handle(.connectRequested(profileID: other, knownCerts: []), at: now)
        XCTAssertEqual(machine.status, TunnelStatus(state: .connecting, profileID: id))
        machine.handle(.disconnectRequested, at: now)
        machine.handle(connect, at: now)
        XCTAssertEqual(machine.status.state, .disconnecting)
    }

    func testTunnelUpLineIsIgnoredOutsideConnecting() {
        var machine = machine(after: [connect, .disconnectRequested])
        machine.handle(.logLine("INFO:  Tunnel is up and running."), at: now)
        XCTAssertEqual(machine.status.state, .disconnecting)
    }

    func testFailureMessagesAreNonEmpty() {
        let failures: [TunnelFailure] = [.wrongPassword, .certificateChanged(old: [], new: nil), .certificateChanged(old: [], new: "a"), .otpRequired, .unreachable, .alreadyRunning, .helperMissing, .other("x")]
        for failure in failures {
            XCTAssertFalse(failure.message.isEmpty)
            XCTAssertFalse(failure.shortName.isEmpty)
        }
    }

    func testFirstSeenCertificateIsNotReportedAsChange() {
        let first = TunnelFailure.certificateChanged(old: [], new: String(repeating: "a", count: 64))
        XCTAssertEqual(first.shortName, "sertifika doğrulanamadı")
        XCTAssertFalse(first.message.contains("değişti"))
        let changed = TunnelFailure.certificateChanged(old: [String(repeating: "b", count: 64)], new: nil)
        XCTAssertEqual(changed.shortName, "sertifika değişti")
    }
}
