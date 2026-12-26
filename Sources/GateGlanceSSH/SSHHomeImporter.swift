import Darwin
import Foundation
import GateGlanceCore

/// `~/.ssh/config` dosyasındaki Host adlarını çıkarır. Salt okumadır; hiçbir komut çalıştırmaz.
/// Joker (`*`, `?`, `!`), `Match` blokları ve GateGlance bloğu dışarıda kalır; `Include` izlenir (göreli yol `~/.ssh`e göre,
/// glob, derinlik, dosya sayısı ve boyut sınırlı).
enum SSHConfigHosts {
    static let maxDepth = 4
    static let maxFiles = 32
    static let maxFileBytes = 1 << 20
    static let maxNames = 300

    /// Ayar metninden GateGlance bloğunu (başlangıç ve bitiş satırı dahil) çıkarır; satır sonları aynen kalır.
    /// Bitiş satırı yoksa hiçbir şey çıkarılmaz.
    static func strippingConnector(_ text: String) -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard let begin = lines.firstIndex(where: { $0.contains(">>> GateGlance") }),
              let end = lines[begin...].firstIndex(where: { $0.contains("<<< GateGlance") }) else { return text }
        return (lines[..<begin] + lines[(end + 1)...]).joined(separator: "\n")
    }

    /// Çözmeye uygun ad mı: joker, `-` ile başlama, boşluk, denetim karakteri ve `@` yok.
    static func isUsable(_ name: String) -> Bool {
        guard !name.isEmpty, name.utf8.count <= 128, !name.hasPrefix("-") else { return false }
        return !name.unicodeScalars.contains { $0.value < 0x21 || $0.value == 0x7F || "*?!@%".unicodeScalars.contains($0) }
    }

    /// Bir dosyanın Host adları ve Include desenleri.
    static func parse(_ text: String) -> (hosts: [String], includes: [String]) {
        var hosts: [String] = []
        var includes: [String] = []
        for raw in strippingConnector(text).split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            let (keyword, allArguments) = SSHKeyBypassCheck.split(line)
            // Satır sonu açıklaması ("Host a b # not"): `#` ile başlayan argümandan sonrası atılır.
            let arguments = Array(allArguments.prefix { !$0.hasPrefix("#") })
            if keyword == "host" {
                hosts += arguments.filter(isUsable)
            } else if keyword == "include" {
                includes += arguments
            }
        }
        return (hosts, includes)
    }

    /// Ana dosya ve Include'lar; adlar ilk görüldüğü sırayla, tekrarsız.
    static func names(configPath: String, home: String, confineToHome: Bool) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        var visited = 0
        func visit(_ path: String, depth: Int) {
            guard depth <= maxDepth, visited < maxFiles, result.count < maxNames,
                  let data = try? PrivateFiles.readFile(path, maxBytes: maxFileBytes, followSymlinks: true) else { return }
            visited += 1
            let parsed = parse(String(decoding: data, as: UTF8.self))
            for name in parsed.hosts where seen.insert(name).inserted && result.count < maxNames { result.append(name) }
            for pattern in parsed.includes {
                for included in expandInclude(pattern, home: home) where !confineToHome || included.hasPrefix(home + "/") {
                    visit(included, depth: depth + 1)
                }
            }
        }
        visit(configPath, depth: 0)
        return result
    }

    private static func expandInclude(_ pattern: String, home: String) -> [String] {
        var path = pattern
        if path == "~" { path = home } else if path.hasPrefix("~/") { path = home + path.dropFirst() }
        path = path.replacingOccurrences(of: "%d", with: home)
        guard !path.contains("%") else { return [] }
        if !path.hasPrefix("/") { path = home + "/.ssh/" + path }
        var result = glob_t()
        defer { globfree(&result) }
        guard glob(path, 0, nil, &result) == 0 else { return [] }
        return (0..<Int(result.gl_pathc)).compactMap { index in result.gl_pathv[index].map { String(cString: $0) } }
    }
}

/// Bu Mac'in ev klasöründeki ssh kayıtlarını okur: Host adları, `ssh -G` çözümü, known_hosts karşılaştırması, anahtar adayları.
/// Ev klasörü enjekte edilir; deneme kipinde geçici klasör verilir ve `confineToHome` o klasörün dışına çıkan okumaları reddeder.
/// `~/.ssh` hiçbir yerde yazılmaz. `ssh -G` için ayar, GateGlance bloğu çıkarılmış bir kopya olarak `workDirectory` altındaki
/// 0700 geçici klasöre yazılır ve iş bitince silinir.
public struct SSHHomeImporter: SSHImportService {
    public let home: String
    public let workDirectory: String
    public var confineToHome = false
    public var sshPath = "/usr/bin/ssh"
    public var keygenPath = "/usr/bin/ssh-keygen"
    public var keyscanPath = "/usr/bin/ssh-keyscan"
    /// `ssh -G` ve `ssh-keygen -F` çağrılarının süre sınırı.
    public var commandTimeout: TimeInterval = 5

    public init(home: String, workDirectory: String, confineToHome: Bool = false) {
        self.home = home
        self.workDirectory = workDirectory
        self.confineToHome = confineToHome
    }

    public var sshDirectory: String? { home + "/.ssh" }
    private var configPath: String { home + "/.ssh/config" }

    // MARK: Adlar ve çözüm

    public func configHostNames() async -> Set<String> {
        Set(SSHConfigHosts.names(configPath: configPath, home: home, confineToHome: confineToHome))
    }

