import Darwin
import Security
import XCTest
@testable import GateGlanceCore
@testable import GateGlanceHelperCore

/// `client.json` kararı ve cdhash sabitlemesinin neyi kapsadığı. Bağlantı kabul edilirken süreç ölçülmez: karar yalnız
/// kayda ve kullanıcı numarasına bakar, asıl zorlama `setCodeSigningRequirement` ile her iletide denetim belirtecine göre
/// yapılır. Burada ölçümler testin kendisinde (ad-hoc imzalı fikstürlerle) yapılır; kullanıcının Developer ID kimliği
/// hiçbir yerde kullanılmaz.
final class ClientPolicyTests: XCTestCase {
    var root: TestRoot!
    var started: [Process] = []
    let uid = UInt32(getuid())
    let someHash = String(repeating: "ab", count: 20)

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

    private func pinned(to binary: URL) throws -> String {
        let hash = try XCTUnwrap(TestSigning.cdhash(of: binary))
        return try XCTUnwrap(SigningRequirement.requirement(identifier: Fixtures.clientIdentifier, teamID: nil, cdhash: hash))
    }

    // MARK: cdhash sabitlemesi neyi kapsar

    func testPinnedRequirementCoversOnlyThatBinary() async throws {
        let fixtures = Fixtures.shared
        let requirement = try pinned(to: fixtures.clientBuild5)
        XCTAssertTrue(TestSigning.binary(fixtures.clientBuild5, satisfies: requirement))
        let genuine = try start(fixtures.clientBuild5)
        let genuineVerdict = await TestSigning.eventualProcess(genuine.processIdentifier, satisfies: requirement)
        XCTAssertEqual(genuineVerdict, true)

        // Aynı kimlikle imzalanmış sahte ikili cdhash yüzünden reddedilir; yalnız kimliğe bakan şart onu kabul ederdi.
        let impostor = try start(fixtures.clientImpostor)
        let impostorVerdict = await TestSigning.eventualProcess(impostor.processIdentifier, satisfies: requirement)
        XCTAssertEqual(impostorVerdict, false)
        let weak = await TestSigning.eventualProcess(impostor.processIdentifier, satisfies: "identifier \"\(Fixtures.clientIdentifier)\"")
        XCTAssertEqual(weak, true, "cdhash sabitlemesinin nedeni: kimlik tek başına sahteyi geçirir")
    }

    /// Bağlantıda derleme numarası artık denetlenmiyor; güvenlik karşılığı yoktu: kayıtlı derlemenin cdhash'ine
    /// sabitlenmiş şartı eski derleme (aynı kimlik, aynı imza türü) zaten sağlamaz. Derleme numarası eski sürümü
    /// yalnız sürüm tanıtmada reddeder (`VersionRegistrar`, `RegistrarTests`).
    func testOldBuildIsAlreadyRejectedByCdhash() async throws {
        let fixtures = Fixtures.shared
        let registered = try pinned(to: fixtures.clientBuild5)
        XCTAssertFalse(TestSigning.binary(fixtures.clientBuild2, satisfies: registered), "eski derleme diskte şartı sağlamamalı")
        let old = try start(fixtures.clientBuild2)
        let verdict = await TestSigning.eventualProcess(old.processIdentifier, satisfies: registered)
        XCTAssertEqual(verdict, false, "çalışan eski derleme şartı sağlamamalı")

        // Karar derleme numarasına bakmaz: kayıttaki sayı ne olursa olsun yalnız şart ve kullanıcı belirler.
        for build in [0, 2, 5, Int.max] {
            let record = ClientPolicyRecord(requirement: registered, uid: uid, build: build)
            XCTAssertEqual(ClientPolicy.decide(record, effectiveUID: uid_t(uid)), .allowed, "build \(build)")
        }
    }

    // MARK: Karar (süreç ölçmeden)

