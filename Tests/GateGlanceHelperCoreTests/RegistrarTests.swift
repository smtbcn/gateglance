import Darwin
import Security
import XCTest
@testable import GateGlanceCore
@testable import GateGlanceHelperCore

private struct StubInspector: BundleInspector {
    var info = BundleInfo(identifier: HelperInstallation.appIdentifier, cdhash: String(repeating: "ab", count: 20), build: 5, teamID: "ABCDE12345")
    var failure: RegistrationError?

    func inspect(bundleURL: URL, requirement: String) throws -> BundleInfo {
        if let failure { throw failure }
        return info
    }
}

final class RegistrarTests: XCTestCase {
    var root: TestRoot!
    let team = "ABCDE12345"
    let caller: UInt32 = 501

    override func setUpWithError() throws { root = try TestRoot() }
    override func tearDown() { root?.cleanup() }

    private func registrar(team: String?, inspector: BundleInspector = StubInspector(), gate: RecordingGate = RecordingGate()) -> VersionRegistrar {
        VersionRegistrar(policyFile: root.paths.clientPolicyFile, owner: geteuid(), teamID: team, inspector: inspector, gate: gate)
    }

    private func stored() -> ClientPolicyRecord? { ClientPolicy.load(from: root.paths.clientPolicyFile, owner: geteuid()) }

    @discardableResult
    private func register(_ registrar: VersionRegistrar, path: String = "/x/GateGlance.app", callerUID: UInt32? = nil) async throws -> BundleInfo {
        try await registrar.register(bundlePath: path, authorization: Data(count: 32), callerUID: callerUID ?? caller)
    }

    /// `register` reddetmeli; fırlatılan `RegistrationError` döner. Kabul ederse ya da başka hata fırlatırsa test düşer.
    private func refusal(
        _ registrar: VersionRegistrar, path: String = "/x/GateGlance.app", callerUID: UInt32? = nil,
        file: StaticString = #filePath, line: UInt = #line
    ) async -> RegistrationError? {
        do {
            try await register(registrar, path: path, callerUID: callerUID)
            XCTFail("kayıt reddedilmeliydi", file: file, line: line)
            return nil
        } catch let error as RegistrationError {
            return error
        } catch {
            XCTFail("beklenmeyen hata: \(error)", file: file, line: line)
            return nil
        }
    }

    func testRegistrationWritesPinnedRequirement() async throws {
        let gate = RecordingGate()
        try await register(registrar(team: team, gate: gate), path: "/Applications/GateGlance.app")
        let record = try XCTUnwrap(stored())
        XCTAssertEqual(record.uid, caller)
        XCTAssertEqual(record.build, 5)
        XCTAssertEqual(
            record.requirement,
            "identifier \"com.smtbcn.gateglance\" and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\" and cdhash H\"\(String(repeating: "ab", count: 20))\""
        )
        XCTAssertTrue(SigningRequirement.isValid(record.requirement))
        XCTAssertEqual(gate.timesAsked, 1, "kayıt tek bir onayla yazılır")
    }

    func testLowerBuildIsRejectedEqualAndHigherAccepted() async throws {
        try ClientPolicy.write(ClientPolicyRecord(requirement: "identifier \"x\"", uid: caller, build: 5), to: root.paths.clientPolicyFile)
        var info = StubInspector()
        info.info.build = 4
        let gate = RecordingGate()
        let lowError = await refusal(registrar(team: team, inspector: info, gate: gate))
        XCTAssertEqual(lowError, .buildTooLow)
        XCTAssertEqual(stored()?.requirement, "identifier \"x\"", "reddedilince kayıt değişmez")
        XCTAssertEqual(gate.timesAsked, 0, "zaten reddedilecek istek için onay sorulmaz")

        info.info.build = 5
        try await register(registrar(team: team, inspector: info))
        info.info.build = 9
        try await register(registrar(team: team, inspector: info))
        XCTAssertEqual(stored()?.build, 9)
    }

