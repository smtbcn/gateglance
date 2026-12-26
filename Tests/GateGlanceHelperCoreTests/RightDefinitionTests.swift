import Foundation
import Security
import XCTest
@testable import GateGlanceHelperCore

/// Hassas hakkın authorizationdb tanımını denetleyen saf işlev. Sözlükler elle ya da plist dönüşümüyle kurulur;
/// gerçek veritabanı yalnız okunur.
final class RightDefinitionTests: XCTestCase {
    private typealias Definition = SensitiveRightDefinition

    /// Kurulumun yazdığı tanım.
    private var installed: [String: Any] { Definition.propertyList }

    /// `AuthorizationRightGet`'in kullanıcı kurallarına eklediği anahtarlarla birlikte (değerler bu Mac'te okunanların biçiminde).
    private var asReadBack: [String: Any] {
        var definition = installed
        definition["authenticate-user"] = true
        definition["session-owner"] = false
        definition["tries"] = 10000
        definition["comment"] = "GateGlance hassas işlemleri"
        definition["created"] = 791_103_793.08
        definition["modified"] = 791_103_793.08
        definition["version"] = 0
        return definition
    }

    /// `security authorizationdb write` ile yazılıp geri okunan tanım. authd hakkı yazan programı kayda ekler:
    /// `identifier` o programın imza kimliği, `requirement` imza şartının metni (Security/OSX/authd/rule.c,
    /// `rule_copy_to_cfobject`). Biçim bu Mac'te programların yazdığı haklarda okunanla aynı.
    private var asWrittenBySecurity: [String: Any] {
        var definition = installed
        definition["created"] = 791_103_793.08
        definition["modified"] = 791_103_793.08
        definition["version"] = 0
        definition["identifier"] = "com.apple.security"
        definition["requirement"] = #"identifier "com.apple.security" and anchor apple"#
        definition["tries"] = 5
        definition["comment"] = "GateGlance hassas işlem onayı: yönetici doğrulaması, her işlemde ayrı."
        definition["session-owner"] = false
        definition["authenticate-user"] = true
        return definition
    }

    private func with(_ key: String, _ value: Any?, base: [String: Any]? = nil) -> [String: Any] {
        var definition = base ?? asReadBack
        definition[key] = value
        return definition
    }

    private func assertRefused(_ definition: [String: Any], _ message: String, line: UInt = #line) {
        XCTAssertFalse(Definition.isAcceptable(definition), message, line: line)
    }

    // MARK: Kabul

    /// Beklenen değerler sözleşmedir: kurulum betiği aynılarını yazar.
    func testExpectedValuesAreTheAgreedOnes() {
        XCTAssertEqual(Definition.expected, [
            "class": .string("user"),
            "group": .string("admin"),
            "shared": .bool(false),
            "timeout": .integer(0),
            "allow-root": .bool(false),
        ])
    }

    func testInstalledDefinitionIsAccepted() {
        XCTAssertTrue(Definition.isAcceptable(installed))
        XCTAssertTrue(Definition.isAcceptable(asReadBack), "sistemin eklediği varsayılanlar ve kayıt bilgileri tanımı bozmaz")
        XCTAssertTrue(Definition.isAcceptable(with("tries", 3)))
    }

    /// Plist'e yazılıp geri okunan tanım (veritabanının döndürdüğü CF tipleri) da kabul edilir: Bool ve sayı karışmaz.
    func testPropertyListRoundTripKeepsTypes() throws {
        let data = try PropertyListSerialization.data(fromPropertyList: asReadBack, format: .xml, options: 0)
        let back = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertTrue(Definition.isAcceptable(back))
        let text = String(decoding: try PropertyListSerialization.data(fromPropertyList: installed, format: .xml, options: 0), as: UTF8.self)
        XCTAssertTrue(text.contains("<key>timeout</key>\n\t<integer>0</integer>"), text)
        XCTAssertTrue(text.contains("<key>shared</key>\n\t<false/>"), text)
    }

