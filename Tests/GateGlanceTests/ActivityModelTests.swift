import GateGlanceCore
import GateGlanceSSH
import XCTest
@testable import GateGlance

/// Kayıt listesinin dosyayla ilişkisi ve panel kapanınca oturum ölçümünün durması.
@MainActor
final class ActivityModelTests: XCTestCase {
    private var directory: String!

    override func setUpWithError() throws {
        directory = NSTemporaryDirectory() + "ggam-" + UUID().uuidString.prefix(8)
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(atPath: directory)
    }

    private var path: String { directory + "/hareketler.json" }

    private func event(_ seconds: Double, _ kind: ActivityEvent.Kind = .vpnConnected) -> ActivityEvent {
        ActivityEvent(subject: UUID(), kind: kind, program: nil, date: Date(timeIntervalSince1970: 1_800_000_000 + seconds))
    }

    private func waitForFile(exists: Bool, timeout: TimeInterval = 3) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if FileManager.default.fileExists(atPath: path) == exists { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return FileManager.default.fileExists(atPath: path) == exists
    }

    func testRecordsAreWrittenAndReloaded() async throws {
        let model = ActivityModel(store: ActivityStore(path: path))
        await model.loadStored()
        model.record(event(1))
        model.record(event(2, .vpnDropped))
        let written = await waitForFile(exists: true)
        XCTAssertTrue(written)
        let reopened = ActivityModel(store: ActivityStore(path: path))
        // Yazma aktörde sıralı ilerler; son durum gelene kadar kısa bekle.
        var loaded = 0
        for _ in 0..<100 {
            await reopened.loadStored()
            loaded = reopened.events.count
            if loaded == 2 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(loaded, 2)
    }

    func testClearRemovesFileAndAFollowingRecordStartsAFreshList() async throws {
        let model = ActivityModel(store: ActivityStore(path: path))
        await model.loadStored()
        model.record(event(1))
        let written = await waitForFile(exists: true)
        XCTAssertTrue(written)
        model.clear()
        XCTAssertTrue(model.events.isEmpty)
        let removed = await waitForFile(exists: false)
        XCTAssertTrue(removed, "Temizle dosyayı siler")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(FileManager.default.fileExists(atPath: path), "bekleyen bir yazma kaydı geri getirmez")
        model.record(event(5, .vpnDisconnected))
        let again = await waitForFile(exists: true)
        XCTAssertTrue(again)
    }

    func testRecordsBeforeLoadDoNotOverwriteStoredOnes() async throws {
        let first = ActivityModel(store: ActivityStore(path: path))
        await first.loadStored()
        first.record(event(1))
        first.record(event(2, .vpnDropped))
        _ = await waitForFile(exists: true)
        try await Task.sleep(for: .milliseconds(100))

        let second = ActivityModel(store: ActivityStore(path: path))
        second.record(event(10, .vpnDisconnected))  // dosya okunmadan önce gelen kayıt
        await second.loadStored()
        XCTAssertEqual(second.events.count, 3, "eski kayıtlar ve yeni kayıt birlikte")
        try await Task.sleep(for: .milliseconds(200))
        let third = ActivityModel(store: ActivityStore(path: path))
        await third.loadStored()
        XCTAssertEqual(third.events.count, 3, "dosya da üçünü tutar")
    }

    func testNoStoreMeansMemoryOnly() async throws {
        let model = ActivityModel()
        model.record(event(1))
        model.clear()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        XCTAssertTrue(model.events.isEmpty)
    }

    // MARK: Oturum ölçümü

    func testUsageIsMeasuredWhilePanelIsOpenAndClearedWhenItCloses() async throws {
        let id = UUID()
        let server = SSHServer(alias: "sunucu1", host: "sunucu1.example.com", username: "deneme", mode: .passwordless)
        let fake = FakeSSHServerService(seed: [.init(server: server, password: Secret("deneme"))])
        let sessions = PreviewSSHSessionService()
        let ssh = SSHModel(servers: fake, sessions: sessions)
        await ssh.reload()
        let known = try XCTUnwrap(ssh.entries.first?.id)
        _ = id
        await sessions.setMeasuredUsage([known: ServerUsage(sessions: 2, programs: ["Claude"])])

        XCTAssertTrue(ssh.usage.isEmpty, "panel kapalıyken ölçüm yok")
        ssh.setPanelVisible(true)
        var measured = false
        for _ in 0..<100 where !measured {
            measured = ssh.usage[known]?.sessions == 2
            if !measured { try await Task.sleep(for: .milliseconds(20)) }
        }
        XCTAssertTrue(measured)
        ssh.setPanelVisible(false)
        XCTAssertTrue(ssh.usage.isEmpty, "panel kapanınca kullanım silinir")
        let calls = await sessions.usageCalls
        try await Task.sleep(for: .milliseconds(150))
        let later = await sessions.usageCalls
        XCTAssertEqual(calls, later, "panel kapalıyken ölçüm sürmez")
    }

    func testUsageOfUnknownServersIsDropped() async throws {
        let server = SSHServer(alias: "sunucu1", host: "sunucu1.example.com", username: "deneme", mode: .passwordless)
        let sessions = PreviewSSHSessionService()
        let ssh = SSHModel(servers: FakeSSHServerService(seed: [.init(server: server, password: Secret("deneme"))]), sessions: sessions)
        await ssh.reload()
        await sessions.setMeasuredUsage([UUID(): ServerUsage(sessions: 1, programs: [])])
        ssh.setPanelVisible(true)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(ssh.usage.isEmpty)
        ssh.setPanelVisible(false)
    }

    // MARK: VPN geçişleri

    func testVPNModelReportsOnlyRealOpenAndClose() async throws {
        let profile = VPNProfile(name: "VPN 1", host: "vpn1.example.com", username: "deneme")
        let model = VPNModel(service: FakeVPNService(scenario: .success, timings: .zero, seed: [(profile, Secret("deneme"))]))
        var seen: [(UUID, ActivityEvent.Kind)] = []
        model.onActivity = { seen.append(($0, $1)) }
        model.start()
        await model.reload()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(seen.isEmpty, "ilk durum olay değil")
        model.connect(profile.id)
        var opened = false
        for _ in 0..<100 where !opened {
            opened = model.status.state.isOn
            if !opened { try await Task.sleep(for: .milliseconds(20)) }
        }
        XCTAssertTrue(opened)
        model.disconnect()
        var closed = false
        for _ in 0..<100 where !closed {
            closed = model.status.state == .off
            if !closed { try await Task.sleep(for: .milliseconds(20)) }
        }
        XCTAssertTrue(closed)
        XCTAssertEqual(seen.map(\.1), [.vpnConnected, .vpnDisconnected])
        XCTAssertEqual(seen.map(\.0), [profile.id, profile.id])
    }
}
