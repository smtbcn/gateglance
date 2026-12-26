import XCTest
@testable import GateGlanceCore

final class SSHWireTests: XCTestCase {
    func testCredentialActionsMustMatchRawBytes() throws {
        let wire = WireCredentialChanges(password: .set, privateKey: .remove, passphrase: .keep)
        let changes = try wire.changes(password: Secret("x"), privateKey: nil, passphrase: nil)
        guard case .set(let secret) = changes.password, case .remove = changes.privateKey, case .keep = changes.passphrase else {
            return XCTFail("\(changes)")
        }
        XCTAssertEqual(secret.revealed(), "x")

        let mismatches: [(WireCredentialChanges, Secret?, Secret?, Secret?, SSHField)] = [
            (WireCredentialChanges(password: .set), nil, nil, nil, .password),
            (WireCredentialChanges(password: .keep), Secret("x"), nil, nil, .password),
            (WireCredentialChanges(privateKey: .remove), nil, Secret("x"), nil, .privateKey),
            (WireCredentialChanges(passphrase: .keep), nil, nil, Secret("x"), .passphrase),
        ]
        for (wire, password, key, passphrase, field) in mismatches {
            XCTAssertThrowsError(try wire.changes(password: password, privateKey: key, passphrase: passphrase)) {
                guard case .invalid(let errors)? = $0 as? SSHServiceError else { return XCTFail("\($0)") }
                XCTAssertEqual(Array(errors.keys), [field])
            }
        }
    }

    func testSetupIncompleteSaysTheSameAsTheVPNSide() {
        XCTAssertEqual(SSHServiceError.setupIncomplete.message, "Kurulum eksik: sistem onayı tanımlı değil. Yardımcıyı yeniden kurun.")
        XCTAssertEqual(SSHServiceError.setupIncomplete.message, VPNServiceError.setupIncomplete.message)
        XCTAssertEqual(SSHPresentation.failureText(SSHServiceError.setupIncomplete, action: .setMode), SSHServiceError.setupIncomplete.message)
    }

    func testServiceErrorsSurviveTheWire() throws {
        let errors: [SSHServiceError] = [
            .invalid([.alias: "a", .hostKeys: "b"]), .notFound, .aliasInUse, .secretMissing, .accessDenied,
            .authorizationRequired, .setupIncomplete, .vaultUnavailable, .helperUnavailable,
        ]
        for error in errors {
            let data = try JSONEncoder().encode(Reply<Empty>(error: WireError(ssh: error)))
            XCTAssertThrowsError(try Reply<Empty>.decodeSSH(data)) { XCTAssertEqual($0 as? SSHServiceError, error) }
        }
        XCTAssertThrowsError(try Reply<Empty>.decodeSSH(Data("bozuk".utf8))) { XCTAssertEqual($0 as? SSHServiceError, .helperUnavailable) }
        let unknown = try JSONEncoder().encode(Reply<Empty>(error: WireError(code: "bilinmeyen", message: "x")))
        XCTAssertThrowsError(try Reply<Empty>.decodeSSH(unknown)) { XCTAssertEqual($0 as? SSHServiceError, .helperUnavailable) }
    }

    func testRegistrationErrorCodesMapToClientErrors() throws {
        let codes: [(String, HelperRegistrationError)] = [
            ("disabledForAdHoc", .disabledForAdHoc), ("invalidBundle", .invalidBundle), ("buildTooLow", .buildTooLow),
            ("ownerMismatch", .ownerMismatch), ("authorizationRequired", .authorizationRequired),
            ("setupIncomplete", .setupIncomplete), ("storage", .storage), ("busy", .busy), ("bilinmeyen", .helperUnavailable),
        ]
        for (code, expected) in codes {
            let data = try JSONEncoder().encode(Reply<Empty>(error: WireError(code: code, message: "yardımcı metni")))
            guard case .failure(let error) = HelperRegistrationClient.decode(data) else { return XCTFail(code) }
            XCTAssertEqual(error as? HelperRegistrationError, expected, code)
        }
        guard case .success = HelperRegistrationClient.decode(try JSONEncoder().encode(Reply(value: Empty()))) else { return XCTFail() }
        guard case .failure = HelperRegistrationClient.decode(Data("{}".utf8)) else { return XCTFail("boş zarf başarı sayılmamalı") }
        let all: [HelperRegistrationError] = [
            .disabledForAdHoc, .invalidBundle, .buildTooLow, .ownerMismatch, .authorizationRequired, .setupIncomplete,
            .storage, .busy, .timedOut, .helperNotTrusted, .helperUnavailable,
        ]
        for error in all { XCTAssertFalse(error.message.isEmpty) }
        XCTAssertEqual(Set(all.map(\.message)).count, all.count, "her hatanın kendi iletisi olmalı")
    }

    func testHelperRequirementIsTeamAndHelperIdentifier() throws {
        let requirement = try XCTUnwrap(HelperRegistrationClient.helperRequirement(teamID: "ABCDE12345"))
        XCTAssertEqual(
            requirement,
            "identifier \"com.smtbcn.gateglance.helper\" and anchor apple generic and certificate leaf[subject.OU] = \"ABCDE12345\""
        )
        XCTAssertTrue(SigningRequirement.isValid(requirement))
        XCTAssertNil(HelperRegistrationClient.helperRequirement(teamID: "kısa"))
        XCTAssertNil(HelperRegistrationClient(helperRequirement: "((("), "geçersiz şart metniyle istemci kurulmamalı")
        XCTAssertNil(HelperRegistrationClient(helperRequirement: ""))
    }
}