    /// Kurulum betiği hakkı `/usr/bin/security` ile yazar. Yazan programın kaydı reddedilseydi kurulu hak hiç kullanılamazdı.
    func testDefinitionWrittenBySecurityToolIsAccepted() throws {
        XCTAssertTrue(Definition.isAcceptable(asWrittenBySecurity), "sözlük")
        let data = try PropertyListSerialization.data(fromPropertyList: asWrittenBySecurity, format: .xml, options: 0)
        let back = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertTrue(Definition.isAcceptable(back), "plist'ten okunmuş hâli (CF tipleri)")
        let binary = try PropertyListSerialization.data(fromPropertyList: asWrittenBySecurity, format: .binary, options: 0)
        let backBinary = try XCTUnwrap(PropertyListSerialization.propertyList(from: binary, format: nil) as? [String: Any])
        XCTAssertTrue(Definition.isAcceptable(backBinary), "ikili plist'ten okunmuş hâli")
    }

    /// Yazan programın değeri zorunlu tutulmaz: başka araçla yazılmış ya da boş metin de geçer, alanlar hiç olmayabilir.
    func testWriterFieldsAcceptAnyText() {
        for value in ["com.example.baska", "", "iki\nsatır"] {
            XCTAssertTrue(Definition.isAcceptable(with("identifier", value, base: asWrittenBySecurity)), "identifier '\(value)'")
            XCTAssertTrue(Definition.isAcceptable(with("requirement", value, base: asWrittenBySecurity)), "requirement '\(value)'")
        }
        XCTAssertTrue(Definition.isAcceptable(with("identifier", nil, base: with("requirement", nil, base: asWrittenBySecurity))))
    }

    /// Bu Mac'te bir programın yazdığı gerçek hak (salt okuma): yazar alanları değer ve CF tipleriyle kopyalanınca tanım
    /// kabul edilir; authd'nin döndürdüğü anahtarların hepsi kuralın bildiği anahtarlardır. Böyle hak yoksa atlanır.
    func testWriterFieldsFromRealProgramWrittenRightAreAccepted() throws {
        let candidates = ["com.apple.dt.instruments.process.analysis", "com.apple.dt.instruments.process.kill"]
        let found = candidates.lazy.compactMap { Definition.current(of: $0) }.first { $0["identifier"] != nil && $0["requirement"] != nil }
        guard let real = found else { throw XCTSkip("bu Mac'te identifier/requirement taşıyan program hakkı yok") }
        var definition = installed
        for key in ["identifier", "requirement", "created", "modified", "version"] { definition[key] = real[key] }
        XCTAssertTrue(Definition.isAcceptable(definition))
        let known = Set(Definition.expected.keys).union(Definition.systemDefaults.keys).union(Definition.metadataKeys)
            .union(["identifier", "requirement", "tries"])
        XCTAssertEqual(Set(real.keys).subtracting(known), [], "authd'nin döndürdüğü bilinmeyen anahtar")
    }

    // MARK: Ret

    func testMissingDefinitionIsRefused() {
        XCTAssertFalse(Definition.isAcceptable(nil))
        XCTAssertFalse(Definition.isAcceptable([:]))
    }

    /// Eksik anahtar varsayılana bırakılmaz: eksik `timeout` ya da `shared` da güvenli sayılmaz.
    func testEveryMissingExpectedKeyIsRefused() {
        for key in ["class", "group", "shared", "timeout", "allow-root"] {
            assertRefused(with(key, nil), "eksik: \(key)")
            assertRefused(with(key, nil, base: installed), "kurulum tanımında eksik: \(key)")
        }
    }

    func testSharedTrueIsRefused() {
        assertRefused(with("shared", true), "shared true")
    }