    func testExistingRecordUserCannotChange() async throws {
        try ClientPolicy.write(ClientPolicyRecord(requirement: "identifier \"x\"", uid: caller, build: 3), to: root.paths.clientPolicyFile)
        // Başka kullanıcı (geçerli onay ve daha yüksek derleme olsa bile) reddedilir; kayıt değişmez.
        let gate = RecordingGate()
        let otherError = await refusal(registrar(team: team, gate: gate), callerUID: caller + 1)
        XCTAssertEqual(otherError, .ownerMismatch)
        XCTAssertEqual(stored(), ClientPolicyRecord(requirement: "identifier \"x\"", uid: caller, build: 3))
        XCTAssertEqual(gate.timesAsked, 0, "zaten reddedilecek istek için onay sorulmaz")
        // Aynı kullanıcı güncelleyebilir ve uid aynı kalır.
        try await register(registrar(team: team))
        XCTAssertEqual(stored()?.uid, caller)
        XCTAssertEqual(stored()?.build, 5)
        // Root (0) da başkasının kaydını sessizce devralamaz.
        let rootError = await refusal(registrar(team: team), callerUID: 0)
        XCTAssertEqual(rootError, .ownerMismatch)
    }

    func testFirstRegistrationRecordsCaller() async throws {
        XCTAssertNil(stored())
        try await register(registrar(team: team))
        XCTAssertEqual(stored()?.uid, caller)
    }

    func testAuthorizationIsRequired() async throws {
        let gate = RecordingGate(allowed: false)
        let error = await refusal(registrar(team: team, gate: gate))
        XCTAssertEqual(error, .authorizationFailed)
        XCTAssertNil(stored(), "onaysız kayıt yazılmaz")
        XCTAssertEqual(gate.timesAsked, 1)
    }

    /// Hak tanımı eksikse kayıt yazılmaz ve kullanıcıya "onaylanamadı" yerine kurulum iletisi gider.
    func testMissingRightDefinitionIsReportedAsSetupProblem() async throws {
        let gate = RecordingGate()
        gate.setSetupMissing(true)
        let error = await refusal(registrar(team: team, gate: gate))
        XCTAssertEqual(error, .setupIncomplete)
        XCTAssertEqual(error?.wire.serviceError, .setupIncomplete)
        XCTAssertNil(stored(), "kurulum eksikken kayıt yazılmaz")
    }

    func testClosedForAdHocInstall() async throws {
        let gate = RecordingGate()
        let adHoc = registrar(team: nil, gate: gate)
        XCTAssertNil(adHoc.connectionRequirement)
        let error = await refusal(adHoc)
        XCTAssertEqual(error, .disabledForAdHoc)
        XCTAssertNil(stored())
        XCTAssertEqual(gate.timesAsked, 0)
    }

    func testRegistrationServiceRejectsEveryConnectionWhenAdHoc() async throws {
        let listener = NSXPCListener.anonymous()
        let delegate = RegistrationListenerDelegate(registrar: registrar(team: nil))
        listener.delegate = delegate
        listener.resume()
        defer { listener.invalidate() }

        let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
        connection.remoteObjectInterface = NSXPCInterface(with: HelperRegistrationXPC.self)
        connection.resume()
        defer { connection.invalidate() }
        let failed: Bool = await withCheckedContinuation { continuation in
            let proxy = connection.remoteObjectProxyWithErrorHandler { _ in continuation.resume(returning: true) } as! HelperRegistrationXPC
            proxy.register(bundlePath: "/x/GateGlance.app", authorization: Data(count: 32)) { _ in continuation.resume(returning: false) }
        }
        XCTAssertTrue(failed, "ad-hoc kurulumda tanıtma hizmeti bağlantı kabul etmemeli")
        XCTAssertNil(stored())
    }

    func testWrongIdentityOrTeamOrPathIsRefused() async throws {
        var wrongID = StubInspector()
        wrongID.info.identifier = "com.example.baska"
        var wrongTeam = StubInspector()
        wrongTeam.info.teamID = "ZZZZZ99999"
        let failing = StubInspector(failure: .invalidBundle)
        let gate = RecordingGate()
        for inspector in [wrongID, wrongTeam, failing] {
            let error = await refusal(registrar(team: team, inspector: inspector, gate: gate))
            XCTAssertEqual(error, .invalidBundle)
        }
        let pathError = await refusal(registrar(team: team, gate: gate), path: "/x/script.sh")
        XCTAssertEqual(pathError, .invalidBundle)
        XCTAssertNil(stored())
        XCTAssertEqual(gate.timesAsked, 0)
    }

