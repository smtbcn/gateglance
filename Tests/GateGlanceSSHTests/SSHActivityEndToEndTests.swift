import Darwin
import Foundation
import XCTest
@testable import GateGlanceCore
@testable import GateGlanceSSH

/// Gerçek yerel `sshd` (127.0.0.1) ve gerçek gg-ssh ile: oturum sayısı, program adı, "girdi" ve "giriş engellendi" kayıtları.
/// Bütün ölçümler bilgi amaçlıdır; erişim kararları bu testlerde de değişmez.
final class SSHActivityEndToEndTests: XCTestCase {
    private var context: SSHTestContext!
    private var sessions: [Process] = []

    override func setUpWithError() throws {
        try TestSSHD.shared.require()
        context = try SSHTestContext()
    }

    override func tearDown() async throws {
        for session in sessions where session.isRunning { session.terminate() }
        sessions.removeAll()
        await context?.cleanup()
    }

    private func startPasswordless() async throws -> SSHServer {
        let server = context.service.add(context.passwordlessServer(), privateKey: TestSSHD.shared.userKey)
        try context.writeClientConfig()
        try await context.manager.start()
        return server
    }

    private func session() throws -> Process {
        let process = try context.backgroundSSH(["sunucu1", "sleep 30"])
        sessions.append(process)
        return process
    }

    /// Yöneticinin kayıt akışını toplar.
    private func collectEvents() async -> (box: LockedBox<[ActivityEvent]>, task: Task<Void, Never>) {
        let box = LockedBox<[ActivityEvent]>([])
        let stream = await context.manager.activityEvents()
        let task = Task { for await event in stream { box.update { $0.append(event) } } }
        return (box, task)
    }

    private func sessionCount(_ id: UUID) async -> Int? {
        await context.manager.usage()[id]?.sessions ?? nil
    }

    func testTwoConcurrentSessionsAreCountedAndDropToZero() async throws {
        let server = try await startPasswordless()
        await context.manager.setProgramResolver { _ in "Deneme" }
        let first = try session()
        let counted1 = await eventually { await self.sessionCount(server.id) == 1 }
        XCTAssertTrue(counted1)
        let second = try session()
        let counted2 = await eventually { await self.sessionCount(server.id) == 2 }
        XCTAssertTrue(counted2)
        // Sayı artınca ad çözümü birkaç on ms sonra gelir; o ana kadar eksik oturum "Bilinmeyen program" sayılır.
        let named = await eventually { await self.context.manager.usage()[server.id]?.programs == ["Deneme"] }
        XCTAssertTrue(named, "aynı programın iki oturumu tek ad")

        first.terminate()
        let one = await eventually { await self.sessionCount(server.id) == 1 }
        XCTAssertTrue(one)
        second.terminate()
        let zero = await eventually { await self.sessionCount(server.id) == 0 }
        XCTAssertTrue(zero)
        let after = await context.manager.usage()[server.id]
        XCTAssertEqual(after?.programs, [], "kapanan oturumların programı kalmaz")
    }

    func testEntryEventExactlyOncePerSessionAndNameComesFromResolver() async throws {
        let server = try await startPasswordless()
        await context.manager.setProgramResolver { _ in "Deneme" }
        let (events, collector) = await collectEvents()
        defer { collector.cancel() }
        _ = try session()
        let seen = await eventually { events.value.count >= 1 }
        XCTAssertTrue(seen)
        try await Task.sleep(for: .milliseconds(1500))
        let entered = events.value
        XCTAssertEqual(entered.count, 1)
        XCTAssertEqual(entered.first?.kind, .serverEntered)
        XCTAssertEqual(entered.first?.subject, server.id)
        XCTAssertEqual(entered.first?.program, "Deneme")
        // Sayım ve izleme tekrar sorgulansa da kayıt çoğalmaz.
        _ = await context.manager.usage()
        _ = await context.manager.usage()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(events.value.count, 1)
    }

    func testDefaultResolverGivesShortNameWithoutPath() async throws {
        _ = try await startPasswordless()
        let (events, collector) = await collectEvents()
        defer { collector.cancel() }
        _ = try session()
        let seen = await eventually { events.value.count >= 1 }
        XCTAssertTrue(seen)
        // Gerçek çözücü: test sürecinin atalarına göre bir ad ya da nil; hiçbir zaman yol ya da uzun metin değil.
        if let program = events.value.first?.program {
            XCTAssertFalse(program.contains("/"), program)
            XCTAssertLessThanOrEqual(program.count, ProgramNamer.maxNameLength)
        }
    }

    func testConfigOnlySSHProducesNeitherEventNorCount() async throws {
        let server = try await startPasswordless()
        await context.manager.setProgramResolver { _ in "Deneme" }
        let (events, collector) = await collectEvents()
        defer { collector.cancel() }
        _ = try session()
        let counted = await eventually { await self.sessionCount(server.id) == 1 }
        XCTAssertTrue(counted)
        let entered = await eventually { events.value.count == 1 }
        XCTAssertTrue(entered)
        let before = events.value.count
        // `ssh -G` yapılandırmayı yazdırır, bağlanmaz; ayar dosyası yine istenir (hazirla çalışır).
        let printed = context.ssh(["-G", "sunucu1"], timeout: 8)
        XCTAssertEqual(printed.status, 0, printed.output)
        try await Task.sleep(for: .milliseconds(1500))
        XCTAssertEqual(events.value.count, before, "ssh -G kayıt üretmez")
        let count = await sessionCount(server.id)
        XCTAssertEqual(count, 1, "ssh -G oturum sayılmaz")
    }

