import Darwin
import XCTest
@testable import GateGlanceCore
@testable import GateGlanceHelperCore

/// Çalışırken kimliği bozulabilen denetçi (pid yeniden kullanımı taklidi).
private final class SwitchableInspector: ProcessInspector, @unchecked Sendable {
    private let lock = NSLock()
    private var skewed = false
    func skew() { lock.lock(); skewed = true; lock.unlock() }

    func identity(of pid: Int32) throws -> ProcessIdentity? {
        guard var real = try SystemProcessInspector().identity(of: pid) else { return nil }
        lock.lock()
        if skewed { real.startSeconds += 1000 }
        lock.unlock()
        return real
    }
}

/// Gerçek (sahte) süreçlerle tünel denetleyicisi: root'suz, ağsız, gerçek openfortivpn kullanmadan.
final class TunnelControllerTests: XCTestCase {
    var root: TestRoot!
    var source: StubSource!
    var scanner: StubScanner!
    var controller: TunnelController!
    var extraControllers: [TunnelController] = []
    var id = UUID()
    var profile: VPNProfile!
    let password = "tunnel-gizli-7421"
    var observedPIDs: [Int32] = []

    override func setUpWithError() throws {
        root = try TestRoot()
        source = StubSource()
        scanner = StubScanner()
        profile = sampleProfile(id: id, certs: [String(repeating: "0f", count: 32)])
        source.add(profile, password: password)
        try root.setScenario("success", password: password)
        controller = makeController()
    }

    override func tearDown() async throws {
        await controller?.shutdown()
        for extra in extraControllers { await extra.shutdown() }
        let left = root?.cleanup() ?? []
        XCTAssertEqual(left, [], "test bittiğinde kalan süreç olmamalı")
        for pid in observedPIDs { XCTAssertTrue(TestProcesses.isGone(pid), "pid \(pid) hâlâ var (zombi ya da canlı)") }
    }

    func makeController(timings: TunnelTimings = .fast, inspector: ProcessInspector = SystemProcessInspector()) -> TunnelController {
        TunnelController(paths: root.paths, source: source, scanner: scanner, inspector: inspector, timings: timings)
    }

    private func connectAndWaitOn() async throws {
        try await controller.connect(id: id)
        await trackPID()
        let up = await waitForStatus(controller) { $0.state.isOn }
        XCTAssertTrue(up, "tünel açık olmalı")
    }

    private func trackPID() async {
        if let pid = await controller.trackedProcessID() { observedPIDs.append(pid) }
    }

    private func waitOff() async {
        let off = await waitForStatus(controller) { $0 == .off }
        let now = await controller.status()
        XCTAssertTrue(off, "durum kapalı olmalı: \(now)")
    }

    // MARK: Başlatma hijyeni

