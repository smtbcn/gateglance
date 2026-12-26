import Darwin
import Foundation
import XCTest
@testable import GateGlanceCore
@testable import GateGlanceSSH

/// İçe aktarma: geçici HOME, gerçek `ssh -G`, `ssh-keygen -F`, `ssh-keyscan` ve 127.0.0.1'deki geçici `sshd`.
/// Gerçek `~/.ssh` okunmaz; `Include` yolları mutlaktır (ssh göreli yolu gerçek ev klasörüne göre açardı).
final class SSHImporterTests: XCTestCase {
    private var root: URL!
    private var home: URL!
    private var ssh: URL!
    private var work: String!

    override func setUpWithError() throws {
        try TestSSHD.shared.require()  // gözlemci ana iş parçacığında kaydedilmeli
        root = try makeShortTempDirectory("ggimp")
        home = root.appendingPathComponent("h")
        ssh = home.appendingPathComponent(".ssh")
        work = root.appendingPathComponent("w").path
        try FileManager.default.createDirectory(at: ssh, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func importer() -> SSHHomeImporter { SSHHomeImporter(home: home.path, workDirectory: work, confineToHome: true) }

    private func write(_ text: String, _ name: String, mode: mode_t = 0o600) throws {
        let path = ssh.appendingPathComponent(name).path
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: path, atomically: true, encoding: .utf8)
        chmod(path, mode)
    }

    /// ~/.ssh altındaki her dosyanın baytı, izni ve değişiklik zamanı; adlar dahil.
    private func fingerprintOfTree() throws -> [String: String] {
        var result: [String: String] = [:]
        let enumerator = FileManager.default.enumerator(atPath: ssh.path)
        while let name = enumerator?.nextObject() as? String {
            let path = ssh.path + "/" + name
            var info = stat()
            guard lstat(path, &info) == 0 else { continue }
            let data = (info.st_mode & S_IFMT) == S_IFREG ? (try? Data(contentsOf: URL(fileURLWithPath: path))) ?? Data() : Data()
            result[name] = "\(info.st_mode) \(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec) \(data.base64EncodedString())"
        }
        return result
    }

    // MARK: Host adları

    func testHostNameParsing() {
        let text = """
        # >>> GateGlance >>> (uygulama yönetir; elle değiştirmeyin)
        Match exec "x"
          Include "/x/%n.conf"
        Host gizli-blok
        # <<< GateGlance <<<
        Host web-1 db.example.com   # açıklama
          HostName 10.0.0.1
        Host *
        Host *.example.com !izin web-? -tehlikeli "tırnaklı ad" kullanici@ad
        Match host web-1
          User x
        host=kucuk-harf
        Include ek/*.conf
        """
        let parsed = SSHConfigHosts.parse(text)
        XCTAssertEqual(parsed.hosts, ["web-1", "db.example.com", "kucuk-harf"])
        XCTAssertEqual(parsed.includes, ["ek/*.conf"])
        XCTAssertFalse(parsed.hosts.contains("gizli-blok"), "GateGlance bloğu atlanır")
    }

    func testIncludesAreFollowedWithGlobDepthAndConfinement() throws {
        try write("Host ana\nInclude ek/*.conf\nInclude \(root.path)/dis/dis.conf\n", "config")
        try write("Host ek-1\nInclude ek/ic.conf\n", "ek/a.conf")
        try write("Host ek-2 ek-1\n", "ek/b.conf")
        try write("Host ic\nInclude ek/a.conf\n", "ek/ic.conf")  // döngü: tekrar ziyaret sınırı
        try FileManager.default.createDirectory(at: root.appendingPathComponent("dis"), withIntermediateDirectories: true)
        try "Host disarida\n".write(to: root.appendingPathComponent("dis/dis.conf"), atomically: true, encoding: .utf8)
        let names = SSHConfigHosts.names(configPath: ssh.path + "/config", home: home.path, confineToHome: true)
        XCTAssertEqual(names, ["ana", "ek-1", "ic", "ek-2"], "ev klasörü dışındaki dosya deneme kipinde izlenmez; tekrarsız")
        let open = SSHConfigHosts.names(configPath: ssh.path + "/config", home: home.path, confineToHome: false)
        XCTAssertTrue(open.contains("disarida"))
    }

    func testHugeConfigIsBounded() throws {
        let many = (0..<2000).map { "Host h\($0)" }.joined(separator: "\n")
        try write(many, "config")
        XCTAssertEqual(SSHConfigHosts.names(configPath: ssh.path + "/config", home: home.path, confineToHome: true).count, SSHConfigHosts.maxNames)
        let big = String(repeating: "#", count: SSHConfigHosts.maxFileBytes + 10)
        try write(big + "\nHost gizli\n", "config")
        XCTAssertTrue(SSHConfigHosts.names(configPath: ssh.path + "/config", home: home.path, confineToHome: true).isEmpty, "boyut sınırı")
    }

    // MARK: Çözüm (gerçek ssh -G)

    func testListCandidatesResolvesWithRealSSHAndIgnoresConnectorBlock() async throws {
        let marker = root.appendingPathComponent("calisti").path
        let fakeGG = root.appendingPathComponent("gg-ssh-sahte").path
        try "#!/bin/sh\ntouch '\(marker)'\nexit 0\n".write(toFile: fakeGG, atomically: true, encoding: .utf8)
        chmod(fakeGG, 0o755)
        let runDirectory = root.appendingPathComponent("run").path
        let block = try SSHConfigBuilder.connectorBlock(ggSSHPath: fakeGG, runDirectory: runDirectory)
        try write(block + """
        Host dev
          HostName sunucu1.example.com
          Port 2222
          User ali
          IdentityFile \(ssh.path)/id_dev
        Host atlama
          HostName ic.example.com
          ProxyJump kapi.example.com
        Host dev-sablon-*
        """, "config")
        try write("anahtar", "id_dev")

        // Olumlu denetim: blok kopyasız çalışsaydı sahte gg-ssh çalışırdı.
        let direct = Shell.run("/usr/bin/ssh", ["-G", "-F", ssh.path + "/config", "--", "dev"], environment: ["PATH": "/usr/bin:/bin", "HOME": home.path])
        XCTAssertEqual(direct.status, 0, direct.output)
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker), "denetimin kendisi: Match exec çalışıyor")
        try FileManager.default.removeItem(atPath: marker)

