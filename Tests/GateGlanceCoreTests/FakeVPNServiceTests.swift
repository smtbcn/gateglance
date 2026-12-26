import XCTest
@testable import GateGlanceCore

final class FakeVPNServiceTests: XCTestCase {
    private func sampleProfile(_ name: String = "Ofis VPN", isDefault: Bool = false, certs: [String] = []) -> VPNProfile {
        VPNProfile(name: name, host: "vpn.example.com", port: 443, username: "deneme", trustedCerts: certs, isDefault: isDefault)
    }

    private func service(_ scenario: FakeScenario, certs: [String] = []) -> (FakeVPNService, VPNProfile) {
        let profile = sampleProfile(isDefault: true, certs: certs)
        return (FakeVPNService(scenario: scenario, timings: .zero, seed: [(profile, Secret("deneme"))]), profile)
    }

    private func states(_ stream: AsyncStream<TunnelStatus>, count: Int) async -> [TunnelStatus] {
        var iterator = stream.makeAsyncIterator()
        var result: [TunnelStatus] = []
        while result.count < count, let next = await iterator.next() { result.append(next) }
        return result
    }

    func testSuccessScenario() async throws {
        let (service, profile) = service(.success)
        let stream = await service.statusUpdates()
        try await service.connect(id: profile.id)
        await service.settle()
        let seen = await states(stream, count: 3)
        XCTAssertEqual(seen[0], .off)
        XCTAssertEqual(seen[1], TunnelStatus(state: .connecting, profileID: profile.id))
        guard case .on = seen[2].state else { return XCTFail("\(seen)") }
        XCTAssertEqual(seen[2].profileID, profile.id)

        await service.disconnect()
        await service.settle()
        let finalStatus = await service.currentStatus()
        XCTAssertEqual(finalStatus, .off)
    }

    func testWrongPasswordScenario() async throws {
        let (service, profile) = service(.wrongPassword)
        try await service.connect(id: profile.id)
        await service.settle()
        let status = await service.currentStatus()
        XCTAssertEqual(status, TunnelStatus(state: .failed(.wrongPassword), profileID: profile.id))
    }

    func testCertificateChangedScenarioThenTrust() async throws {
        let old = String(repeating: "0f", count: 32)
        let (service, profile) = service(.certificateChanged, certs: [old])
        try await service.connect(id: profile.id)
        await service.settle()
        var status = await service.currentStatus()
        XCTAssertEqual(status.state, .failed(.certificateChanged(old: [old], new: FakeVPNService.changedCertificate)))

        // Kullanıcı yeni parmak izine güvenir (profil kaydı), sonra yeniden bağlanır.
        var trusted = profile
        trusted.trustedCerts = [FakeVPNService.changedCertificate]
        try await service.save(trusted, newPassword: nil)
        try await service.connect(id: profile.id)
        await service.settle()
        status = await service.currentStatus()
        guard case .on = status.state else { return XCTFail("\(status)") }
    }

    func testDropsAfterScenario() async throws {
        let (service, profile) = service(.dropsAfter)
        let stream = await service.statusUpdates()
        try await service.connect(id: profile.id)
        await service.settle()
        let seen = await states(stream, count: 4)
        XCTAssertEqual(seen.map { label($0.state) }, ["off", "connecting", "on", "dropped"])
        // Kendiliğinden yeniden bağlanmaz.
        let status = await service.currentStatus()
        XCTAssertEqual(status.state, .dropped)
    }

    func testSlowDisconnectPassesThroughDisconnecting() async throws {
        let (service, profile) = service(.slowDisconnect)
        try await service.connect(id: profile.id)
        await service.settle()
        let stream = await service.statusUpdates()
        await service.disconnect()
        let immediate = await service.currentStatus()
        XCTAssertEqual(immediate.state, .disconnecting)
        await service.settle()
        let seen = await states(stream, count: 3)
        XCTAssertEqual(seen.map { label($0.state) }, ["on", "disconnecting", "off"])
    }

    func testDisconnectWhileConnectingEndsOffWithoutError() async throws {
        let profile = sampleProfile(isDefault: true)
        let service = FakeVPNService(scenario: .success, timings: FakeTimings(step: .seconds(30), drop: .zero, disconnect: .zero, slowDisconnect: .zero), seed: [(profile, Secret("deneme"))])
        try await service.connect(id: profile.id)
        await service.disconnect()
        await service.settle()
        let status = await service.currentStatus()
        XCTAssertEqual(status, .off)
    }

    func testExternalScenarioRejectsConnect() async throws {
        let (service, profile) = service(.external)
        let initial = await service.currentStatus()
        XCTAssertEqual(initial.state, .external)
        do {
            try await service.connect(id: profile.id)
            XCTFail("reddedilmeliydi")
        } catch {
            XCTAssertEqual(error as? VPNServiceError, .externalActive)
        }
        let after = await service.currentStatus()
        XCTAssertEqual(after.state, .external)
        await service.simulateExternalGone()
        try await service.connect(id: profile.id)
        await service.settle()
        let finalStatus = await service.currentStatus()
        XCTAssertTrue(finalStatus.state.isOn)
    }

