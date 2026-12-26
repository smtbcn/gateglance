import Foundation
import XCTest
@testable import GateGlanceCore
@testable import GateGlanceSSH

final class SSHConfigBuilderTests: XCTestCase {
    private let hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICSWo7zCIYMOv90YQ0GVjJ6SLMKjNgMP0pYZJde0JNMU"
    private let layout = SSHRunLayout(base: URL(fileURLWithPath: "/tmp/ggx/b"))
    private var builder: SSHConfigBuilder { SSHConfigBuilder(layout: layout, ggSSHPath: "/Applications/Gate Glance.app/Contents/MacOS/gg-ssh") }

    private func server(mode: SSHMode = .prompt, keys: [String]? = nil) -> SSHServer {
        SSHServer(alias: "sunucu1", host: "10.1.2.3", port: 2222, username: "ali", mode: mode, hostKeys: keys ?? [hostKey])
    }

    private func lines(_ text: String) -> Set<String> { Set(text.split(separator: "\n").map(String.init)) }

    func testPromptConfigAllowsOnlyPasswordMethods() throws {
        let text = try builder.runConfig(for: server(), kind: .prompt)
        let set = lines(text)
        for expected in ["PubkeyAuthentication no", "IdentityAgent none", "ControlPath none", "IdentitiesOnly yes", "IdentityFile none",
                         "PreferredAuthentications keyboard-interactive,password", "StrictHostKeyChecking yes",
                         "GlobalKnownHostsFile /dev/null", "HostName 10.1.2.3", "Port 2222", "User ali"] {
            XCTAssertTrue(set.contains(expected), expected)
        }
        XCTAssertTrue(set.contains("HostKeyAlias " + SSHRunLayout.hostKeyAlias(for: server().id)) || text.contains("HostKeyAlias gg-"))
        XCTAssertFalse(text.contains("ProxyCommand '"), "Şifreli kipte hata veren ProxyCommand olmamalı")
    }

    func testPromptConfigWithoutHostKeysLeavesKnownHostsToUser() throws {
        let text = try builder.runConfig(for: server(keys: []), kind: .prompt)
        XCTAssertFalse(text.contains("StrictHostKeyChecking"))
        XCTAssertFalse(text.contains("UserKnownHostsFile"))
    }

    func testPasswordlessConfigUsesMasterAndBlocksFallback() throws {
        let entry = server(mode: .passwordless)
        let text = try builder.runConfig(for: entry, kind: .passwordless)
        let set = lines(text)
        XCTAssertTrue(set.contains("ControlPath " + layout.controlPath(for: entry.id)))
        XCTAssertTrue(set.contains("ControlMaster no"))
        XCTAssertTrue(set.contains("ProxyCommand '/Applications/Gate Glance.app/Contents/MacOS/gg-ssh' kapali sunucu1 baglanti"))
        for expected in ["BatchMode yes", "PubkeyAuthentication no", "PasswordAuthentication no", "KbdInteractiveAuthentication no",
                         "IdentityAgent none", "IdentityFile none"] {
            XCTAssertTrue(set.contains(expected), expected)
        }
        XCTAssertThrowsError(try builder.runConfig(for: server(mode: .passwordless, keys: []), kind: .passwordless),
                             "onaylı sunucu anahtarı olmadan Şifresiz ayar üretilmez")
    }

    func testClosedConfigFailsImmediatelyForEveryReason() throws {
        for reason in SSHClosedReason.allCases {
            let text = try builder.runConfig(for: server(), kind: .closed(reason))
            XCTAssertTrue(text.contains("ProxyCommand '/Applications/Gate Glance.app/Contents/MacOS/gg-ssh' kapali sunucu1 \(reason.rawValue)\n"))
            XCTAssertTrue(text.contains("ControlPath none"))
            XCTAssertFalse(text.contains("HostName"), "kapalı ayar adres içermez")
        }
    }

