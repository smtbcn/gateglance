import Darwin
import Foundation
import XCTest
@testable import GateGlanceCore
@testable import GateGlanceHelperCore

/// Yardımcı ikilisinin salt okunur hak denetimi kipleri: argüman ayrıştırma, sonuç kodları ve dosyadan okuma.
/// Gerçek authorizationdb'ye yazılmaz; dosyalar testin kendi geçici klasöründedir.
final class RightCheckTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        let base = URL(fileURLWithPath: ProcessPaths.resolved(NSTemporaryDirectory()), isDirectory: true)
        directory = base.appendingPathComponent("gg-helper-test-hak-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    /// `security authorizationdb read` çıktısının biçimi: betiğin yazdığı tanım + authd'nin eklediği alanlar.
    private var readBack: [String: Any] {
        var definition = SensitiveRightDefinition.propertyList
        definition["authenticate-user"] = true
        definition["session-owner"] = false
        definition["tries"] = 5
        definition["comment"] = "GateGlance hassas işlem onayı"
        definition["created"] = 791_103_793.08
        definition["modified"] = 791_103_793.08
        definition["version"] = 0
        definition["identifier"] = "com.apple.security"
        definition["requirement"] = #"identifier "com.apple.security" and anchor apple"#
        return definition
    }

    private func write(_ object: Any, _ name: String, format: PropertyListSerialization.PropertyListFormat = .xml) throws -> String {
        let url = directory.appendingPathComponent(name)
        try PropertyListSerialization.data(fromPropertyList: object, format: format, options: 0).write(to: url)
        return url.path
    }

    private func writeRaw(_ data: Data, _ name: String) throws -> String {
        let url = directory.appendingPathComponent(name)
        try data.write(to: url)
        return url.path
    }

    // MARK: Argümanlar

    func testNoArgumentsIsServiceMode() {
        XCTAssertEqual(HelperCommand.parse([]), .service)
    }

    func testCheckModesAreRecognised() {
        XCTAssertEqual(HelperCommand.parse(["--hak-denetle"]), .checkInstalledRight)
        XCTAssertEqual(HelperCommand.parse(["--hak-denetle-dosya", "/a b/hak.plist"]), .checkRightFile("/a b/hak.plist"))
    }

    /// Başka hiçbir biçim kabul edilmez: fazladan argüman, eksik yol, boş yol, bilinmeyen seçenek.
    func testEverythingElseIsInvalid() {
        let cases: [[String]] = [
            ["--hak-denetle", "x"], ["--hak-denetle", "--hak-denetle"], ["--hak-denetle-dosya"], ["--hak-denetle-dosya", ""],
            ["--hak-denetle-dosya", "/a", "/b"], ["--hak-denetle-dosya", "/a", "--hak-denetle"], ["/a", "--hak-denetle-dosya"],
            ["--HAK-DENETLE"], ["--hak-denetle="], ["-h"], ["--help"], ["--test"], [""],
        ]
        for arguments in cases {
            XCTAssertEqual(HelperCommand.parse(arguments), .invalid, "\(arguments)")
        }
    }

    /// Kurulum betiği bu sayılara göre durur; değişirse betik de değişmeli.
    func testExitCodesAreDistinctAndAgreed() {
        XCTAssertEqual(RightCheckResult.acceptable.exitCode, 0)
        XCTAssertEqual(RightCheckResult.missing.exitCode, 3)
        XCTAssertEqual(RightCheckResult.unacceptable.exitCode, 4)
        XCTAssertEqual(HelperCommand.usageExitCode, 64)
        XCTAssertEqual(HelperCommand.notRootExitCode, 78)
    }

    // MARK: Kurulu hak (okuyucu verilerek)

    func testInstalledCheckReadsTheSensitiveRightAndMapsResult() {
        var asked: [String] = []
        XCTAssertEqual(RightCheck.installed { asked.append($0); return self.readBack }, .acceptable)
        XCTAssertEqual(asked, [HelperServiceNames.sensitiveRight])
        XCTAssertEqual(RightCheck.installed { _ in nil }, .missing)
        var loose = readBack
        loose["mechanisms"] = ["builtin:authenticate"]
        XCTAssertEqual(RightCheck.installed { _ in loose }, .unacceptable)
        XCTAssertEqual(RightCheck.installed { _ in [:] }, .unacceptable, "boş tanım 'yok' değil, uygun değil")
    }

    /// Gerçek veritabanından salt okuma: olmayan hak "tanım yok", başka bir sistem hakkı "uygun değil".
    func testInstalledCheckAgainstRealDatabaseIsReadOnly() {
        XCTAssertEqual(RightCheck.installed(right: "com.smtbcn.gateglance.olmayan-hak"), .missing)
        XCTAssertEqual(RightCheck.installed(right: "system.preferences"), .unacceptable)
    }

    // MARK: Dosyadan

    func testFileWithAcceptedDefinition() throws {
        XCTAssertEqual(RightCheck.file(atPath: try write(readBack, "xml.plist")), .acceptable)
        XCTAssertEqual(RightCheck.file(atPath: try write(readBack, "ikili.plist", format: .binary)), .acceptable)
    }

    /// Betiğin denetiminden (beş alan) geçip yardımcının kuralından kalan tanım.
    func testFileWithExtraMechanismsIsUnacceptable() throws {
        var definition = readBack
        definition["mechanisms"] = ["builtin:authenticate"]
        XCTAssertEqual(RightCheck.file(atPath: try write(definition, "mekanizma.plist")), .unacceptable)
        definition = readBack
        definition["requirement"] = Data([0xfa, 0xde])
        XCTAssertEqual(RightCheck.file(atPath: try write(definition, "veri.plist")), .unacceptable)
    }

    func testMissingFileIsMissingDefinition() {
        XCTAssertEqual(RightCheck.file(atPath: directory.appendingPathComponent("yok.plist").path), .missing)
    }

    func testNonDictionaryOrGarbageIsUnacceptable() throws {
        XCTAssertEqual(RightCheck.file(atPath: try write(["class", "user"], "dizi.plist")), .unacceptable)
        XCTAssertEqual(RightCheck.file(atPath: try writeRaw(Data("bu bir plist değil {".utf8), "bozuk.plist")), .unacceptable)
        XCTAssertEqual(RightCheck.file(atPath: try writeRaw(Data(), "bos.plist")), .unacceptable)
        XCTAssertEqual(RightCheck.file(atPath: try write([String: Any](), "bos-sozluk.plist")), .unacceptable)
    }

    /// Geçerli tanım bile boyut sınırını aşıyorsa okunmadan reddedilir.
    func testOversizedFileIsUnacceptableEvenIfValid() throws {
        var definition = readBack
        definition["comment"] = String(repeating: "a", count: RightCheck.fileSizeLimit)
        let path = try write(definition, "buyuk.plist")
        XCTAssertTrue(SensitiveRightDefinition.isAcceptable(definition), "içerik geçerli; ret yalnız boyuttan")
        XCTAssertEqual(RightCheck.file(atPath: path), .unacceptable)
        XCTAssertEqual(RightCheck.file(atPath: path, sizeLimit: 1024 * 1024), .acceptable)
    }

    /// Simge bağı izlenmez (geçerli dosyaya işaret etse de); klasör ve FIFO düz dosya değildir, FIFO'da beklenmez.
    func testSymlinkDirectoryAndFifoAreUnacceptable() throws {
        let target = try write(readBack, "gercek.plist")
        let link = directory.appendingPathComponent("bag.plist").path
        XCTAssertEqual(symlink(target, link), 0)
        XCTAssertEqual(RightCheck.file(atPath: link), .unacceptable)
        XCTAssertEqual(RightCheck.file(atPath: directory.path), .unacceptable)
        let fifo = directory.appendingPathComponent("fifo").path
        XCTAssertEqual(mkfifo(fifo, 0o600), 0)
        let started = Date()
        XCTAssertEqual(RightCheck.file(atPath: fifo), .unacceptable)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2, "FIFO açılırken beklenmemeli")
        XCTAssertEqual(RightCheck.file(atPath: "/dev/zero"), .unacceptable)
    }

    /// Denetim dosyayı değiştirmez.
    func testFileCheckDoesNotModifyTheFile() throws {
        let path = try write(readBack, "degismez.plist")
        let before = try Data(contentsOf: URL(fileURLWithPath: path))
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        _ = RightCheck.file(atPath: path)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), before)
        let after = try FileManager.default.attributesOfItem(atPath: path)
        XCTAssertEqual(after[.modificationDate] as? Date, attributes[.modificationDate] as? Date)
        XCTAssertEqual(after[.posixPermissions] as? Int, attributes[.posixPermissions] as? Int)
    }
}