    public func listCandidates() async -> SSHImportListing {
        guard statFollowing(configPath) != nil else { return SSHImportListing(problem: "~/.ssh/config bulunamadı.") }
        let names = SSHConfigHosts.names(configPath: configPath, home: home, confineToHome: confineToHome)
        guard !names.isEmpty else { return SSHImportListing(problem: "~/.ssh/config içinde ad verilmiş sunucu yok.") }
        guard let data = try? PrivateFiles.readFile(configPath, maxBytes: SSHConfigHosts.maxFileBytes * 4, followSymlinks: true) else {
            return SSHImportListing(problem: "~/.ssh/config okunamadı.")
        }
        do {
            try PrivateFiles.ensureDirectory(workDirectory)
        } catch {
            return SSHImportListing(problem: "Geçici klasör açılamadı; içe aktarılamıyor.")
        }
        let directory = workDirectory + "/aktar-" + PrivateFiles.randomToken(6)
        guard mkdir(directory, 0o700) == 0 else { return SSHImportListing(problem: "Geçici klasör açılamadı; içe aktarılamıyor.") }
        let copy = directory + "/config"
        defer {
            unlink(copy)
            rmdir(directory)
        }
        let stripped = SSHConfigHosts.strippingConnector(String(decoding: data, as: UTF8.self))
        do {
            try PrivateFiles.writeAtomically(Data(stripped.utf8), to: copy)
        } catch {
            return SSHImportListing(problem: "Geçici ayar yazılamadı; içe aktarılamıyor.")
        }
        var candidates: [SSHImportCandidate] = []
        for name in names {
            guard let result = await run(sshPath, ["-G", "-F", copy, "--", name]), result.status == 0 else {
                candidates.append(SSHImportCandidate(name: name, host: "", user: "", unsupportedReason: "Ayarı çözülemedi."))
                continue
            }
            candidates.append(SSHResolvedConfig.candidate(name: name, output: result.output, home: home, identityExists: isRegularFile))
        }
        return SSHImportListing(candidates: candidates)
    }

    private func statFollowing(_ path: String) -> stat? {
        var info = stat()
        return stat(path, &info) == 0 ? info : nil
    }

    private func isRegularFile(_ path: String) -> Bool {
        guard let info = statFollowing(path) else { return false }
        return (info.st_mode & S_IFMT) == S_IFREG
    }

    // MARK: Parmak izi

    public func inspectHostKeys(_ candidate: SSHImportCandidate) async throws -> SSHHostKeyInspection {
        let scanned = try await SSHHostKeyScanner.scan(host: candidate.host, port: candidate.port, keyscanPath: keyscanPath)
        var files = candidate.knownHostsFiles
        let standard = home + "/.ssh/known_hosts"
        if !files.contains(standard) { files.append(standard) }
        let name = SSHKnownHosts.lookupName(host: candidate.host, port: candidate.port, alias: candidate.hostKeyAlias)
        var known: [SSHKnownHostsEntry] = []
        for file in files where isRegularFile(file) && (!confineToHome || file.hasPrefix(home + "/")) {
            // `ssh-keygen -F`: bulunamazsa çıkış 1 ve çıktı boş; bulunursa satırlar (karma adlar dahil) yazılır.
            if let result = await run(keygenPath, ["-F", name, "-f", file]) {
                known += SSHKnownHosts.parseFound(result.output)
            }
        }
        return SSHHostKeyInspection(scanned: scanned, verdict: SSHKnownHosts.decide(scanned: scanned, known: known))
    }

    // MARK: Anahtar dosyaları

    public func readKey(path: String) throws -> Data {
        guard path.hasPrefix("/"), let real = realpath(path, nil) else { throw SSHFileError.io("dosya bulunamadı") }
        defer { free(real) }
        let resolved = String(cString: real)
        if confineToHome, !resolved.hasPrefix(home + "/") { throw SSHFileError.insecure("klasör dışında") }
        guard isRegularFile(resolved) else { throw SSHFileError.io("dosya değil") }
        return try PrivateFiles.readFile(resolved, maxBytes: SSHKeyFile.maxBytes + 1, followSymlinks: true)
    }

    public func keyFiles() async -> [SSHKeyFileInfo] {
        let directory = home + "/.ssh"
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return [] }
        let skipped: Set<String> = ["config", "authorized_keys", "environment", "rc"]
        return names.sorted().compactMap { name in
            guard !name.hasSuffix(".pub"), !name.hasPrefix("."), !name.hasPrefix("known_hosts"), !skipped.contains(name),
                  !name.contains(".gateglance-yedek"), isRegularFile(directory + "/" + name) else { return nil }
            guard name.hasPrefix("id_") || isRegularFile(directory + "/" + name + ".pub") else { return nil }
            return SSHKeyFileInfo(name: name, path: directory + "/" + name)
        }
    }

    // MARK: Komut

    private func run(_ path: String, _ arguments: [String]) async -> (status: Int32, output: String)? {
        var environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C", "HOME": home]
        if let socket = ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"] { environment["SSH_AUTH_SOCK"] = socket }
        guard let (process, _) = try? ChildProcess.spawn(path: path, arguments: arguments, environment: environment) else { return nil }
        guard await process.waitForExit(timeout: commandTimeout) else {
            await process.terminate(grace: 1)
            return nil
        }
        return (process.exitCode ?? -1, await process.output())
    }
}