    func testSuccessFlowAndSpawnHygiene() async throws {
        try await connectAndWaitOn()
        let status = await controller.status()
        XCTAssertEqual(status.profileID, id)

        let observed = try XCTUnwrap(root.observed())
        let argv = try XCTUnwrap(observed["argv"] as? [String])
        XCTAssertEqual(argv.count, 3)
        XCTAssertEqual(argv[0], root.paths.openfortivpn)
        XCTAssertEqual(argv[1], "-c")
        XCTAssertEqual(argv[2], root.paths.runDir.appendingPathComponent("\(id.uuidString).conf").path)
        XCTAssertFalse(argv.contains("-v"))

        let expectedEnv: [String: String] = [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C", "OPENSSL_CONF": "/dev/null",
            "OPENSSL_MODULES": root.paths.opensslModules, "OPENSSL_ENGINES": root.paths.opensslModules,
            "SSL_CERT_FILE": root.paths.caFile,
            // Kullanıcının yazabildiği derleme klasörü (/opt/homebrew/etc/openssl@3/certs) yerine root'a ait boş klasör.
            "SSL_CERT_DIR": root.paths.certDir,
        ]
        // Sürecin başlangıçtaki ortamı (çekirdekten): tam olarak bu yedi değişken, çağıranın hiçbir şeyi yok.
        let livePID = Int32(try XCTUnwrap(observed["pid"] as? Int))
        let live = try XCTUnwrap(TestProcesses.argumentsAndEnvironment(of: livePID))
        XCTAssertEqual(Set(live.env), Set(expectedEnv.map { "\($0.key)=\($0.value)" }))
        // Süreç kendi içinde yalnız macOS'un eklediği __CF_USER_TEXT_ENCODING'i ekleyebilir.
        var seen = try XCTUnwrap(observed["env"] as? [String: String])
        seen["__CF_USER_TEXT_ENCODING"] = nil
        XCTAssertEqual(seen, expectedEnv)
        XCTAssertEqual(observed["cwd"] as? String, "/")
        XCTAssertEqual(observed["pid"] as? Int, observed["sid"] as? Int, "yeni oturumun lideri olmalı (SETSID)")
        XCTAssertEqual(observed["openDescriptors"] as? [Int], [], "0, 1, 2 dışında açık tanıtıcı kalmamalı")
        XCTAssertEqual(observed["stdinIsPipe"] as? Bool, true)
        XCTAssertEqual(observed["sigpipeIgnored"] as? Bool, false, "çağıranın yok saydığı sinyaller çocuğa geçmemeli")
        XCTAssertEqual(observed["confText"] as? String, try ConfigWriter.render(profile, caFile: root.paths.caFile))
        XCTAssertTrue((observed["confText"] as? String ?? "").contains("ca-file = \(root.paths.caFile)\n"))

        // Ayar dosyası okununca silinir.
        let gone = await eventually { !FileManager.default.fileExists(atPath: argv[2]) }
        XCTAssertTrue(gone, "ayar dosyası silinmeli")

        // Günlük ve pid dosyası 0600.
        var info = stat()
        XCTAssertEqual(stat(root.paths.logFile.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)
        XCTAssertEqual(stat(root.paths.pidFile.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)
        let record = try JSONDecoder().decode(PidRecord.self, from: Data(contentsOf: root.paths.pidFile))
        XCTAssertEqual(Int(record.identity.pid), observed["pid"] as? Int)
        XCTAssertEqual(record.profileID, id)

        await controller.disconnect()
        let disconnecting = await controller.status()
        XCTAssertTrue(disconnecting.state == .disconnecting || disconnecting == .off)
        await waitOff()
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.paths.pidFile.path))
        XCTAssertTrue(TestProcesses.isGone(Int32(observed["pid"] as! Int)), "süreç toplanmış olmalı (zombi yok)")

        // Günlük her bağlantıda sıfırlanır.
        try await connectAndWaitOn()
        let log = try String(contentsOf: root.paths.logFile, encoding: .utf8)
        XCTAssertEqual(log.components(separatedBy: "Tunnel is up and running").count - 1, 1)
        await controller.disconnect()
        await waitOff()
    }

    func testConfIsRemovedByTimerEvenWithoutLogOutput() async throws {
        try root.setScenario("silent")
        await controller.shutdown()
        controller = makeController(timings: TunnelTimings(logPoll: .milliseconds(10), monitor: .milliseconds(50), closeGrace: .seconds(5), confGrace: .milliseconds(300)))
        try await controller.connect(id: id)
        await trackPID()
        let conf = root.paths.runDir.appendingPathComponent("\(id.uuidString).conf").path
        XCTAssertTrue(FileManager.default.fileExists(atPath: conf), "çıktı yokken süre dolana kadar durur")
        let removed = await eventually { !FileManager.default.fileExists(atPath: conf) }
        XCTAssertTrue(removed)
        let observed = try XCTUnwrap(root.observed())
        XCTAssertNotNil(observed["confText"] as? String, "süreç dosyayı başlarken okuyabildi")
        await controller.disconnect()
        await waitOff()
    }

    // MARK: Hata senaryoları

