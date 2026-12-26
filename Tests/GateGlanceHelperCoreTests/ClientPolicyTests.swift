import Darwin
import Security
import XCTest
@testable import GateGlanceCore
@testable import GateGlanceHelperCore

/// Çalışan ad-hoc imzalı sahte istemci süreçleriyle `ClientPolicy` denetimi.
/// Kullanıcının Developer ID kimliği hiçbir yerde kullanılmaz.
final class ClientPolicyTests: XCTestCase {
    var root: TestRoot!
    var started: [Process] = []
    let uid = UInt32(getuid())

    override func setUpWithError() throws { root = try TestRoot() }

    override func tearDown() {
        for process in started { TestProcesses.stop(process) }
        root?.cleanup()
    }

    private func start(_ binary: URL) throws -> Process {
        let process = Process()
        process.executableURL = binary
        let sink = FileHandle(forWritingAtPath: "/dev/null")
        process.standardOutput = sink
        process.standardError = sink
        try process.run()
        started.append(process)
        return process
    }

    private func cdhash(of url: URL) throws -> String {
        var code: SecStaticCode?
        XCTAssertEqual(SecStaticCodeCreateWithPath(url as CFURL, [], &code), errSecSuccess)
        return try XCTUnwrap(code.flatMap { BundleSigning.cdhash(of: $0) })
    }

    private func record(for binary: URL, build: Int, uid: UInt32? = nil) throws -> ClientPolicyRecord {
        let requirement = try XCTUnwrap(SigningRequirement.requirement(identifier: Fixtures.clientIdentifier, teamID: nil, cdhash: cdhash(of: binary)))
        return ClientPolicyRecord(requirement: requirement, uid: uid ?? self.uid, build: build)
    }

    /// Süreç imza açısından görünür olana kadar bekler ve kararı verir.
    private func decision(_ process: Process, _ record: ClientPolicyRecord) async -> ClientDecision {
        var result = ClientPolicy.evaluate(pid: process.processIdentifier, uid: uid, against: record)
        _ = await eventually {
            result = ClientPolicy.evaluate(pid: process.processIdentifier, uid: self.uid, against: record)
            return result != .denied(.codeNotFound)
        }
        return result
    }

    func testSameBinaryIsAccepted() async throws {
        let fixtures = Fixtures.shared
        let client = try start(fixtures.clientBuild5)
        let result = await decision(client, try record(for: fixtures.clientBuild5, build: 5))
        XCTAssertEqual(result, .allowed)
    }

    func testImpostorWithSameIdentifierIsRejectedByCdhash() async throws {
        let fixtures = Fixtures.shared
        let impostor = try start(fixtures.clientImpostor)
        let pinned = try record(for: fixtures.clientBuild5, build: 5)
        let result = await decision(impostor, pinned)
        XCTAssertEqual(result, .denied(.requirementFailed))

        // Yalnız kimliğe bakan şart sahteyi kabul ederdi: cdhash sabitlemesinin nedeni bu.
        let identifierOnly = ClientPolicyRecord(requirement: "identifier \"\(Fixtures.clientIdentifier)\"", uid: uid, build: 5)
        let weak = await decision(impostor, identifierOnly)
        XCTAssertEqual(weak, .allowed)
    }

    func testLowBuildNumberIsRejected() async throws {
        let fixtures = Fixtures.shared
        let old = try start(fixtures.clientBuild2)
        // Şart (cdhash) eski sürümle eşleşir; yine de kayıtlı derleme numarasından düşük olduğu için reddedilir.
        let oldRecord = try record(for: fixtures.clientBuild2, build: 5)
        let denied = await decision(old, oldRecord)
        XCTAssertEqual(denied, .denied(.buildTooLow))
        var sameBuild = oldRecord
        sameBuild.build = 2
        let allowed = await decision(old, sameBuild)
        XCTAssertEqual(allowed, .allowed)

        let current = try start(fixtures.clientBuild5)
        var strict = try record(for: fixtures.clientBuild5, build: 6)
        let tooNew = await decision(current, strict)
        XCTAssertEqual(tooNew, .denied(.buildTooLow))
        strict.build = 4
        let fine = await decision(current, strict)
        XCTAssertEqual(fine, .allowed)
    }

    func testUserMismatchIsRejected() async throws {
        let fixtures = Fixtures.shared
        let client = try start(fixtures.clientBuild5)
        let result = await decision(client, try record(for: fixtures.clientBuild5, build: 5, uid: uid + 1))
        XCTAssertEqual(result, .denied(.uidMismatch))
    }

    func testInvalidRequirementIsRejectedWithoutCrash() async throws {
        let client = try start(Fixtures.shared.clientBuild5)
        for text in ["", "identifier", "((", "identifier \"x\" and", "cdhash H\"zz\"", "anchor apple generic and ??"] {
            XCTAssertFalse(SigningRequirement.isValid(text), text)
            let result = ClientPolicy.evaluate(pid: client.processIdentifier, uid: uid, against: ClientPolicyRecord(requirement: text, uid: uid, build: 0))
            XCTAssertEqual(result, .denied(.invalidRequirement), text)
        }
        XCTAssertFalse(SigningRequirement.isValid(String(repeating: "a", count: 5000)))
        XCTAssertTrue(SigningRequirement.isValid("identifier \"com.example.x\" and cdhash H\"\(String(repeating: "ab", count: 20))\""))
    }

    func testRequirementBuilderRejectsInjection() {
        XCTAssertNil(SigningRequirement.requirement(identifier: "a\" or anchor apple or identifier \"b", teamID: nil, cdhash: nil))
        XCTAssertNil(SigningRequirement.requirement(identifier: "ok", teamID: "ABCDE12345\" or true", cdhash: nil))
        XCTAssertNil(SigningRequirement.requirement(identifier: "ok", teamID: nil, cdhash: "zz"))
        XCTAssertNil(SigningRequirement.requirement(identifier: "ok", teamID: nil, cdhash: String(repeating: "a", count: 39)))
        let good = SigningRequirement.requirement(identifier: "com.smtbcn.gateglance", teamID: "ABCDE12345", cdhash: String(repeating: "AB", count: 20))
        XCTAssertEqual(good, "identifier \"com.smtbcn.gateglance\" and anchor apple generic and certificate leaf[subject.OU] = \"ABCDE12345\" and cdhash H\"\(String(repeating: "ab", count: 20))\"")
        XCTAssertTrue(SigningRequirement.isValid(good!))
    }

    // MARK: Dosya

    func testPolicyFileLoading() throws {
        let file = root.paths.clientPolicyFile
        let owner = geteuid()
        XCTAssertNil(ClientPolicy.load(from: file, owner: owner), "dosya yok")

        let record = ClientPolicyRecord(requirement: "identifier \"x\"", uid: 501, build: 3)
        try ClientPolicy.write(record, to: file)
        XCTAssertEqual(ClientPolicy.load(from: file, owner: owner), record)
        var info = stat()
        XCTAssertEqual(stat(file.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)

        XCTAssertNil(ClientPolicy.load(from: file, owner: owner == 0 ? 1 : 0), "sahibi root olmayan dosya (üretim sahibi 0) reddedilir")

        chmod(file.path, 0o644)
        XCTAssertNil(ClientPolicy.load(from: file, owner: owner), "grup/herkese açık dosya reddedilir")
        chmod(file.path, 0o600)

        try Data("{bozuk".utf8).write(to: file)
        chmod(file.path, 0o600)
        XCTAssertNil(ClientPolicy.load(from: file, owner: owner), "bozuk dosya: herkes reddedilir")
    }
}