    func testBlockedEventOnceWithMessageAndExitCodeUnchanged() async throws {
        var server = context.passwordlessServer()
        server.accessEnabled = false
        let saved = context.service.add(server, privateKey: TestSSHD.shared.userKey)
        try context.writeClientConfig()
        try await context.manager.start()
        await context.manager.setProgramResolver { _ in "Deneme" }
        let (events, collector) = await collectEvents()
        defer { collector.cancel() }
        let start = Date()
        let result = context.ssh(["sunucu1", "echo girdi"], timeout: 8)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        XCTAssertEqual(result.status, 255)
        XCTAssertTrue(result.output.contains("GateGlance: 'sunucu1' için erişim kapalı. Uygulamadan açabilirsiniz."), result.output)
        XCTAssertFalse(result.output.contains("girdi"))
        let seen = await eventually { events.value.count >= 1 }
        XCTAssertTrue(seen)
        try await Task.sleep(for: .milliseconds(500))
        let blocked = events.value
        XCTAssertEqual(blocked.count, 1)
        XCTAssertEqual(blocked.first?.kind, .serverBlocked)
        XCTAssertEqual(blocked.first?.subject, saved.id)
        XCTAssertEqual(blocked.first?.program, "Deneme")
        let state = await context.manager.currentState(for: saved.id)
        XCTAssertEqual(state, .closed, "engellendi isteği hiçbir durumu değiştirmez")
    }

    func testBlockedNoticeForUnknownAliasAndAppAbsentChangeNothing() async throws {
        _ = try await startPasswordless()
        let (events, collector) = await collectEvents()
        defer { collector.cancel() }
        let environment = ["PATH": "/usr/bin:/bin", "GG_SSH_DIR": context.base.path]
        // Kayıtlı olmayan ad: ileti ve çıkış kodu aynı, kayıt yok.
        let unknown = runGGSSH(["kapali", "yoksunucu", "erisim"], environment: environment)
        XCTAssertEqual(unknown.status, 1)
        XCTAssertTrue(unknown.stderr.contains("GateGlance: 'yoksunucu' için erişim kapalı."), unknown.stderr)
        // Uygulama yok: sessizce vazgeçilir, gecikme küçük.
        let empty = try makeShortTempDirectory("ggb")
        defer { try? FileManager.default.removeItem(at: empty) }
        let absent = runGGSSH(["kapali", "sunucu1", "erisim"], environment: ["PATH": "/usr/bin:/bin", "GG_SSH_DIR": empty.path])
        XCTAssertEqual(absent.status, 1)
        XCTAssertTrue(absent.stderr.contains("GateGlance: 'sunucu1' için erişim kapalı."), absent.stderr)
        XCTAssertLessThan(absent.seconds, 0.5)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(events.value.count, 0)
    }

    func testSlowOrFailingNameResolutionNeverDelaysLogin() async throws {
        let server = try await startPasswordless()
        // Ana bağlantı önceden açık: ölçülen süre yalnız hazirla + ssh.
        let opened = await context.manager.open(id: server.id)
        XCTAssertEqual(opened, .open)
        await context.manager.setProgramResolver { _ in
            try? await Task.sleep(for: .seconds(3))
            return "Yavaş"
        }
        let start = Date()
        let result = context.ssh(["-o", "BatchMode=yes", "sunucu1", "echo tamam"], timeout: 8)
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(result.status, 0, result.output)
        XCTAssertTrue(result.output.contains("tamam"))
        XCTAssertLessThan(elapsed, 2.5, "3 sn süren ad çözümü girişi geciktirmemeli")

        // Çözücü hiç ad bulamasa da giriş sürer; kayıt adsız düşer.
        await context.manager.setProgramResolver { _ in nil }
        let (events, collector) = await collectEvents()
        defer { collector.cancel() }
        _ = try session()
        let seen = await eventually { events.value.count >= 1 }
        XCTAssertTrue(seen)
        XCTAssertNil(events.value.first?.program)
        let usage = await eventually { await self.context.manager.usage()[server.id]?.programs == [ServerUsage.unknownProgram] }
        XCTAssertTrue(usage, "adı bilinmeyen oturum 'Bilinmeyen program' sayılır")
    }

    func testPromptModeServerHasNoCountAndNoEntryEvent() async throws {
        var server = context.passwordlessServer()
        server.mode = .prompt
        let saved = context.service.add(server)
        try context.writeClientConfig()
        try await context.manager.start()
        let (events, collector) = await collectEvents()
        defer { collector.cancel() }
        let result = context.ssh(["-o", "BatchMode=yes", "sunucu1", "true"], timeout: 8)
        XCTAssertNotEqual(result.status, 0)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(events.value.isEmpty, "Şifreli sunucuda yerelden kanıtlanamaz: kayıt yok")
        let usage = await context.manager.usage()
        XCTAssertNil(usage[saved.id], "Şifreli sunucuda oturum sayısı yok")
    }
}