    func testWrongPasswordFailsOnceAndDoesNotRetry() async throws {
        try root.setScenario("success", password: "baska-bir-sifre")
        try await controller.connect(id: id)
        await trackPID()
        let failed = await waitForStatus(controller) { $0.state == .failed(.wrongPassword) }
        XCTAssertTrue(failed)
        let pid = try XCTUnwrap(root.observed()?["pid"] as? Int)

        // Birkaç izleme turu boyunca yeni süreç açılmaz.
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(root.observed()?["pid"] as? Int, pid)
        XCTAssertTrue(root.livePIDs().isEmpty)
        let status = await controller.status()
        XCTAssertEqual(status.state, .failed(.wrongPassword))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.paths.pidFile.path))

        // Uyarı kapatılır.
        await controller.disconnect()
        let off = await controller.status()
        XCTAssertEqual(off, .off)
    }

    func testOTPPromptWithoutNewlineIsDetected() async throws {
        try root.setScenario("otp")
        try await controller.connect(id: id)
        await trackPID()
        let failed = await waitForStatus(controller) { $0.state == .failed(.otpRequired) }
        let note = await controller.status()
        XCTAssertTrue(failed, "\(note)")
    }

    func testCertificateChange() async throws {
        try root.setScenario("certificate")
        try await controller.connect(id: id)
        await trackPID()
        let digest = String(repeating: "ab12", count: 16)
        let failed = await waitForStatus(controller) {
            $0.state == .failed(.certificateChanged(old: self.profile.trustedCerts, new: digest))
        }
        let note = await controller.status()
        XCTAssertTrue(failed, "\(note)")
    }

    func testUnreachable() async throws {
        try root.setScenario("unreachable")
        try await controller.connect(id: id)
        await trackPID()
        let failed = await waitForStatus(controller) { $0.state == .failed(.unreachable) }
        XCTAssertTrue(failed)
    }

    func testProcessExitingBeforeReadingStdinDoesNotCrashHelper() async throws {
        try root.setScenario("exitImmediately")
        for _ in 0..<5 {
            try await controller.connect(id: id)
            if let pid = await controller.trackedProcessID() { observedPIDs.append(pid) }
            let failed = await waitForStatus(controller) { if case .failed = $0.state { return true } else { return false } }
            XCTAssertTrue(failed)
            await controller.disconnect()
        }
        XCTAssertTrue(root.livePIDs().isEmpty)
    }

    func testPasswordPipeWriteToClosedReaderDoesNotRaiseSIGPIPE() {
        var fds: [Int32] = [0, 0]
        XCTAssertEqual(pipe(&fds), 0)
        close(fds[0])
        // Varsayılan SIGPIPE davranışı süreci öldürür; yardımcı bunu yaşamamalı.
        let previous = signal(SIGPIPE, SIG_DFL)
        defer { signal(SIGPIPE, previous) }
        let ok = ProcessSpawner.writePasswordAndClose(Secret("x"), to: fds[1])
        XCTAssertFalse(ok)
    }

    func testDropMarksDroppedAndNeverReconnects() async throws {
        try root.setScenario("drop", password: password, dropAfterMs: 100)
        try await connectAndWaitOn()
        let pid = try XCTUnwrap(root.observed()?["pid"] as? Int)
        let dropped = await waitForStatus(controller) { $0.state == .dropped }
        XCTAssertTrue(dropped)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(root.observed()?["pid"] as? Int, pid, "kendiliğinden yeniden bağlanmamalı")
        let status = await controller.status()
        XCTAssertEqual(status.state, .dropped)
        await controller.disconnect()
        await waitOff()
    }

    // MARK: Kapatma

    func testSlowCloseFlagsStuckThenClears() async throws {
        try root.setScenario("success", password: password, closeDelayMs: 1200)
        try await connectAndWaitOn()
        await controller.disconnect()
        var status = await controller.status()
        XCTAssertEqual(status.state, .disconnecting)
        XCTAssertFalse(status.closeStuck)
        let stuck = await waitForStatus(controller) { $0.state == .disconnecting && $0.closeStuck }
        XCTAssertTrue(stuck, "10 sn yerine enjekte edilen kısa sürede bayrak gelmeli")
        await waitOff()
        status = await controller.status()
        XCTAssertFalse(status.closeStuck)
    }

    func testNeverClosingProcessNeedsExplicitForceClose() async throws {
        try root.setScenario("success", password: password, ignoreTerm: true)
        try await connectAndWaitOn()
        let pid = Int32(try XCTUnwrap(root.observed()?["pid"] as? Int))

        // Kapalı değilken ve süre dolmadan zorla kapatma reddedilir.
        do {
            try await controller.forceClose()
            XCTFail("bağlantı açıkken zorla kapatma reddedilmeli")
        } catch { XCTAssertEqual(error as? VPNServiceError, .notStuck) }

        await controller.disconnect()
        do {
            try await controller.forceClose()
            XCTFail("süre dolmadan zorla kapatma reddedilmeli")
        } catch { XCTAssertEqual(error as? VPNServiceError, .notStuck) }
        let stuck = await waitForStatus(controller) { $0.closeStuck }
        XCTAssertTrue(stuck)
        // Yeni kapatma isteği sonsuza dek bekleyen süreci öldürmez: SIGKILL yalnız zorlaKapat ile.
        await controller.disconnect()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(TestProcesses.isAlive(pid))

        try await controller.forceClose()
        await waitOff()
        XCTAssertTrue(TestProcesses.isGone(pid))
    }

    func testCancelWhileConnectingIsNotAnError() async throws {
        try root.setScenario("hangConnecting", password: password)
        try await controller.connect(id: id)
        await trackPID()
        let logged = await eventually {
            ((try? String(contentsOf: self.root.paths.logFile, encoding: .utf8)) ?? "").contains("Connected to gateway")
        }
        XCTAssertTrue(logged)
        await controller.disconnect()
        await waitOff()
        let status = await controller.status()
        XCTAssertEqual(status, .off)
    }

    func testDisconnectImmediatelyAfterConnect() async throws {
        for _ in 0..<5 {
            try await controller.connect(id: id)
            if let pid = await controller.trackedProcessID() { observedPIDs.append(pid) }
            await controller.disconnect()
            await waitOff()
        }
        XCTAssertTrue(root.livePIDs().isEmpty)
    }

    // MARK: Yarışlar

    func testConcurrentConnectsStartOneProcess() async throws {
        try root.setScenario("hangConnecting", password: password)
        var outcomes: [String] = []
        await withTaskGroup(of: String.self) { group in
            for _ in 0..<6 {
                group.addTask {
                    do {
                        try await self.controller.connect(id: self.id)
                        return "ok"
                    } catch {
                        return "\(error)"
                    }
                }
            }
            for await outcome in group { outcomes.append(outcome) }
        }
        XCTAssertEqual(outcomes.filter { $0 == "ok" }.count, 1, "\(outcomes)")
        XCTAssertEqual(outcomes.filter { $0 == "alreadyActive" }.count, 5, "\(outcomes)")
        if let pid = await controller.trackedProcessID() { observedPIDs.append(pid) }
        await controller.disconnect()
        await waitOff()
        XCTAssertTrue(root.livePIDs().isEmpty)
    }

    func testRapidConnectDisconnectStorm() async throws {
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<40 {
                group.addTask {
                    if index % 2 == 0 {
                        _ = try? await self.controller.connect(id: self.id)
                    } else {
                        await self.controller.disconnect()
                    }
                }
            }
        }
        // Son durum ne olursa olsun tek tutarlı duruma oturmalı ve kapatılabilmelidir.
        for _ in 0..<5 {
            if let pid = await controller.trackedProcessID() { observedPIDs.append(pid) }
            await controller.disconnect()
            let off = await waitForStatus(controller, timeout: 8) { $0 == .off }
            if off { break }
        }
        let status = await controller.status()
        XCTAssertEqual(status, .off)
        XCTAssertTrue(root.livePIDs().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.paths.pidFile.path))
    }

    // MARK: Dışarıdan açık VPN

    func testExternalProcessBlocksStartAndNothingIsSpawned() async throws {
        scanner.set([4_000_001])
        do {
            try await controller.connect(id: id)
            XCTFail("dışarıdan açık VPN varken başlatılmamalı")
        } catch { XCTAssertEqual(error as? VPNServiceError, .externalActive) }
        let status = await controller.status()
        XCTAssertEqual(status.state, .external)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.observedURL.path), "hiçbir süreç başlatılmamalı")
        // Dışarıdan açıkken kapatma isteği de dokunmaz.
        await controller.disconnect()
        let still = await controller.status()
        XCTAssertEqual(still.state, .external)

        scanner.set([])
        await controller.refresh()
        let off = await controller.status()
        XCTAssertEqual(off, .off)
        try await connectAndWaitOn()
        await controller.disconnect()
        await waitOff()
    }

    func testMonitorNoticesExternalAppearingAndLeaving() async throws {
        await controller.start()
        scanner.set([4_000_002])
        let seen = await waitForStatus(controller) { $0.state == .external }
        XCTAssertTrue(seen)
        scanner.set([])
        let gone = await waitForStatus(controller) { $0 == .off }
        XCTAssertTrue(gone)
    }

    /// Kendi tüneli açıkken sonradan açılan dış openfortivpn: durum açık kalır, uyarı işareti yanar; dış süreç kapanınca
    /// işaret kalkar. Liste alınamazsa işaret uydurulmaz, olduğu gibi kalır.
    func testExternalAppearingWhileOwnTunnelIsOnWarnsWithoutChangingState() async throws {
        await controller.start()
        try await connectAndWaitOn()
        let pid = await controller.trackedProcessID()
        scanner.set([4_000_010])
        let warned = await waitForStatus(controller) { $0.externalAlongside }
        XCTAssertTrue(warned, "kendi tüneli açıkken açılan dış VPN görülmeli")
        let during = await controller.status()
        XCTAssertTrue(during.state.isOn, "kendi tünelin durumu bozulmaz: \(during)")
        XCTAssertEqual(during.profileID, id)
        let stillTracked = await controller.trackedProcessID()
        XCTAssertEqual(stillTracked, pid)

        scanner.fail()
        await controller.refresh()
        let unknown = await controller.status()
        XCTAssertTrue(unknown.externalAlongside, "liste alınamadı: uyarı kalkmaz")
        scanner.fail(false)

        scanner.set([])
        let cleared = await waitForStatus(controller) { !$0.externalAlongside }
        XCTAssertTrue(cleared)
        let after = await controller.status()
        XCTAssertTrue(after.state.isOn)

        await controller.disconnect()
        await waitOff()
    }

    // MARK: Süreç bilgisi okunamadığında (bilinmiyorsa reddet)

    /// Süreç listesi alınamazsa bağlanma reddedilir: hiçbir süreç başlatılmaz, dosya yazılmaz, durum değişmez.
    func testConnectWithFailingProcessListStartsNothing() async throws {
        await controller.shutdown()
        let failing = SystemExternalScanner(listPIDs: {
            try SystemExternalScanner.collectPIDs(initialCapacity: 64) { _, _ in -1 }
        })
        controller = TunnelController(paths: root.paths, source: source, scanner: failing, timings: .fast)
        do {
            try await controller.connect(id: id)
            await trackPID()
            XCTFail("süreç listesi alınamazken bağlanılmamalı")
        } catch {
            XCTAssertEqual(error as? VPNServiceError, .processListUnavailable)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.observedURL.path), "hiçbir süreç başlatılmamalı")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.paths.pidFile.path))
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: root.paths.runDir.path))?.count ?? 0, 0, "ayar dosyası yazılmamalı")
        XCTAssertEqual(root.livePIDs(), [])
        let status = await controller.status()
        XCTAssertEqual(status, .off)
        let tracked = await controller.trackedProcessID()
        XCTAssertNil(tracked)
    }

    /// Durum yoklamasında liste alınamazsa dışarıdan açık VPN "kapandı" sayılmaz; liste gelince durum düzelir.
    func testStatusPollKeepsExternalWhileListFails() async throws {
        scanner.set([4_000_004])
        await controller.refresh()
        let external = await controller.status()
        XCTAssertEqual(external.state, .external)

        scanner.fail()
        await controller.refresh()
        let unknown = await controller.status()
        XCTAssertEqual(unknown.state, .external, "liste alınamadı: kapalı denmemeli")
        do {
            try await controller.connect(id: id)
            XCTFail("dışarıdan açık VPN varken başlatılmamalı")
        } catch {
            XCTAssertEqual(error as? VPNServiceError, .externalActive)
        }

        scanner.fail(false)
        scanner.set([])
        await controller.refresh()
        let off = await controller.status()
        XCTAssertEqual(off, .off)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.observedURL.path))
    }

    /// Kapalıyken liste alınamazsa bağlanma reddedilir ve durum uydurulmaz.
    func testFailingStubScannerRefusesConnectFromOff() async throws {
        scanner.fail()
        do {
            try await controller.connect(id: id)
            await trackPID()
            XCTFail("süreç listesi alınamazken bağlanılmamalı")
        } catch {
            XCTAssertEqual(error as? VPNServiceError, .processListUnavailable)
        }
        let status = await controller.status()
        XCTAssertEqual(status, .off)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.observedURL.path))
    }

    /// Yeniden açılışta tünelin kimliği okunamazsa pid kaydı silinmez ve sinyal yollanmaz; okunabilince sahiplenilir.
    func testAdoptionKeepsRecordWhileIdentityIsUnreadable() async throws {
        try await connectAndWaitOn()
        let pid = Int32(try XCTUnwrap(root.observed()?["pid"] as? Int))
        await controller.shutdown()

        let blind = makeController(inspector: FlakyInspector(unreadable: true))
        extraControllers.append(blind)
        await blind.start()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.paths.pidFile.path), "kimlik okunamadı: kayıt silinmemeli")
        let blindTracked = await blind.trackedProcessID()
        XCTAssertNil(blindTracked, "doğrulanamayan süreç sahiplenilmez")
        XCTAssertTrue(TestProcesses.isAlive(pid), "doğrulanamayan sürece sinyal yollanmaz")
        await blind.shutdown()

        let sighted = makeController()
        extraControllers.append(sighted)
        await sighted.start()
        let adopted = await sighted.trackedProcessID()
        XCTAssertEqual(adopted, pid)
        let on = await sighted.status()
        XCTAssertTrue(on.state.isOn, "kayıt korunduğu için sonraki açılışta sahiplenilir: \(on)")
        await sighted.disconnect()
        let off = await eventually { await sighted.status() == .off }
        XCTAssertTrue(off)
        XCTAssertTrue(TestProcesses.isGone(pid))
    }

    /// Açılışta kimlik geçici olarak okunamazsa kendi tünelimiz "dışarıdan açık" görünür. pid kaydı durduğu için
    /// yoklamada sahiplenme yeniden denenir; tünel sahiplenilir ve uygulamadan kapatılabilir.
    func testAdoptionIsRetriedOnTickAfterTransientIdentityError() async throws {
        try await connectAndWaitOn()
        let pid = Int32(try XCTUnwrap(root.observed()?["pid"] as? Int))
        await controller.shutdown()

        // Üretim tarayıcısı kendi tünelimizi de openfortivpn olarak listeler.
        scanner.set([pid])
        let inspector = FlakyInspector(unreadable: true)
        let second = makeController(inspector: inspector)
        extraControllers.append(second)
        await second.start()
        let blind = await second.status()
        XCTAssertEqual(blind.state, .external, "kimlik okunamadı: sahiplenilmedi")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.paths.pidFile.path))

        inspector.unreadable = false
        let adopted = await eventually { await second.trackedProcessID() == pid }
        XCTAssertTrue(adopted, "kayıt durduğu için yoklamada yeniden denenmeli")
        let on = await waitForStatus(second) { $0.state.isOn }
        XCTAssertTrue(on)
        let status = await second.status()
        XCTAssertEqual(status.profileID, id)
        XCTAssertFalse(status.externalAlongside, "kendi süreci dış sayılmaz")

        scanner.set([])
        await second.disconnect()
        let off = await eventually { await second.status() == .off }
        XCTAssertTrue(off, "sahiplenilen tünel uygulamadan kapatılabilmeli")
        XCTAssertTrue(TestProcesses.isGone(pid))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.paths.pidFile.path))
    }

    /// Sahiplenilmiş tünelin kimliği yoklamada okunamazsa "kapandı" denmez ve kayıt silinmez.
    func testAdoptedTunnelIsNotDeclaredClosedWhileIdentityIsUnreadable() async throws {
        try await connectAndWaitOn()
        let pid = Int32(try XCTUnwrap(root.observed()?["pid"] as? Int))
        await controller.shutdown()

        let inspector = FlakyInspector()
        let second = makeController(inspector: inspector)
        extraControllers.append(second)
        await second.start()
        let adopted = await second.trackedProcessID()
        XCTAssertEqual(adopted, pid)

        inspector.unreadable = true
        await second.refresh()
        try await Task.sleep(for: .milliseconds(300))  // yoklama aralığı 50 ms: birkaç tur
        let during = await second.status()
        XCTAssertTrue(during.state.isOn, "kimlik okunamadı: kapandı denmemeli, \(during)")
        let stillTracked = await second.trackedProcessID()
        XCTAssertEqual(stillTracked, pid)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.paths.pidFile.path))
        XCTAssertTrue(TestProcesses.isAlive(pid))

        inspector.unreadable = false
        await second.disconnect()
        let off = await eventually { await second.status() == .off }
        XCTAssertTrue(off)
        XCTAssertTrue(TestProcesses.isGone(pid))
    }

    /// Kapatırken kimlik okunamazsa sinyal yollanmaz ve "kapandı" denmez: kapanıyor kalır, süre dolunca "kapanmıyor" olur.
    func testDisconnectSendsNothingWhileIdentityIsUnreadable() async throws {
        let inspector = FlakyInspector()
        await controller.shutdown()
        controller = makeController(inspector: inspector)
        try await connectAndWaitOn()
        let pid = Int32(try XCTUnwrap(root.observed()?["pid"] as? Int))

        inspector.unreadable = true
        await controller.disconnect()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(TestProcesses.isAlive(pid), "doğrulanamayan sürece SIGTERM yollanmamalı")
        let closing = await controller.status()
        XCTAssertEqual(closing.state, .disconnecting, "kapandığı bilinmiyor: kapalı denmemeli")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.paths.pidFile.path), "kayıt silinmemeli")

        let stuck = await waitForStatus(controller) { $0.closeStuck }
        XCTAssertTrue(stuck)
        try await controller.forceClose()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(TestProcesses.isAlive(pid), "doğrulanamayan sürece SIGKILL de yollanmamalı")
        let stillStuck = await controller.status()
        XCTAssertEqual(stillStuck.state, .disconnecting)

        inspector.unreadable = false
        try await controller.forceClose()
        await waitOff()
        XCTAssertTrue(TestProcesses.isGone(pid))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.paths.pidFile.path))
    }

    // MARK: Yardımcı yeniden başlatma

    func testHelperRestartAdoptsRunningTunnel() async throws {
        try await connectAndWaitOn()
        let pid = Int32(try XCTUnwrap(root.observed()?["pid"] as? Int))
        await controller.shutdown()

        let second = makeController()
        extraControllers.append(second)
        await second.start()
        let status = await second.status()
        guard case .on(let since) = status.state else { return XCTFail("sahiplenilen tünel açık olmalı: \(status)") }
        XCTAssertEqual(status.profileID, id)
        let adoptedPID = await second.trackedProcessID()
        XCTAssertEqual(adoptedPID, pid)
        XCTAssertLessThan(abs(since.timeIntervalSinceNow), 60)

        // Sahiplenen denetleyici kapatabilir.
        await second.disconnect()
        let off = await eventually { await second.status() == .off }
        XCTAssertTrue(off)
        XCTAssertTrue(TestProcesses.isGone(pid))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.paths.pidFile.path))
    }

    func testRestartWithStalePidFileForUnrelatedProcessSendsNoSignal() async throws {
        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["60"]
        try sleeper.run()
        defer { TestProcesses.stop(sleeper) }
        let pid = sleeper.processIdentifier
        let identity = try XCTUnwrap(SystemProcessInspector().identity(of: pid))
        try JSONEncoder().encode(PidRecord(identity: identity, profileID: id)).write(to: root.paths.pidFile)
        chmod(root.paths.pidFile.path, 0o600)

        await controller.start()
        let status = await controller.status()
        XCTAssertEqual(status, .off)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.paths.pidFile.path), "eşleşmeyen pid dosyası silinmeli")
        await controller.disconnect()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(TestProcesses.isAlive(pid), "ilgisiz sürece sinyal yollanmamalı")
        XCTAssertTrue(sleeper.isRunning)
    }

    func testRestartWithReusedPidSameBinaryDifferentStartTimeIsNotAdopted() async throws {
        try await connectAndWaitOn()
        let pid = Int32(try XCTUnwrap(root.observed()?["pid"] as? Int))
        var identity = try XCTUnwrap(SystemProcessInspector().identity(of: pid))
        identity.startSeconds -= 3600  // aynı pid ve ikili, başka zamanda başlamış süreç gibi
        try JSONEncoder().encode(PidRecord(identity: identity, profileID: id)).write(to: root.paths.pidFile)
        chmod(root.paths.pidFile.path, 0o600)

        let second = makeController()
        extraControllers.append(second)
        await second.start()
        let status = await second.status()
        XCTAssertEqual(status, .off)
        let strayPID = await second.trackedProcessID()
        XCTAssertNil(strayPID)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.paths.pidFile.path))
        await second.disconnect()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(TestProcesses.isAlive(pid), "kimliği eşleşmeyen süreç öldürülmemeli")

        // Gerçek sahibi (ilk denetleyici) kapatır.
        await controller.disconnect()
        await waitOff()
    }

    func testCorruptPidFileIsRemovedWithoutSignals() async throws {
        try Data("bozuk".utf8).write(to: root.paths.pidFile)
        chmod(root.paths.pidFile.path, 0o600)
        await controller.start()
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.paths.pidFile.path))
        let status = await controller.status()
        XCTAssertEqual(status, .off)
    }

    func testPidReuseAfterStartIsNeverSignaled() async throws {
        let inspector = SwitchableInspector()
        await controller.shutdown()
        controller = makeController(inspector: inspector)
        try await connectAndWaitOn()
        let pid = Int32(try XCTUnwrap(root.observed()?["pid"] as? Int))
        inspector.skew()  // pid artık başka bir sürece aitmiş gibi görünür
        await controller.disconnect()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(TestProcesses.isAlive(pid), "kimliği değişen pid'e sinyal yollanmamalı")
        let status = await controller.status()
        XCTAssertEqual(status, .off)
        TestProcesses.signal(pid, SIGKILL)  // yardımcı yalnız testin kendi başlattığı pid'e yollar
        let gone = await eventually { TestProcesses.isGone(pid) }
        XCTAssertTrue(gone)
    }

    // MARK: Başlatma hataları

    func testMissingBinaryFailsWithoutLeavingFiles() async throws {
        try FileManager.default.removeItem(atPath: root.paths.openfortivpn)
        try await controller.connect(id: id)
        let status = await controller.status()
        guard case .failed(.other) = status.state else { return XCTFail("\(status)") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.paths.pidFile.path))
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: root.paths.runDir.path))?.count ?? 0, 0)

        // Düzelince yeniden denenebilir.
        try FileManager.default.copyItem(at: Fixtures.shared.fakeVPN, to: URL(fileURLWithPath: root.paths.openfortivpn))
        chmod(root.paths.openfortivpn, 0o755)
        try await connectAndWaitOn()
        await controller.disconnect()
        await waitOff()
    }

    func testWritableBinaryIsRefused() async throws {
        chmod(root.paths.openfortivpn, 0o777)
        try await controller.connect(id: id)
        let status = await controller.status()
        guard case .failed(.other) = status.state else { return XCTFail("\(status)") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.observedURL.path))
    }

    func testSymlinkedBinaryIsRefused() async throws {
        let real = root.paths.toolDir.appendingPathComponent("gercek")
        try FileManager.default.moveItem(atPath: root.paths.openfortivpn, toPath: real.path)
        try FileManager.default.createSymbolicLink(atPath: root.paths.openfortivpn, withDestinationPath: real.path)
        try await controller.connect(id: id)
        let status = await controller.status()
        guard case .failed(.other) = status.state else { return XCTFail("\(status)") }
    }

    func testConnectErrors() async throws {
        do {
            try await controller.connect(id: UUID())
            XCTFail()
        } catch { XCTAssertEqual(error as? VPNServiceError, .notFound) }

        let hostile = sampleProfile(username: "deneme\npppd-plugin = /tmp/x.so")
        source.add(hostile, password: password)
        do {
            try await controller.connect(id: hostile.id)
            XCTFail()
        } catch {
            guard case VPNServiceError.invalid(let errors)? = error as? VPNServiceError else { return XCTFail("\(error)") }
            XCTAssertNotNil(errors[.username])
        }
        let status = await controller.status()
        XCTAssertEqual(status, .off)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.observedURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.paths.runDir.path), "geçersiz profil için ayar dosyası yazılmamalı")

        let badPassword = sampleProfile()
        source.add(badPassword, password: "satir\nsonu")
        do {
            try await controller.connect(id: badPassword.id)
            XCTFail()
        } catch {
            guard case VPNServiceError.invalid(let errors)? = error as? VPNServiceError else { return XCTFail("\(error)") }
            XCTAssertNotNil(errors[.password])
        }
    }

    func testDeleteGuardRunsInsideTheControllerTurn() async throws {
        try await connectAndWaitOn()
        do {
            try await controller.performIfIdle(profileID: id) { XCTFail("etkin profilde çalışmamalı") }
            XCTFail()
        } catch { XCTAssertEqual(error as? VPNServiceError, .profileInUse) }
        let ran = try await controller.performIfIdle(profileID: UUID()) { true }
        XCTAssertTrue(ran)
        await controller.disconnect()
        await waitOff()
    }

    // MARK: Sızıntı

    func testPasswordNeverLeaksIntoProcessFilesOrStatus() async throws {
        let secret = "Ağ-Geçidi-\(UUID().uuidString)"
        source.add(profile, password: secret)

        func assertClean(_ stage: String) throws {
            let hits = filesContaining(secret, under: root.directory)
            XCTAssertEqual(hits, [], "\(stage): şifre dosyalarda bulundu")
            let reversed = filesContaining(String(secret.reversed()), under: root.directory)
            XCTAssertEqual(reversed, [], stage)
        }

        // 1) Doğru şifre: süreç çalışırken argv ve ortamına bak.
        try root.setScenario("success", password: secret)
        try await connectAndWaitOn()
        let pid = Int32(try XCTUnwrap(root.observed()?["pid"] as? Int))
        let live = try XCTUnwrap(TestProcesses.argumentsAndEnvironment(of: pid), "canlı sürecin argv/ortamı okunamadı")
        XCTAssertEqual(live.argv.count, 3, "canlı argv: \(live.argv.map { $0.hasSuffix(".conf") ? "…conf" : $0 })")
        XCTAssertFalse((live.argv + live.env).contains { $0.contains(secret) }, "şifre canlı sürecin argv ya da ortamında")
        XCTAssertFalse((live.argv + live.env).contains { $0.contains("ğ-Geç") })
        let status = await controller.status()
        XCTAssertFalse("\(status)".contains(secret))
        try assertClean("açıkken")
        await controller.disconnect()
        await waitOff()
        try assertClean("kapandıktan sonra")

        // 2) Yanlış şifre senaryosu (sunucu reddeder): hata yolları da sızdırmamalı.
        try root.setScenario("success", password: "başka")
        try await controller.connect(id: id)
        await trackPID()
        _ = await waitForStatus(controller) { $0.state == .failed(.wrongPassword) }
        let failed = await controller.status()
        XCTAssertFalse("\(failed)".contains(secret))
        XCTAssertFalse(failed.state == .on(since: .distantPast))
        try assertClean("hata sonrası")
        await controller.disconnect()

        // 3) Sertifika hatası yolu.
        try root.setScenario("certificate")
        try await controller.connect(id: id)
        await trackPID()
        _ = await waitForStatus(controller) { if case .failed(.certificateChanged) = $0.state { return true } else { return false } }
        try assertClean("sertifika hatası sonrası")
        await controller.disconnect()
    }

    /// Sızıntı denetiminin kendisinin gerçekten yakaladığını gösterir (yanlış olumsuzu önler).
    func testLeakDetectorsActuallyDetect() async throws {
        let secret = "Planted-\(UUID().uuidString)"
        try Data("önce \(secret) sonra".utf8).write(to: root.directory.appendingPathComponent("nested.txt"))
        XCTAssertEqual(filesContaining(secret, under: root.directory).count, 1)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 30", secret]
        try process.run()
        defer { TestProcesses.stop(process) }
        let seen = await eventually {
            TestProcesses.argumentsAndEnvironment(of: process.processIdentifier)?.argv.contains(secret) == true
        }
        XCTAssertTrue(seen, "argv taraması şifreyi bulabilmeli")
    }
}
