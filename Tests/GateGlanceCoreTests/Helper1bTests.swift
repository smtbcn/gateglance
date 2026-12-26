import XCTest
@testable import GateGlanceCore

/// 1b: openfortivpn 1.24.2 kaynağından okunan gerçek satır biçimleri, yeni durum makinesi olayları,
/// bayt sınırları, görünüm kuralları ve XPC zarfı.
final class RealLogLineTests: XCTestCase {
    private let digest = String(repeating: "ab12", count: 16)
    private let old = [String(repeating: "0f", count: 32)]
    private let id = UUID()

    /// Sertifika hatasının kaynaktaki satır sırası (hepsi ERROR).
    private var certificateLines: [String] {
        [
            "ERROR:  Gateway certificate validation failed, and the certificate digest is not in the local whitelist.",
            "ERROR:  If you trust it, rerun with:",
            "ERROR:      --trusted-cert \(digest)",
            "ERROR:  or add this line to your configuration file:",
            "ERROR:      trusted-cert = \(digest)",
            "ERROR:  Gateway certificate:",
            "ERROR:      subject:",
            "ERROR:          CN=vpn.example.com",
            "ERROR:      issuer:",
            "ERROR:          CN=Example CA",
            "ERROR:      sha256 digest:",
            "ERROR:          \(digest)",
        ]
    }

    private func run(_ lines: [String], exit code: Int32 = 1) -> TunnelStatus {
        var machine = TunnelMachine()
        machine.handle(.connectRequested(profileID: id, knownCerts: old))
        for line in lines { machine.handle(.logLine(line)) }
        machine.handle(.processExited(code: code))
        return machine.status
    }

    func testCertificateLineSequenceYieldsDigestOnce() {
        XCTAssertEqual(LogParser.parse(certificateLines[0]), .certificateValidationFailed(digest: nil))
        XCTAssertNil(LogParser.parse(certificateLines[1]))
        XCTAssertEqual(LogParser.parse(certificateLines[2]), .certificateDigest(digest))
        XCTAssertNil(LogParser.parse(certificateLines[3]))
        XCTAssertEqual(LogParser.parse(certificateLines[4]), .certificateDigest(digest))
        XCTAssertNil(LogParser.parse(certificateLines[10]))
        XCTAssertEqual(LogParser.parse(certificateLines[11]), .certificateDigest(digest))
        XCTAssertEqual(run(certificateLines).state, .failed(.certificateChanged(old: old, new: digest)))
    }

    func testPrefixSpacingOfRealOutput() {
        // Gerçek çıktıda önekler "INFO:   " (üç boşluk), "ERROR:  ", "WARN:   ", "DEBUG:  ".
        XCTAssertEqual(LogParser.parse("INFO:   Connected to gateway."), .connectedToGateway)
        XCTAssertEqual(LogParser.parse("INFO:   Tunnel is up and running."), .tunnelUp)
        XCTAssertNil(LogParser.parse("WARN:   Bad address in resolv.conf"))
        XCTAssertNil(LogParser.parse("DEBUG:  something"))
    }

    func testOTPPromptWithoutNewline() {
        XCTAssertEqual(LogParser.parse("Two-factor authentication token: "), .otpRequested)
        XCTAssertEqual(LogParser.parse("ERROR:  No OTP specified"), .otpRequested)
        XCTAssertEqual(LogParser.parse("ERROR:  No token specified"), .otpRequested)
    }

    func testOTPIsNotOverriddenByFollowingAuthenticationError() {
        let status = run([
            "INFO:   Connected to gateway.",
            "Two-factor authentication token: ",
            "ERROR:  No OTP specified",
            "ERROR:  Could not authenticate to gateway. Please check the password, client certificate, etc.",
        ])
        XCTAssertEqual(status.state, .failed(.otpRequired))
    }

    func testAuthenticationErrorAloneIsWrongPassword() {
        let status = run([
            "INFO:   Connected to gateway.",
            "ERROR:  Could not authenticate to gateway. Please check the password, client certificate, etc.",
        ])
        XCTAssertEqual(status.state, .failed(.wrongPassword))
    }

    func testUnreachableLines() {
        for line in [
            "ERROR:  getaddrinfo: nodename nor servname provided, or not known",
            "ERROR:  connect: Connection refused",
            "ERROR:  SSL_connect: error:0A000126:SSL routines::unexpected eof while reading",
        ] {
            XCTAssertEqual(LogParser.parse(line), .unreachable, line)
        }
        XCTAssertEqual(run(["ERROR:  connect: Connection refused"]).state, .failed(.unreachable))
        XCTAssertNil(LogParser.parse("INFO:   Connected to gateway.").flatMap { $0 == .unreachable ? $0 : nil })
    }