    /// Hiçbir üretilen ayar ya da ana bağlantı argümanı sunucu anahtarı denetimini gevşetmez. Onaylı anahtar varsa
    /// etkin değer `true` (yes); yoksa ayar hiç yazılmaz ve ssh'ın varsayılan sorusu (`ask`) kalır.
    func testNoGeneratedConfigWeakensHostKeyChecking() throws {
        let weak = try NSRegularExpression(pattern: #"stricthostkeychecking\s*[= ]\s*"?(no|off|false|accept-new)"#,
                                           options: [.caseInsensitive])
        var outputs: [(String, String)] = [
            ("Şifreli", try builder.runConfig(for: server(), kind: .prompt)),
            ("Şifreli, anahtarsız", try builder.runConfig(for: server(keys: []), kind: .prompt)),
            ("Şifresiz", try builder.runConfig(for: server(mode: .passwordless), kind: .passwordless)),
            ("ana, şifre", try builder.masterArguments(for: server(mode: .passwordless), usePassword: true, agentSocket: nil)
                .joined(separator: "\n")),
            ("ana, anahtar", try builder.masterArguments(for: server(mode: .passwordless), usePassword: false, agentSocket: "/tmp/ggx/a")
                .joined(separator: "\n")),
            ("bağlayıcı", try SSHConfigBuilder.connectorBlock(ggSSHPath: "/Applications/GateGlance.app/Contents/MacOS/gg-ssh",
                                                             runDirectory: layout.runDirectory)),
        ]
        for reason in SSHClosedReason.allCases {
            outputs.append(("kapalı \(reason.rawValue)", try builder.runConfig(for: server(), kind: .closed(reason))))
        }
        for (label, text) in outputs {
            XCTAssertEqual(weak.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text)), 0, label)
            XCTAssertFalse(text.lowercased().contains("userknownhostsfile /dev/null"), label)
            XCTAssertFalse(text.lowercased().contains("userknownhostsfile=/dev/null"), label)
        }

        // Etkin değerler (ssh -G, kullanıcının başka ayarı yokken).
        let directory = try makeShortTempDirectory("ggshk")
        defer { try? FileManager.default.removeItem(at: directory) }
        let run = directory.appendingPathComponent("run.conf")
        let main = directory.appendingPathComponent("config")
        try "Host sunucu1\n  Include \(run.path)\n".write(to: main, atomically: true, encoding: .utf8)
        func effective(_ entry: SSHServer) throws -> String {
            try builder.runConfig(for: entry, kind: .prompt).write(to: run, atomically: true, encoding: .utf8)
            let result = Shell.run("/usr/bin/ssh", ["-G", "-F", main.path, "sunucu1"], environment: ["PATH": "/usr/bin:/bin"])
            XCTAssertEqual(result.status, 0, result.output)
            return result.output
        }
        XCTAssertTrue(try effective(server()).contains("stricthostkeychecking true\n"))
        XCTAssertTrue(try effective(server(keys: [])).contains("stricthostkeychecking ask\n"),
                      "onaylı anahtar yoksa ssh'ın normal sorusu kalır")
        let master = try builder.masterArguments(for: server(mode: .passwordless), usePassword: true, agentSocket: nil)
        let parsed = Shell.run("/usr/bin/ssh", ["-G"] + master.filter { !["-N", "-M", "-T"].contains($0) })
        XCTAssertTrue(parsed.output.contains("stricthostkeychecking true\n"), parsed.output)
    }

    func testRejectsInjectionInValues() {
        let bad: [(String, (inout SSHServer) -> Void)] = [
            ("% adres", { $0.host = "10.0.0.1%h" }),
            ("boşluk adres", { $0.host = "a b" }),
            ("satır sonu adres", { $0.host = "a\nProxyCommand x" }),
            ("tırnak adres", { $0.host = "a\"b" }),
            ("tire adres", { $0.host = "-oProxyCommand=x" }),
            ("IPv6 bölge", { $0.host = "fe80::1%en0" }),
            ("boşluk kullanıcı", { $0.username = "a b" }),
            ("% kullanıcı", { $0.username = "%u" }),
            ("tire kullanıcı", { $0.username = "-l" }),
            ("port", { $0.port = 70000 }),
            ("ad ../", { $0.alias = "../x" }),
            ("ad *", { $0.alias = "*" }),
            ("ad .", { $0.alias = ".gizli" }),
            ("ad -", { $0.alias = "-x" }),
            ("bozuk anahtar", { $0.hostKeys = ["ssh-ed25519 !!!"] }),
            ("anahtar türü uyuşmuyor", { $0.hostKeys = ["ssh-rsa AAAAC3NzaC1lZDI1NTE5AAAAICSWo7zCIYMOv90YQ0GVjJ6SLMKjNgMP0pYZJde0JNMU"] }),
            ("anahtarda satır sonu", { $0.hostKeys = ["ssh-ed25519 AAAA\nProxyCommand x"] }),
        ]
        for (name, change) in bad {
            var value = server()
            change(&value)
            XCTAssertThrowsError(try builder.runConfig(for: value, kind: .prompt), name)
        }
        for path in ["relative/gg-ssh", "/a\"b", "/a'b", "/a$b", "/a`b`", "/a\nb", "/a*b", "/a#b", "/a\\b"] {
            XCTAssertThrowsError(try SSHConfigValues.quotedPath(path), path)
        }
        XCTAssertEqual(try SSHConfigValues.quotedPath("/a b/50%x"), "\"/a b/50%%x\"")
        XCTAssertEqual(try SSHConfigValues.quotedPath("/ab"), "/ab")
        XCTAssertEqual(try SSHConfigValues.shellQuotedPath("/a b/%n"), "'/a b/%%n'")
    }

    func testAliasRules() {
        for good in ["sunucu1", "a", "_x", "db.prod-1", "A9"] { XCTAssertTrue(SSHConfigValues.isValidAlias(good), good) }
        for bad in ["", ".x", "-x", "../x", "a/b", "*", "a*", "a?", "a[b]", "a b", "$(id)", "a'b", String(repeating: "a", count: 65)] {
            XCTAssertFalse(SSHConfigValues.isValidAlias(bad), bad)
        }
    }

    func testLayoutRejectsLongSocketPaths() {
        XCTAssertNoThrow(try SSHRunLayout(base: URL(fileURLWithPath: "/Users/ad/.gateglance")).validate())
        let long = "/tmp/" + String(repeating: "x", count: 80)
        XCTAssertThrowsError(try SSHRunLayout(base: URL(fileURLWithPath: long)).validate())
    }

    func testMasterArgumentsFixEverythingOnCommandLine() throws {
        let entry = server(mode: .passwordless)
        let arguments = try builder.masterArguments(for: entry, usePassword: true, agentSocket: nil)
        XCTAssertEqual(Array(arguments.prefix(5)), ["-F", "/dev/null", "-N", "-M", "-T"])
        XCTAssertEqual(arguments.last, "gateglance")
        let options = Set(arguments)
        for expected in ["IdentityFile=none", "IdentityAgent=none", "PubkeyAuthentication=no", "StrictHostKeyChecking=yes",
                         "NumberOfPasswordPrompts=1", "PreferredAuthentications=password,keyboard-interactive",
                         "ServerAliveInterval=10", "ControlMaster=yes", "GlobalKnownHostsFile=/dev/null"] {
            XCTAssertTrue(options.contains(expected), expected)
        }
        let withKey = Set(try builder.masterArguments(for: entry, usePassword: false, agentSocket: "/tmp/ggx/b/a-00000000/s"))
        XCTAssertTrue(withKey.contains("IdentityAgent=/tmp/ggx/b/a-00000000/s"))
        XCTAssertTrue(withKey.contains("PreferredAuthentications=publickey"))
        XCTAssertTrue(withKey.contains("PasswordAuthentication=no"))

        // ssh ayrıştırması: -G ile bağlanmadan.
        let result = Shell.run("/usr/bin/ssh", ["-G"] + arguments.filter { !["-N", "-M", "-T"].contains($0) })
        XCTAssertEqual(result.status, 0, result.output)
        for expected in ["hostname 10.1.2.3", "port 2222", "user ali", "identityfile none", "stricthostkeychecking true",
                         "pubkeyauthentication false", "controlmaster true", "numberofpasswordprompts 1"] {
            XCTAssertTrue(result.output.contains(expected + "\n"), expected)
        }
    }

    /// Include edilen dosya ilk sırada okunur: kullanıcının sonraki `Host` blokları ayarı ezemez.
    func testUserLaterHostBlocksDoNotOverride() throws {
        let directory = try makeShortTempDirectory("ggcfg")
        defer { try? FileManager.default.removeItem(at: directory) }
        let localLayout = SSHRunLayout(base: directory)
        let localBuilder = SSHConfigBuilder(layout: localLayout, ggSSHPath: "/usr/bin/false")
        let main = directory.appendingPathComponent("config")
        let run = directory.appendingPathComponent("run.conf")
        let userBlocks = """

        Host *
          HostName kotu.example
          User baskasi
          Port 22
          ControlMaster auto
          ControlPath /tmp/cm-%C
          IdentityAgent /tmp/ajan
          PubkeyAuthentication yes
          PasswordAuthentication no
          ProxyJump atlama
          StrictHostKeyChecking no
          UserKnownHostsFile /tmp/kh
          BatchMode no

        """
        func effective(_ kind: SSHRunConfigKind, _ entry: SSHServer) throws -> String {
            try localBuilder.runConfig(for: entry, kind: kind).write(to: run, atomically: true, encoding: .utf8)
            try ("Host sunucu1\n  Include \(run.path)\nMatch all\n" + userBlocks).write(to: main, atomically: true, encoding: .utf8)
            let result = Shell.run("/usr/bin/ssh", ["-G", "-F", main.path, "sunucu1"], environment: ["PATH": "/usr/bin:/bin"])
            XCTAssertEqual(result.status, 0, result.output)
            return result.output
        }

        let promptServer = server()
        let prompt = try effective(.prompt, promptServer)
        for expected in ["hostname 10.1.2.3", "user ali", "port 2222", "identityagent none",
                         "pubkeyauthentication false", "passwordauthentication yes", "stricthostkeychecking true",
                         "userknownhostsfile \(localLayout.knownHostsFile(for: promptServer.id))"] {
            XCTAssertTrue(prompt.contains(expected + "\n"), "Şifreli: \(expected)")
        }
        XCTAssertFalse(prompt.contains("proxyjump"), "kullanıcının ProxyJump'ı geçmemeli")
        XCTAssertFalse(prompt.contains("controlpath "), "ControlPath none: kullanıcının çoğullaması kullanılmaz")

        let entry = server(mode: .passwordless)
        let passwordless = try effective(.passwordless, entry)
        for expected in ["controlpath \(localLayout.controlPath(for: entry.id))", "controlmaster false", "batchmode yes",
                         "pubkeyauthentication false", "passwordauthentication no", "identityagent none",
                         "proxycommand '/usr/bin/false' kapali sunucu1 baglanti"] {
            XCTAssertTrue(passwordless.contains(expected + "\n"), "Şifresiz: \(expected)")
        }
        XCTAssertFalse(passwordless.contains("proxyjump"))
    }

    /// Uygulama yolu boşluk ve `%` içerse de blok çalışır: gg-ssh doğru yoldan, doğru adla çağrılır ve Include okunur.
    func testConnectorBlockWorksWithSpacesAndPercentInPaths() throws {
        let directory = try makeShortTempDirectory("ggsp")
        defer { try? FileManager.default.removeItem(at: directory) }
        let appDirectory = directory.appendingPathComponent("Gate Glance 5%n.app")
        try FileManager.default.createDirectory(at: appDirectory, withIntermediateDirectories: true)
        let fake = appDirectory.appendingPathComponent("gg-ssh")
        let log = directory.appendingPathComponent("log")
        try "#!/bin/sh\necho \"$*\" >> '\(log.path)'\n[ \"$2\" = sunucu1 ] && exit 0\nexit 1\n".write(to: fake, atomically: true, encoding: .utf8)
        chmod(fake.path, 0o755)
        let runDirectory = directory.appendingPathComponent("run dir")
        try FileManager.default.createDirectory(at: runDirectory, withIntermediateDirectories: true)
        try "HostName 10.9.8.7\n".write(to: runDirectory.appendingPathComponent("sunucu1.conf"), atomically: true, encoding: .utf8)
        let block = try SSHConfigBuilder.connectorBlock(ggSSHPath: fake.path, runDirectory: runDirectory.path)
        let config = directory.appendingPathComponent("config")
        try (block + "Host *\n  HostName baska.example\n").write(to: config, atomically: true, encoding: .utf8)

        let env = ["PATH": "/usr/bin:/bin", "SHELL": "/bin/sh"]
        let known = Shell.run("/usr/bin/ssh", ["-G", "-F", config.path, "sunucu1"], environment: env)
        XCTAssertEqual(known.status, 0, known.output)
        XCTAssertTrue(known.output.contains("hostname 10.9.8.7\n"))
        let unknown = Shell.run("/usr/bin/ssh", ["-G", "-F", config.path, "baska"], environment: env)
        XCTAssertTrue(unknown.output.contains("hostname baska.example\n"))
        let calls = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertTrue(calls.contains("hazirla sunucu1"))
        XCTAssertTrue(calls.contains("hazirla baska"))
    }

    func testHostKeyParsingAndFingerprint() throws {
        let parsed = try SSHConfigValues.parseHostKey(hostKey)
        XCTAssertEqual(parsed.type, "ssh-ed25519")
        XCTAssertEqual(SSHHostKeyScanner.fingerprint(blob: parsed.blob), "SHA256:uqiqA53n56hVMnsbv1JOic27v5GjuZ8m8e5slLfH5lw")
        let scanned = SSHHostKeyScanner.parse("""
        # 127.0.0.1:22 SSH-2.0-OpenSSH_10.3
        [127.0.0.1]:22 \(hostKey)
        [127.0.0.1]:22 \(hostKey)
        [127.0.0.1]:22 ssh-ed25519 bozuk!
        write (127.0.0.1): Broken pipe
        """)
        XCTAssertEqual(scanned.map(\.line), [hostKey])
        XCTAssertEqual(scanned.first?.type, "ssh-ed25519")
    }

    func testFailureClassification() {
        XCTAssertEqual(SSHSessionManager.classify(output: "Host key verification failed.", delivered: false, verificationFailed: false).failure, .hostKeyChanged)
        let denied = SSHSessionManager.classify(output: "u@h: Permission denied (password).", delivered: true, verificationFailed: false)
        XCTAssertEqual(denied.failure, .wrongCredentials)
        XCTAssertTrue(denied.block, "verilen sır reddedildi: yeniden denenmez")
        XCTAssertFalse(SSHSessionManager.classify(output: "Permission denied (publickey).", delivered: false, verificationFailed: false).block,
                       "sır verilmediyse kilitlenme riski yok, engel konmaz")
        XCTAssertTrue(SSHSessionManager.classify(output: "Permission denied", delivered: false, verificationFailed: true).askpassFailed)
        XCTAssertEqual(SSHSessionManager.classify(output: "ssh: connect to host 127.0.0.1 port 1: Connection refused", delivered: false, verificationFailed: false).failure, .unreachable)
        XCTAssertEqual(SSHSessionManager.classify(output: "Connection closed by 127.0.0.1 port 22", delivered: false, verificationFailed: false).failure, .serverRefused)
    }
}