    func testListenerRequirementUsesTeamAndIdentifier() {
        XCTAssertEqual(
            registrar(team: team).connectionRequirement,
            "identifier \"com.smtbcn.gateglance\" and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
        )
    }

    // MARK: Okunamayan kayıt

    /// Destek klasörünün dosya adları ve `client.json`'un türü, izni, inode'u ve içeriği (simge bağıysa hedefi).
    /// Aynı baytlarla yeniden yazmak da inode'u değiştirir; böylece "hiç yazılmadı" ölçülür.
    private func policySnapshot() throws -> [String] {
        let names = try FileManager.default.contentsOfDirectory(atPath: root.paths.supportDir.path).sorted()
        let path = root.paths.clientPolicyFile.path
        var info = stat()
        guard lstat(path, &info) == 0 else { return names + ["yok"] }
        let content: String
        if (info.st_mode & S_IFMT) == S_IFLNK {
            content = "-> " + (try FileManager.default.destinationOfSymbolicLink(atPath: path))
        } else {
            content = try Data(contentsOf: root.paths.clientPolicyFile).base64EncodedString()
        }
        return names + [String(info.st_mode, radix: 8), String(info.st_ino), content]
    }

    /// `client.json` var ama okunamıyorsa ilk kayıt sayılmaz: `.storage` ile reddedilir, dosyaya dokunulmaz ve
    /// onay sorulmaz (onarım kurulum betiğinin işi).
    func testUnreadablePolicyFileIsRefusedUntouchedWithoutPrompt() async throws {
        let file = root.paths.clientPolicyFile
        let valid = try JSONEncoder().encode(ClientPolicyRecord(requirement: "identifier \"x\"", uid: caller, build: 3))
        let cases: [(label: String, bytes: Data, mode: mode_t)] = [
            ("bozuk JSON", Data("{\"requirement\": \"identifier".utf8), 0o600),
            ("boş dosya", Data(), 0o600),
            ("eksik alan", Data("{\"requirement\":\"identifier \\\"x\\\"\",\"uid\":\(caller)}".utf8), 0o600),
            ("JSON ama nesne değil", Data("[1,2,3]".utf8), 0o600),
            ("geçerli içerik, herkese açık izin", valid, 0o644),
        ]
        for item in cases {
            try? FileManager.default.removeItem(at: file)
            try item.bytes.write(to: file)
            XCTAssertEqual(chmod(file.path, item.mode), 0)
            let before = try policySnapshot()
            let gate = RecordingGate()
            let error = await refusal(registrar(team: team, gate: gate))
            XCTAssertEqual(error, .storage, item.label)
            XCTAssertEqual(gate.timesAsked, 0, "\(item.label): onay sorulmamalı")
            XCTAssertEqual(try policySnapshot(), before, "\(item.label): dosya değişmemeli")
        }
    }

    /// Simge bağı izlenmez: geçerli bir kayda işaret etse bile `client.json` okunamaz sayılır, bağ da hedef de değişmez.
    func testSymlinkedPolicyFileIsRefusedUntouchedWithoutPrompt() async throws {
        let target = root.directory.appendingPathComponent("hedef-client.json")
        try ClientPolicy.write(ClientPolicyRecord(requirement: "identifier \"x\"", uid: caller, build: 3), to: target)
        let targetBytes = try Data(contentsOf: target)
        try FileManager.default.createSymbolicLink(at: root.paths.clientPolicyFile, withDestinationURL: target)
        let before = try policySnapshot()

        let gate = RecordingGate()
        let error = await refusal(registrar(team: team, gate: gate))
        XCTAssertEqual(error, .storage)
        XCTAssertEqual(gate.timesAsked, 0)
        XCTAssertEqual(try policySnapshot(), before)
        XCTAssertEqual(try Data(contentsOf: target), targetBytes)
    }