    func testNonZeroTimeoutIsRefused() {
        for timeout in [1, 30, 300, 2_147_483_647, -1] {
            assertRefused(with("timeout", timeout), "timeout \(timeout)")
        }
    }

    func testAllowRootTrueIsRefused() {
        assertRefused(with("allow-root", true), "allow-root true")
    }

    func testOtherClassOrGroupIsRefused() {
        for value in ["rule", "allow", "deny", "evaluate-mechanisms", "User", ""] {
            assertRefused(with("class", value), "class \(value)")
        }
        for value in ["staff", "wheel", "everyone", "Admin", ""] {
            assertRefused(with("group", value), "group \(value)")
        }
    }

    /// `false` ile `0`, `"0"` ile `0` aynı sayılmaz; kesirli sayı da tam sayı yerine geçmez.
    func testWrongTypesAreRefused() {
        let cases: [(String, Any)] = [
            ("shared", 0), ("shared", "false"),
            ("timeout", false), ("timeout", "0"), ("timeout", 0.0),
            ("allow-root", 0), ("allow-root", "false"),
            ("class", 1), ("class", ["user"]),
            ("group", ["admin"]), ("group", true),
        ]
        for (key, value) in cases {
            assertRefused(with(key, value), "\(key) = \(value) (\(type(of: value)))")
        }
    }

    /// Kuralın sonucunu değiştirebilen ya da bilinmeyen anahtar: reddedilir.
    func testExtraKeysAreRefused() {
        let cases: [(String, Any)] = [
            ("rule", ["allow"]), ("k-of-n", 1), ("mechanisms", ["builtin:authenticate"]),
            ("entitled", true), ("entitled-group", true), ("vpn-entitled-group", true),
            ("extract-password", true), ("password-only", true), ("require-apple-signed", true),
            ("default-prompt", ["": "Başka bir onay metni"]), ("default-button", ["": "Tamam"]),
            ("Identifier", "com.apple.security"), ("bilinmeyen", "x"),
        ]
        for (key, value) in cases {
            assertRefused(with(key, value), "fazladan: \(key)")
            assertRefused(with(key, value, base: asWrittenBySecurity), "security ile yazılmış tanımda fazladan: \(key)")
        }
    }

    /// `identifier` ve `requirement` yalnız metin olabilir: authd şartı `SecRequirementCopyString` ile metne çevirip döndürür.
    func testWriterFieldsWithWrongTypeAreRefused() {
        let wrong: [Any] = [Data([0xfa, 0xde, 0x0c, 0x00]), 1, 0, true, false, 1.5, ["com.apple.security"], ["a": "b"], Date()]
        for value in wrong {
            assertRefused(with("identifier", value, base: asWrittenBySecurity), "identifier \(type(of: value))")
            assertRefused(with("requirement", value, base: asWrittenBySecurity), "requirement \(type(of: value))")
        }
    }

    /// Sistemin eklediği anahtarlar yalnız varsayılan (güvenli) değerleriyle kabul edilir.
    func testSystemDefaultKeysOnlyWithSafeValues() {
        assertRefused(with("authenticate-user", false), "authenticate-user false")
        assertRefused(with("authenticate-user", 1), "authenticate-user 1")
        assertRefused(with("session-owner", true), "session-owner true")
        for tries: Any in [0, -1, "10000", true] {
            assertRefused(with("tries", tries), "tries \(tries)")
        }
    }

    /// Gerçek veritabanından (salt okuma) bilinen sistem hakları: biri paylaşılan, ikisi süreli; hiçbiri kabul edilmez.
    func testRealSystemRightsAreRefused() {
        for name in ["system.preferences", "system.privilege.admin", "system.install.apple-software"] {
            let definition = Definition.current(of: name)
            XCTAssertNotNil(definition, "\(name) okunamadı")
            XCTAssertFalse(Definition.isAcceptable(definition), name)
        }
        XCTAssertNil(Definition.current(of: "com.smtbcn.gateglance.olmayan-hak"))
    }
}