    func testLaunchFailedOnlyWhileConnecting() {
        var machine = TunnelMachine()
        machine.handle(.launchFailed(.other("x")))
        XCTAssertEqual(machine.status, .off)
        machine.handle(.connectRequested(profileID: id, knownCerts: []))
        machine.handle(.launchFailed(.other("kopya yok")))
        XCTAssertEqual(machine.status, TunnelStatus(state: .failed(.other("kopya yok")), profileID: id))
        // Uyarı kapatılıp yeniden denenebilir.
        machine.handle(.connectRequested(profileID: id, knownCerts: []))
        XCTAssertEqual(machine.status.state, .connecting)
    }

    func testCloseTimedOutFlagLifecycle() {
        var machine = TunnelMachine()
        machine.handle(.closeTimedOut)
        XCTAssertFalse(machine.status.closeStuck)
        machine.handle(.connectRequested(profileID: id, knownCerts: []))
        machine.handle(.logLine("INFO:   Tunnel is up and running."))
        machine.handle(.closeTimedOut)
        XCTAssertFalse(machine.status.closeStuck, "kapanış istenmeden bayrak kalkmaz")
        machine.handle(.disconnectRequested)
        machine.handle(.closeTimedOut)
        XCTAssertTrue(machine.status.closeStuck)
        XCTAssertEqual(machine.status.state, .disconnecting)
        machine.handle(.processExited(code: nil))
        XCTAssertEqual(machine.status, .off)
    }
}

final class ByteLimitTests: XCTestCase {
    // openfortivpn 1.24.2 src/config.h: USERNAME_SIZE 64, REALM_SIZE 63, GATEWAY_HOST_SIZE 253, PASSWORD_SIZE 256.
    func testLimitsMatchConfigHeader() {
        XCTAssertEqual(ProfileValidator.maxUsernameBytes, 64)
        XCTAssertEqual(ProfileValidator.maxRealmBytes, 63)
        XCTAssertEqual(ProfileValidator.maxHostLength, 253)
        XCTAssertEqual(ProfileValidator.maxPasswordBytes, 256)
    }

    func testUsernameBytes() {
        XCTAssertNoThrow(try ProfileValidator.validateUsername(String(repeating: "a", count: 64)).get())
        XCTAssertThrowsError(try ProfileValidator.validateUsername(String(repeating: "a", count: 65)).get())
        // "ı" 2 bayttır: 32 karakter = 64 bayt kabul, 33 karakter = 66 bayt ret (sessiz kesilme yok).
        XCTAssertNoThrow(try ProfileValidator.validateUsername(String(repeating: "ı", count: 32)).get())
        XCTAssertThrowsError(try ProfileValidator.validateUsername(String(repeating: "ı", count: 33)).get())
        XCTAssertThrowsError(try ProfileValidator.validateUsername(String(repeating: "a", count: 63) + "ı").get())
    }

    func testRealmBytes() {
        XCTAssertNoThrow(try ProfileValidator.validateRealm(String(repeating: "r", count: 63)).get())
        XCTAssertThrowsError(try ProfileValidator.validateRealm(String(repeating: "r", count: 64)).get())
        XCTAssertThrowsError(try ProfileValidator.validateRealm(String(repeating: "ı", count: 32)).get())
    }

    func testHostAtLimit() {
        let label = String(repeating: "a", count: 63)
        let host253 = [label, label, label, String(repeating: "b", count: 61)].joined(separator: ".")
        XCTAssertEqual(host253.count, 253)
        XCTAssertNoThrow(try ProfileValidator.validateHost(host253).get())
        XCTAssertThrowsError(try ProfileValidator.validateHost(host253 + "b").get())
    }

    func testPasswordBytesAreMeasuredNotCharacters() {
        XCTAssertNil(ProfileValidator.validatePassword(Secret(String(repeating: "a", count: 256))))
        XCTAssertNotNil(ProfileValidator.validatePassword(Secret(String(repeating: "a", count: 257))))
        XCTAssertNotNil(ProfileValidator.validatePassword(Secret(String(repeating: "ı", count: 129))))
    }

    func testLengthMessageDoesNotEchoInput() {
        let long = "gizli-kullanici-" + String(repeating: "x", count: 60)
        guard case .failure(let error) = ProfileValidator.validateUsername(long) else { return XCTFail() }
        XCTAssertFalse(error.message.contains("gizli-kullanici"))
    }
}