        let before = try fingerprintOfTree()
        let listing = await importer().listCandidates()
        XCTAssertNil(listing.problem)
        XCTAssertEqual(listing.candidates.map(\.name), ["dev", "atlama"])
        let dev = listing.candidates[0]
        XCTAssertEqual([dev.host, String(dev.port), dev.user], ["sunucu1.example.com", "2222", "ali"])
        XCTAssertEqual(dev.identityFile, ssh.path + "/id_dev")
        XCTAssertNotNil(listing.candidates[1].unsupportedReason, "ProxyJump desteklenmez")
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker), "bağlayıcı bloğu çalışmadı (gg-ssh araya girmedi)")
        XCTAssertEqual(try fingerprintOfTree(), before, "~/.ssh bayt bayt aynı")
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: work)) ?? [], [], "geçici ayar kopyası silindi")
    }

    func testMissingConfigAndNoHostsGiveReasons() async throws {
        var listing = await importer().listCandidates()
        XCTAssertTrue(listing.candidates.isEmpty)
        XCTAssertNotNil(listing.problem)
        try write("Host *\n  User x\n", "config")
        listing = await importer().listCandidates()
        XCTAssertTrue(listing.candidates.isEmpty)
        XCTAssertNotNil(listing.problem)
    }

    // MARK: Parmak izi (gerçek sshd ve ssh-keyscan)

    private func candidate(alias: String? = nil) -> SSHImportCandidate {
        SSHImportCandidate(name: "dev", host: "127.0.0.1", port: TestSSHD.shared.port, user: NSUserName(), hostKeyAlias: alias,
                           knownHostsFiles: [ssh.path + "/known_hosts"])
    }

    private var knownName: String { "[127.0.0.1]:\(TestSSHD.shared.port)" }

    func testInspectionAgainstKnownHosts() async throws {
        let sshd = TestSSHD.shared
        let importer = importer()

        // known_hosts yok: onay gerekir (tarama yine de çalışır).
        var inspection = try await importer.inspectHostKeys(candidate())
        XCTAssertEqual(inspection.verdict, .unknown)
        XCTAssertFalse(inspection.scanned.isEmpty)

        // Aynı anahtar: yalnız eşleşen kaydedilir.
        try write("\(knownName) \(sshd.hostKeyLine)\n", "known_hosts")
        inspection = try await importer.inspectHostKeys(candidate())
        guard case .matches(let keys) = inspection.verdict else { return XCTFail("\(inspection.verdict)") }
        XCTAssertEqual(keys.map(\.line), [sshd.hostKeyLine])

        // Karma ad.
        let hashed = Shell.run("/usr/bin/ssh-keygen", ["-H", "-f", ssh.path + "/known_hosts"], environment: ["PATH": "/usr/bin"])
        XCTAssertEqual(hashed.status, 0, hashed.output)
        XCTAssertFalse(try String(contentsOfFile: ssh.path + "/known_hosts", encoding: .utf8).contains("127.0.0.1"))
        inspection = try await importer.inspectHostKeys(candidate())
        if case .matches = inspection.verdict {} else { XCTFail("karma ad eşleşmedi: \(inspection.verdict)") }

        // Farklı anahtar: uyuşmaz.
        try write("\(knownName) \(sshd.otherHostKeyLine)\n", "known_hosts")
        inspection = try await importer.inspectHostKeys(candidate())
        XCTAssertEqual(inspection.verdict, .mismatch(known: [sshd.otherHostKeyLine]))

        // @revoked: aynı anahtar iptal edilmiş.
        try write("@revoked \(knownName) \(sshd.hostKeyLine)\n", "known_hosts")
        inspection = try await importer.inspectHostKeys(candidate())
        XCTAssertEqual(inspection.verdict, .revoked)

        // HostKeyAlias: kayıt takma adla durur.
        try write("[takma]:\(sshd.port) \(sshd.hostKeyLine)\n", "known_hosts")
        inspection = try await importer.inspectHostKeys(candidate(alias: "takma"))
        if case .matches = inspection.verdict {} else { XCTFail("takma ad eşleşmedi: \(inspection.verdict)") }
        inspection = try await importer.inspectHostKeys(candidate())
        XCTAssertEqual(inspection.verdict, .unknown, "takma adsız aranan ad kayıtlı değil")
    }

    func testNothingInSSHDirectoryChangesDuringImport() async throws {
        let sshd = TestSSHD.shared
        try write("Host dev\n  HostName 127.0.0.1\n  Port \(sshd.port)\n  User \(NSUserName())\n  IdentityFile \(ssh.path)/id_dev\n", "config")
        try write("\(knownName) \(sshd.hostKeyLine)\n", "known_hosts")
        try write("anahtar-icerigi", "id_dev")
        try write("ssh-ed25519 AAAA x", "id_dev.pub", mode: 0o644)
        let before = try fingerprintOfTree()
        let importer = importer()
        _ = await importer.configHostNames()
        let listing = await importer.listCandidates()
        _ = try await importer.inspectHostKeys(listing.candidates[0])
        _ = await importer.keyFiles()
        _ = try importer.readKey(path: ssh.path + "/id_dev")
        XCTAssertEqual(try fingerprintOfTree(), before, "~/.ssh içeriği (ad, izin, zaman, bayt) değişmedi")
    }

    // MARK: Anahtar dosyaları

    func testKeyFilesListsOnlyPairsAndIdFilesWithoutReadingContents() async throws {
        try write("a", "id_ed25519")
        try write("a", "id_ed25519.pub", mode: 0o644)
        try write("a", "ozel_anahtar")
        try write("a", "ozel_anahtar.pub", mode: 0o644)
        try write("a", "id_eski")                  // eşi yok ama id_*
        try write("a", "tek_basina")               // eşi yok, id_ değil
        try write("a", "known_hosts")
        try write("a", "config")
        try write("a", "config.gateglance-yedek-20260101-000000")
        let names = await importer().keyFiles().map(\.name)
        XCTAssertEqual(names, ["id_eski", "id_ed25519", "ozel_anahtar"].sorted())
    }

    func testReadKeyIsConfinedAndBounded() throws {
        try write("gizli", "id_a")
        XCTAssertEqual(try importer().readKey(path: ssh.path + "/id_a"), Data("gizli".utf8))
        try "dışarıda".write(toFile: root.path + "/dis-anahtar", atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try importer().readKey(path: root.path + "/dis-anahtar"), "deneme klasörünün dışı")
        XCTAssertThrowsError(try importer().readKey(path: "goreli"))
        XCTAssertThrowsError(try importer().readKey(path: ssh.path))
        try write(String(repeating: "a", count: SSHKeyFile.maxBytes + 10), "buyuk")
        XCTAssertThrowsError(try importer().readKey(path: ssh.path + "/buyuk"), "büyük dosya okunmaz")
    }
}