    // MARK: Onay beklenirken

    /// `register` onay kapısında askıdayken `change` çalışır, sonra onay verilir. Hatayı (başarıda nil) döner.
    private func registerWhileApprovalPending(build: Int, change: () throws -> Void, file: StaticString = #filePath, line: UInt = #line) async throws -> Error? {
        var inspector = StubInspector()
        inspector.info.build = build
        let gate = RecordingGate()
        gate.hold()
        defer { gate.release() }
        let registrar = registrar(team: team, inspector: inspector, gate: gate)
        let caller = self.caller
        let task = Task { () -> Error? in
            do {
                try await registrar.register(bundlePath: "/x/GateGlance.app", authorization: Data(count: 32), callerUID: caller)
                return nil
            } catch {
                return error
            }
        }
        let waiting = await eventually(timeout: 5) { gate.pending == 1 }
        XCTAssertTrue(waiting, "kayıt onay kapısında beklemeliydi", file: file, line: line)
        try change()
        gate.release()
        let result = await task.value
        XCTAssertEqual(gate.timesAsked, 1, file: file, line: line)
        return result
    }

    /// Onay beklenirken kayıt daha yüksek derlemeyle değişirse düşük derleme yazılmaz.
    func testHigherBuildRegisteredDuringApprovalIsNotOverwritten() async throws {
        let file = root.paths.clientPolicyFile
        try ClientPolicy.write(ClientPolicyRecord(requirement: "identifier \"eski\"", uid: caller, build: 5), to: file)
        let newer = ClientPolicyRecord(requirement: "identifier \"yeni\"", uid: caller, build: 9)

        let error = try await registerWhileApprovalPending(build: 6) { try ClientPolicy.write(newer, to: file) }
        XCTAssertEqual(error as? RegistrationError, .buildTooLow)
        XCTAssertEqual(stored(), newer, "beklerken yazılan yüksek derleme korunmalı")
    }

    /// Onay beklenirken kaydın sahibi değişirse ya da dosya bozulursa yazılmaz; hiçbir şey değişmezse yazılır.
    func testRecordIsRecheckedAfterApproval() async throws {
        let file = root.paths.clientPolicyFile
        let original = ClientPolicyRecord(requirement: "identifier \"eski\"", uid: caller, build: 5)

        try ClientPolicy.write(original, to: file)
        let taken = ClientPolicyRecord(requirement: "identifier \"baska\"", uid: caller + 1, build: 5)
        let ownerError = try await registerWhileApprovalPending(build: 6) { try ClientPolicy.write(taken, to: file) }
        XCTAssertEqual(ownerError as? RegistrationError, .ownerMismatch)
        XCTAssertEqual(stored(), taken)

        try ClientPolicy.write(original, to: file)
        let garbage = Data("bozuk".utf8)
        let storageError = try await registerWhileApprovalPending(build: 6) { try FileSecurity.writeAtomically(garbage, to: file) }
        XCTAssertEqual(storageError as? RegistrationError, .storage)
        XCTAssertEqual(try Data(contentsOf: file), garbage, "bozuk dosyanın üzerine yazılmamalı")

        // Kontrol: beklerken hiçbir şey değişmezse onaydan sonra yazılır (askıya alma düzeneği sonucu bozmaz).
        try ClientPolicy.write(original, to: file)
        let none = try await registerWhileApprovalPending(build: 6) {}
        XCTAssertNil(none)
        XCTAssertEqual(stored()?.build, 6)
    }

    // MARK: Onay metni

    /// Onay penceresi hangi derlemenin onaylandığını söyler; soru hassas hakla ve uygulamanın formuyla sorulur.
    func testApprovalPromptNamesTheBuild() async throws {
        var inspector = StubInspector()
        inspector.info.build = 4711
        let gate = RecordingGate()
        try await register(registrar(team: team, inspector: inspector, gate: gate))
        let question = try XCTUnwrap(gate.questions.first)
        XCTAssertEqual(gate.timesAsked, 1)
        XCTAssertEqual(question.right, HelperServiceNames.sensitiveRight)
        XCTAssertEqual(question.formSize, 32)
        XCTAssertTrue(question.prompt.contains("4711"), question.prompt)
    }