final class StatusPresentationTests: XCTestCase {
    private let profile = VPNProfile(name: "Ofis VPN", host: "vpn.example.com", username: "deneme")

    private func entries(_ count: Int = 1) -> [ProfileEntry] {
        (0..<count).map { ProfileEntry(profile: VPNProfile(name: "VPN \($0)", host: "vpn.example.com", username: "deneme"), hasPassword: true) }
    }

    func testIconKinds() {
        func kind(_ state: TunnelState, noResponse: Bool = false, profiles: Bool = true) -> StatusIconKind {
            StatusPresentation.iconKind(status: TunnelStatus(state: state, profileID: UUID()), noResponse: noResponse, hasProfiles: profiles)
        }
        XCTAssertEqual(kind(.off), .off)
        XCTAssertEqual(kind(.off, profiles: false), .noProfile)
        XCTAssertEqual(kind(.on(since: Date())), .on)
        XCTAssertEqual(kind(.on(since: Date()), noResponse: true), .noResponse)
        XCTAssertEqual(kind(.off, noResponse: true), .off, "yanıt yok bayrağı yalnız açık tünelde geçerli")
        XCTAssertEqual(kind(.dropped), .dropped)
        XCTAssertEqual(kind(.failed(.unreachable)), .failed)
        XCTAssertEqual(kind(.external), .external)
    }

    func testSummaryText() {
        let list = [ProfileEntry(profile: profile, hasPassword: true)]
        let on = TunnelStatus(state: .on(since: Date()), profileID: profile.id)
        XCTAssertEqual(StatusPresentation.summary(status: on, entries: list, noResponse: false), "GateGlance: Ofis VPN açık")
        XCTAssertEqual(
            StatusPresentation.summary(status: on, entries: list, noResponse: true),
            "GateGlance: Ofis VPN açık, denetim adresi yanıt vermiyor"
        )
        XCTAssertEqual(
            StatusPresentation.summary(status: TunnelStatus(state: .disconnecting, profileID: profile.id, closeStuck: true), entries: list, noResponse: false),
            "GateGlance: Ofis VPN kapanmıyor"
        )
        XCTAssertEqual(StatusPresentation.summary(status: .off, entries: [], noResponse: false), "GateGlance: profil yok")
        XCTAssertEqual(StatusPresentation.summary(status: TunnelStatus(state: .external), entries: list, noResponse: false), "GateGlance: başka bir VPN açık")
        // Birden çok profilde etkin profil yoksa ad verilmez.
        XCTAssertEqual(StatusPresentation.summary(status: .off, entries: entries(2), noResponse: false), "GateGlance: VPN kapalı")
    }
}

final class ProbeTests: XCTestCase {
    func testThreeConsecutiveFailuresNeeded() {
        var tracker = ProbeTracker()
        XCTAssertFalse(tracker.record(success: false))
        XCTAssertFalse(tracker.record(success: false))
        XCTAssertTrue(tracker.record(success: false))
        XCTAssertTrue(tracker.record(success: false))
        XCTAssertFalse(tracker.record(success: true))
        XCTAssertFalse(tracker.record(success: false))
        XCTAssertFalse(tracker.record(success: false))
        XCTAssertFalse(tracker.record(success: true), "başarı sayacı sıfırlar")
    }

    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Bool] = []
        func add(_ value: Bool) { lock.lock(); values.append(value); lock.unlock() }
        var all: [Bool] { lock.lock(); defer { lock.unlock() }; return values }
    }

    private final class Switch: @unchecked Sendable {
        private let lock = NSLock()
        private var up = true
        var isUp: Bool { get { lock.lock(); defer { lock.unlock() }; return up } set { lock.lock(); up = newValue; lock.unlock() } }
    }

    func testMonitorReportsAndClears() async {
        let recorder = Recorder()
        let reachable = Switch()
        let monitor = ProbeMonitor(interval: .milliseconds(5), probe: { _ in reachable.isUp }, onChange: { recorder.add($0) })
        await monitor.start(address: "10.0.0.1:443")
        try? await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(recorder.all, [], "yanıt veriyorken bildirim yok")

        reachable.isUp = false
        var deadline = Date().addingTimeInterval(5)
        while recorder.all != [true], Date() < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(recorder.all, [true])

        reachable.isUp = true
        deadline = Date().addingTimeInterval(5)
        while recorder.all != [true, false], Date() < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(recorder.all, [true, false])
        await monitor.stop()
    }

    func testStopClearsFlag() async {
        let recorder = Recorder()
        let monitor = ProbeMonitor(interval: .milliseconds(5), probe: { _ in false }, onChange: { recorder.add($0) })
        await monitor.start(address: "10.0.0.1:443")
        let deadline = Date().addingTimeInterval(5)
        while recorder.all != [true], Date() < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        await monitor.stop()
        XCTAssertEqual(recorder.all, [true, false])
    }
}