    func testDecisionNeedsRecordValidPinnedRequirementAndSameUser() throws {
        let canonical = try XCTUnwrap(SigningRequirement.requirement(identifier: Fixtures.clientIdentifier, teamID: nil, cdhash: someHash))
        let withTeam = try XCTUnwrap(SigningRequirement.requirement(identifier: "com.smtbcn.gateglance", teamID: "ABCDE12345", cdhash: someHash))
        XCTAssertEqual(ClientPolicy.decide(nil, effectiveUID: uid_t(uid)), .denied(.missingRecord))
        XCTAssertEqual(ClientPolicy.decide(ClientPolicyRecord(requirement: canonical, uid: uid, build: 1), effectiveUID: uid_t(uid)), .allowed)
        XCTAssertEqual(ClientPolicy.decide(ClientPolicyRecord(requirement: withTeam, uid: uid, build: 1), effectiveUID: uid_t(uid)), .allowed)
        XCTAssertEqual(
            ClientPolicy.decide(ClientPolicyRecord(requirement: canonical, uid: uid + 1, build: 1), effectiveUID: uid_t(uid)),
            .denied(.uidMismatch)
        )
    }

    /// cdhash içermeyen ya da cdhash'i bağlaç dışında bırakan şart kabul edilmez: böyle bir şart aynı kimlikle
    /// imzalanmış sahte ya da eski uygulamayı da geçirir.
    func testRequirementWithoutPinnedCdhashIsRefused() {
        let hash = someHash
        let cases = [
            "identifier \"\(Fixtures.clientIdentifier)\"",
            "anchor apple",
            "identifier \"com.smtbcn.gateglance\" and anchor apple generic and certificate leaf[subject.OU] = \"ABCDE12345\"",
            "identifier \"x\" or cdhash H\"\(hash)\"",
            "cdhash H\"\(hash)\" or anchor apple",
            "(identifier \"x\" and cdhash H\"\(hash)\") or anchor apple",
            "identifier \"x\" and cdhash H\"\(hash.uppercased())\"",
            "identifier \"x\" and cdhash H\"\(hash)\" and anchor apple",
            "cdhash H\"\(hash)\"",
            "identifier \"x\" and  cdhash H\"\(hash)\"",
        ]
        for text in cases {
            XCTAssertFalse(SigningRequirement.isPinned(text), text)
            let record = ClientPolicyRecord(requirement: text, uid: uid, build: 0)
            let decision = ClientPolicy.decide(record, effectiveUID: uid_t(uid))
            XCTAssertNotEqual(decision, .allowed, text)
        }
        XCTAssertEqual(
            ClientPolicy.decide(ClientPolicyRecord(requirement: "identifier \"x\"", uid: uid, build: 0), effectiveUID: uid_t(uid)),
            .denied(.requirementNotPinned)
        )
        XCTAssertTrue(SigningRequirement.isPinned("identifier \"x\" and cdhash H\"\(hash)\""))
    }

    func testInvalidRequirementIsRefusedWithoutCrash() {
        for text in ["", "identifier", "((", "identifier \"x\" and", "cdhash H\"zz\"", "anchor apple generic and ??"] {
            XCTAssertFalse(SigningRequirement.isValid(text), text)
            XCTAssertFalse(SigningRequirement.isPinned(text), text)
            let decision = ClientPolicy.decide(ClientPolicyRecord(requirement: text, uid: uid, build: 0), effectiveUID: uid_t(uid))
            XCTAssertEqual(decision, .denied(.invalidRequirement), text)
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
        XCTAssertTrue(SigningRequirement.isPinned(good!))
    }

    /// Kurulum betiğinin yazdığı biçim (scripts/yardimci-kur.sh, REQUIREMENT) sabitlenmiş sayılır.
    func testInstallScriptRequirementFormatsArePinned() {
        let hash = someHash
        XCTAssertTrue(SigningRequirement.isPinned("identifier \"com.smtbcn.gateglance\" and cdhash H\"\(hash)\""))
        XCTAssertTrue(SigningRequirement.isPinned(
            "identifier \"com.smtbcn.gateglance\" and anchor apple generic and certificate leaf[subject.OU] = \"ABCDE12345\" and cdhash H\"\(hash)\""
        ))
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