    func testSecondConnectWhileActiveIsRejected() async throws {
        let (service, profile) = service(.success)
        try await service.connect(id: profile.id)
        await service.settle()
        do {
            try await service.connect(id: profile.id)
            XCTFail("reddedilmeliydi")
        } catch {
            XCTAssertEqual(error as? VPNServiceError, .alreadyActive)
        }
    }

    // MARK: Kayıt

    func testSaveRequiresPasswordForNewProfileAndValidates() async throws {
        let service = FakeVPNService(scenario: .success, timings: .zero)
        let profile = sampleProfile()
        do {
            try await service.save(profile, newPassword: nil)
            XCTFail("şifresiz yeni profil kaydedilmemeliydi")
        } catch let error as VPNServiceError {
            guard case .invalid(let errors) = error else { return XCTFail() }
            XCTAssertNotNil(errors[.password])
        }
        var bad = profile
        bad.host = "-o ProxyCommand=id"
        do {
            try await service.save(bad, newPassword: Secret("deneme"))
            XCTFail("zararlı adres kaydedilmemeliydi")
        } catch let error as VPNServiceError {
            guard case .invalid(let errors) = error else { return XCTFail() }
            XCTAssertNotNil(errors[.host])
        }
        do {
            try await service.save(profile, newPassword: Secret("a\nb"))
            XCTFail("satır sonlu şifre kaydedilmemeliydi")
        } catch let error as VPNServiceError {
            guard case .invalid(let errors) = error else { return XCTFail() }
            XCTAssertNotNil(errors[.password])
        }
        let none = await service.profiles()
        XCTAssertTrue(none.isEmpty)

        try await service.save(profile, newPassword: Secret("deneme"))
        let entries = await service.profiles()
        XCTAssertEqual(entries.count, 1)
        XCTAssertTrue(entries[0].hasPassword)
        XCTAssertTrue(entries[0].profile.isDefault, "ilk profil varsayılan olur")
    }

    func testEditingKeepsStoredPassword() async throws {
        let (service, profile) = service(.success)
        var edited = profile
        edited.name = "Yeni ad"
        try await service.save(edited, newPassword: nil)
        let entries = await service.profiles()
        XCTAssertEqual(entries[0].profile.name, "Yeni ad")
        XCTAssertTrue(entries[0].hasPassword)
    }

    func testDefaultHandling() async throws {
        let service = FakeVPNService(scenario: .success, timings: .zero)
        let first = sampleProfile("Ofis VPN")
        let second = sampleProfile("Yedek VPN")
        try await service.save(first, newPassword: Secret("deneme"))
        try await service.save(second, newPassword: Secret("deneme"))
        var entries = await service.profiles()
        XCTAssertEqual(entries.filter { $0.profile.isDefault }.map(\.id), [first.id])

        try await service.setDefault(id: second.id)
        entries = await service.profiles()
        XCTAssertEqual(entries.filter { $0.profile.isDefault }.map(\.id), [second.id])

        try await service.delete(id: second.id)
        entries = await service.profiles()
        XCTAssertEqual(entries.map(\.id), [first.id])
        XCTAssertTrue(entries[0].profile.isDefault, "silinen varsayılanın yerine biri seçilir")

        do {
            try await service.delete(id: UUID())
            XCTFail()
        } catch {
            XCTAssertEqual(error as? VPNServiceError, .notFound)
        }
    }

    func testActiveProfileCannotBeDeleted() async throws {
        let (service, profile) = service(.success)
        try await service.connect(id: profile.id)
        await service.settle()
        do {
            try await service.delete(id: profile.id)
            XCTFail()
        } catch {
            XCTAssertEqual(error as? VPNServiceError, .profileInUse)
        }
    }

    func testProfileWithoutStoredPasswordCannotConnect() async throws {
        let profile = sampleProfile(isDefault: true)
        let service = FakeVPNService(scenario: .success, timings: .zero, seed: [(profile, nil)])
        let entries = await service.profiles()
        XCTAssertFalse(entries[0].hasPassword)
        do {
            try await service.connect(id: profile.id)
            XCTFail()
        } catch {
            XCTAssertEqual(error as? VPNServiceError, .passwordMissing)
        }
    }

    func testServiceIsMarkedSimulated() {
        XCTAssertTrue(FakeVPNService(timings: .zero).isSimulated)
    }

    private func label(_ state: TunnelState) -> String {
        switch state {
        case .off: return "off"
        case .connecting: return "connecting"
        case .on: return "on"
        case .disconnecting: return "disconnecting"
        case .dropped: return "dropped"
        case .failed: return "failed"
        case .external: return "external"
        }
    }
}