    // MARK: Gerçek imza denetçisi (ad-hoc fikstür paketiyle)

    func testRealInspectorReadsIdentityCdhashAndBuild() throws {
        let app = Fixtures.shared.appBundle!
        let info = try SecBundleInspector().inspect(bundleURL: app, requirement: "identifier \"\(Fixtures.appIdentifier)\"")
        XCTAssertEqual(info.identifier, Fixtures.appIdentifier)
        XCTAssertEqual(info.build, 7)
        XCTAssertEqual(info.cdhash.count, 40)
        XCTAssertNil(info.teamID, "ad-hoc imzada ekip kimliği yok")

        XCTAssertThrowsError(try SecBundleInspector().inspect(bundleURL: app, requirement: "identifier \"com.example.baska\"")) {
            XCTAssertEqual($0 as? RegistrationError, .invalidBundle)
        }
        XCTAssertThrowsError(try SecBundleInspector().inspect(bundleURL: app, requirement: "(((")) {
            XCTAssertEqual($0 as? RegistrationError, .invalidBundle)
        }
    }

    func testRealInspectorRejectsTamperedBundle() throws {
        let copy = root.directory.appendingPathComponent("Kopya.app")
        try FileManager.default.copyItem(at: Fixtures.shared.appBundle, to: copy)
        let binary = copy.appendingPathComponent("Contents/MacOS/client")
        let handle = try FileHandle(forWritingTo: binary)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data([0x00, 0x01, 0x02]))
        try handle.close()
        XCTAssertThrowsError(try SecBundleInspector().inspect(bundleURL: copy, requirement: "identifier \"\(Fixtures.appIdentifier)\"")) {
            XCTAssertEqual($0 as? RegistrationError, .invalidBundle)
        }
    }

    /// Tanıtılan paketin cdhash'i, o paketten çalışan sürece uyar; başka ikili uymaz.
    func testRegisteredCdhashMatchesRunningBundleProcessOnly() async throws {
        let app = Fixtures.shared.appBundle!
        let info = try SecBundleInspector().inspect(bundleURL: app, requirement: "identifier \"\(Fixtures.appIdentifier)\"")
        let requirement = try XCTUnwrap(SigningRequirement.requirement(identifier: info.identifier, teamID: nil, cdhash: info.cdhash))
        let record = ClientPolicyRecord(requirement: requirement, uid: UInt32(getuid()), build: info.build)

        let genuine = Process()
        genuine.executableURL = app.appendingPathComponent("Contents/MacOS/client")
        try genuine.run()
        defer { TestProcesses.stop(genuine) }
        let fake = Process()
        fake.executableURL = Fixtures.shared.clientImpostor
        try fake.run()
        defer { TestProcesses.stop(fake) }

        func verdict(_ process: Process) async -> ClientDecision {
            var result = ClientDecision.denied(.codeNotFound)
            _ = await eventually {
                result = ClientPolicy.evaluate(pid: process.processIdentifier, uid: UInt32(getuid()), against: record)
                return result != .denied(.codeNotFound)
            }
            return result
        }
        let genuineVerdict = await verdict(genuine)
        let fakeVerdict = await verdict(fake)
        XCTAssertEqual(genuineVerdict, .allowed)
        XCTAssertEqual(fakeVerdict, .denied(.requirementFailed))
    }
}

/// Gerçek kapı. Testlerde YALNIZ `interactive: false` ile kurulur: etkileşimli kapı kullanıcının ekranında şifre
/// penceresi açar (`AuthorizationPromptSafetyTests` kaynak taramasıyla denetler).
final class AuthorizationGateTests: XCTestCase {
    private let right = HelperServiceNames.sensitiveRight
    /// Hak tanımı beklenen değerlerde okunuyormuş gibi: form ve sistem onayı yolu sınanır.
    private let gate = SystemAuthorizationGate(interactive: false).readingDefinition { _ in SensitiveRightDefinition.propertyList }
    private let prompt = "GateGlance testi: bu metin hiçbir pencerede görünmemeli."