final class WireTests: XCTestCase {
    func testEveryServiceErrorRoundTrips() {
        let errors: [VPNServiceError] = [
            .notFound, .passwordMissing, .externalActive, .alreadyActive, .profileInUse,
            .authorizationRequired, .vaultUnavailable, .helperUnavailable, .notStuck,
            .processListUnavailable, .setupIncomplete,
            .invalid([.host: "Adres boş olamaz.", .password: "Şifre boş olamaz."]),
        ]
        for error in errors {
            let wire = WireError(error)
            XCTAssertEqual(wire.serviceError, error)
            let data = try? JSONEncoder().encode(wire)
            XCTAssertEqual(data.flatMap { try? JSONDecoder().decode(WireError.self, from: $0) }, wire)
        }
    }

    func testReplyEnvelope() throws {
        let ok = Reply(value: TunnelStatus.off)
        let data = try JSONEncoder().encode(ok)
        XCTAssertEqual(try Reply<TunnelStatus>.decode(data), .off)
        let failure = try JSONEncoder().encode(Reply<Empty>(error: WireError(.notFound)))
        XCTAssertThrowsError(try Reply<Empty>.decode(failure)) { XCTAssertEqual($0 as? VPNServiceError, .notFound) }
        XCTAssertThrowsError(try Reply<Empty>.decode(Data("{".utf8)))
    }

    /// Yanıtta giden tiplerin hiçbirinde şifre taşıyabilecek alan yoktur (yalnız `hasPassword` bayrağı).
    func testReplyTypesCarryNoPasswordField() throws {
        func keys(_ value: some Encodable) throws -> Set<String> {
            let data = try JSONEncoder().encode(value)
            var found = Set<String>()
            func walk(_ object: Any) {
                if let dictionary = object as? [String: Any] {
                    for (key, nested) in dictionary { found.insert(key); walk(nested) }
                } else if let array = object as? [Any] {
                    array.forEach(walk)
                }
            }
            walk(try JSONSerialization.jsonObject(with: data))
            return found
        }
        let entry = WireProfileEntry(ProfileEntry(profile: VPNProfile(name: "Ofis", host: "vpn.example.com", username: "deneme", trustedCerts: [String(repeating: "ab", count: 32)]), hasPassword: true))
        let status = TunnelStatus(state: .failed(.certificateChanged(old: ["a"], new: "b")), profileID: UUID(), closeStuck: true)
        let all = try keys(entry).union(keys(status)).union(keys(WireError(.invalid([.password: "x"]))))
            .union(keys(TunnelStatus(state: .on(since: Date()))))
        for key in all {
            let lowered = key.lowercased()
            if lowered == "haspassword" || lowered == "password" /* ProfileField adı alan hatasının anahtarıdır */ { continue }
            XCTAssertFalse(lowered.contains("pass") || lowered.contains("secret"), key)
        }
        XCTAssertTrue(try keys(entry).contains("hasPassword"))
        XCTAssertFalse(try keys(entry).contains("password"))
    }
}

final class FakeStuckScenarioTests: XCTestCase {
    func testStuckDisconnectNeedsForceClose() async throws {
        let profile = VPNProfile(name: "Ofis VPN", host: "vpn.example.com", username: "deneme")
        let service = FakeVPNService(scenario: .stuckDisconnect, timings: .zero, seed: [(profile, Secret("deneme"))])
        do {
            try await service.forceClose()
            XCTFail("kapalıyken zorla kapatma reddedilmeli")
        } catch { XCTAssertEqual(error as? VPNServiceError, .notStuck) }

        try await service.connect(id: profile.id)
        await service.settle()
        await service.disconnect()
        await service.settle()
        var status = await service.currentStatus()
        XCTAssertEqual(status, TunnelStatus(state: .disconnecting, profileID: profile.id, closeStuck: true))

        try await service.forceClose()
        status = await service.currentStatus()
        XCTAssertEqual(status, .off)
    }

    func testSecretFromDataAndBytes() {
        let secret = Secret(data: Data("abc".utf8))
        XCTAssertEqual(secret.revealed(), "abc")
        XCTAssertEqual(secret.byteCount, 3)
        XCTAssertEqual(secret.withUnsafeBytes { Array($0) }, Array("abc".utf8))
        XCTAssertTrue(Secret(data: Data()).isEmpty)
        XCTAssertEqual("\(secret)", "‹gizli›")
    }
}
