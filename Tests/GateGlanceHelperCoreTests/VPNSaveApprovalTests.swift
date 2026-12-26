import XCTest
@testable import GateGlanceCore
@testable import GateGlanceHelperCore

/// VPN profil kaydında onay yalnız sorulduğu andaki kayıt için geçerlidir (SSH sunucularındaki kuralın aynısı).
final class VPNSaveApprovalTests: XCTestCase {
    var fixture: SSHHelperFixture!
    var gate: RecordingGate { fixture.gate }
    var service: HelperService { fixture.service }
    let id = UUID()
    let form = Data(count: 32)

    override func setUpWithError() throws { fixture = try SSHHelperFixture() }
    override func tearDown() async throws { await fixture?.shutdown() }

    private func profile(host: String = "vpn.example.com") -> VPNProfile {
        var value = sampleProfile(id: id)
        value.host = host
        return value
    }

    private func seed() async throws {
        try await service.save(profile(), newPassword: Secret("kayitli-sifre"), authorization: nil)
        XCTAssertEqual(gate.timesAsked, 0, "yeni kayıt onay istememeli")
    }

    private func stored() async throws -> ProfileEntry? { try await service.profiles().first { $0.id == id } }

    private func refusal(_ body: @escaping @Sendable () async throws -> Void) async -> VPNServiceError? {
        do {
            try await body()
            return nil
        } catch {
            return error as? VPNServiceError
        }
    }

    /// `body` onay kapısında askıdayken `meanwhile` çalışır, sonra onay verilir. `body`nin hatasını döndürür.
    private func whileApprovalPending(
        _ body: @escaping @Sendable () async throws -> Void, meanwhile: () async throws -> Void
    ) async throws -> VPNServiceError? {
        gate.hold()
        let task = Task { await refusal(body) }
        let gate = self.gate
        let waiting = await eventually(timeout: 5) { gate.pending == 1 }
        XCTAssertTrue(waiting, "istek onay kapısında beklemeliydi")
        try await meanwhile()
        gate.release()
        return await task.value
    }

    func testApprovalDoesNotCoverRecordChangedWhileWaiting() async throws {
        try await seed()
        let service = self.service
        let approved = profile(host: "onaylanan.example.com")
        let form = self.form
        let error = try await whileApprovalPending({
            try await service.save(approved, newPassword: nil, authorization: form)
        }, meanwhile: {
            // Yeni şifreyle başka sunucuya geçmek onay istemez.
            try await service.save(self.profile(host: "arada.example.com"), newPassword: Secret("arada-sifre"), authorization: nil)
        })
        XCTAssertEqual(error, .authorizationRequired)
        let after = try await stored()
        XCTAssertEqual(after?.profile.host, "arada.example.com")
        XCTAssertEqual(gate.timesAsked, 1)
    }

    func testUnchangedRecordIsWrittenAfterApproval() async throws {
        try await seed()
        let service = self.service
        let approved = profile(host: "onaylanan.example.com")
        let form = self.form
        let error = try await whileApprovalPending({
            try await service.save(approved, newPassword: nil, authorization: form)
        }, meanwhile: {})
        XCTAssertNil(error)
        let after = try await stored()
        XCTAssertEqual(after?.profile.host, "onaylanan.example.com")
        XCTAssertEqual(after?.hasPassword, true)
    }

    func testDeletedWhileWaitingIsNotResurrected() async throws {
        try await seed()
        let service = self.service
        let approved = profile(host: "onaylanan.example.com")
        let form = self.form
        let id = self.id
        let error = try await whileApprovalPending({
            try await service.save(approved, newPassword: nil, authorization: form)
        }, meanwhile: {
            try await service.delete(id: id)
        })
        XCTAssertEqual(error, .notFound)
        let after = try await stored()
        XCTAssertNil(after)
    }

    /// Onay reddedilirse ya da hak tanımı eksikse kasa yazılmaz.
    func testRefusedApprovalWritesNothing() async throws {
        try await seed()
        let before = fixture.vaultBytes
        gate.set(false)
        let service = self.service
        let moved = profile(host: "baska.example.com")
        let form = self.form
        let denied = await refusal { try await service.save(moved, newPassword: nil, authorization: form) }
        XCTAssertEqual(denied, .authorizationRequired)
        gate.set(true)
        gate.setSetupMissing(true)
        let missing = await refusal { try await service.save(moved, newPassword: nil, authorization: form) }
        XCTAssertEqual(missing, .setupIncomplete)
        XCTAssertEqual(fixture.vaultBytes, before)
    }
}