    /// Geçerli ama hiçbir hak taşımayan yetkinin dış biçimi (sistem ayarına dokunmaz).
    private func unprivilegedForm() throws -> Data {
        var reference: AuthorizationRef?
        XCTAssertEqual(AuthorizationCreate(nil, nil, [], &reference), errAuthorizationSuccess)
        let ref = try XCTUnwrap(reference)
        defer { AuthorizationFree(ref, []) }
        var form = AuthorizationExternalForm()
        XCTAssertEqual(AuthorizationMakeExternalForm(ref, &form), errAuthorizationSuccess)
        let data = withUnsafeBytes(of: &form) { Data($0) }
        XCTAssertEqual(data.count, 32)
        return data
    }

    func testMalformedFormsAreRefused() async throws {
        let forms: [Data?] = [nil, Data(), Data(count: 31), Data(count: 33), Data(count: 32), Data((0..<32).map { UInt8($0) })]
        for form in forms {
            let allowed = try await gate.verify(form, right: right, prompt: prompt)
            XCTAssertFalse(allowed, "form boyu: \(form.map { String($0.count) } ?? "nil")")
        }
    }

    /// Geçerli ama hiçbir hak taşımayan yetki: etkileşimsiz istek reddedilir (arayüz gösterilmez, sistem ayarına dokunulmaz).
    func testValidButUnprivilegedReferenceIsRefusedWithoutPrompt() async throws {
        let allowed = try await gate.verify(try unprivilegedForm(), right: right, prompt: prompt)
        XCTAssertFalse(allowed)
    }

    /// Tanım yoksa ya da beklenenden farklıysa geçerli formla bile onay sorulmaz; ileti "kurulum eksik" olur.
    func testMissingOrWrongDefinitionRefusesBeforeAnyApproval() async throws {
        let form = try unprivilegedForm()
        var shared = SensitiveRightDefinition.propertyList
        shared["shared"] = true
        let readers: [(String, @Sendable (String) -> [String: Any]?)] = [
            ("tanım yok", { _ in nil }),
            ("shared true", { [shared] _ in shared }),
        ]
        for (name, reader) in readers {
            let refusing = SystemAuthorizationGate(interactive: false).readingDefinition(reader)
            do {
                let allowed = try await refusing.verify(form, right: right, prompt: prompt)
                XCTFail("\(name): onay sorulmadan reddedilmeliydi, sonuç \(allowed)")
            } catch {
                XCTAssertEqual(error as? VPNServiceError, .setupIncomplete, name)
            }
        }
    }

    /// Kapı tanımı sorulan hakkın adıyla okur.
    func testDefinitionIsReadForTheRequestedRight() async throws {
        let asked = AskedRights()
        let reading = SystemAuthorizationGate(interactive: false).readingDefinition { name in
            asked.add(name)
            return nil
        }
        _ = try? await reading.verify(try unprivilegedForm(), right: right, prompt: prompt)
        XCTAssertEqual(asked.all, [right])
    }

    /// Bu Mac'teki gerçek authorizationdb (salt okuma). Hak tanımlı değilse kapı onay sormadan "kurulum eksik" der;
    /// tanım beklenen değerlerdeyse hak taşımayan yetki yine reddedilir. İki durumda da onay verilmez.
    func testRealGateWithRealDatabaseNeverApprovesAndReportsMissingSetup() async throws {
        let real = SystemAuthorizationGate(interactive: false)
        let installed = SensitiveRightDefinition.isAcceptable(SensitiveRightDefinition.current(of: right))
        do {
            let allowed = try await real.verify(try unprivilegedForm(), right: right, prompt: prompt)
            XCTAssertTrue(installed, "tanım eksikken reddetmek yerine sonuç döndü: \(allowed)")
            XCTAssertFalse(allowed)
        } catch {
            XCTAssertFalse(installed, "tanım doğruyken beklenmeyen hata: \(error)")
            XCTAssertEqual(error as? VPNServiceError, .setupIncomplete)
        }
    }
}

private final class AskedRights: @unchecked Sendable {
    private let lock = NSLock()
    private var names: [String] = []
    func add(_ name: String) { lock.lock(); names.append(name); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return names }
}
