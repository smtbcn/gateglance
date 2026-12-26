import Foundation
import GateGlanceCore

/// Uygulamanın `~/.gateglance` altındaki düzeni. Unix soketleri `sun_path` (104 bayt, NUL dahil) sınırına takılmasın
/// diye adlar kısadır; ssh ana bağlantı soketini önce `<ControlPath>.<16 karakter>` adıyla açar, bu ek de hesaba katılır.
public struct SSHRunLayout: Sendable, Equatable {
    public let base: URL

    public init(base: URL) {
        self.base = base.standardizedFileURL
    }

    /// `sun_path` içinde NUL hariç en çok bayt.
    public static let maxSocketPathBytes = 103
    /// ssh'ın ana bağlantı soketine geçici olarak eklediği ".XXXXXXXXXXXXXXXX".
    public static let controlPathTemporarySuffix = 17

    public var socketPath: String { base.path + "/s" }
    public var runDirectory: String { base.path + "/run" }
    public var masterDirectory: String { base.path + "/m" }
    public var knownHostsDirectory: String { base.path + "/kh" }
    public var registryPath: String { base.path + "/surecler.json" }
    /// "Son hareketler" kayıt dosyası (`ActivityStore`).
    public var activityPath: String { base.path + "/hareketler.json" }

    public func runFile(alias: String) -> String { runDirectory + "/" + alias + ".conf" }
    public func controlPath(for id: UUID) -> String { masterDirectory + "/" + Self.shortID(id) }
    public func knownHostsFile(for id: UUID) -> String { knownHostsDirectory + "/" + id.uuidString.lowercased() }
    public func agentDirectory(token: String) -> String { base.path + "/a-" + token }
    public func agentSocket(token: String) -> String { agentDirectory(token: token) + "/s" }

    public static func hostKeyAlias(for id: UUID) -> String { "gg-" + id.uuidString.lowercased() }

    static func shortID(_ id: UUID) -> String {
        String(id.uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(12))
    }

    /// Soket yolları sınıra sığıyor ve tüm yollar ssh_config'e güvenle yazılabiliyor mu.
    public func validate() throws {
        let sample = UUID()
        guard socketPath.utf8.count <= Self.maxSocketPathBytes,
              controlPath(for: sample).utf8.count + Self.controlPathTemporarySuffix <= Self.maxSocketPathBytes,
              agentSocket(token: String(repeating: "0", count: 8)).utf8.count <= Self.maxSocketPathBytes
        else { throw SSHConfigValueError.path("soket yolu çok uzun") }
        for path in [socketPath, runDirectory, masterDirectory, knownHostsDirectory, registryPath] {
            try SSHConfigValues.validatePath(path)
        }
    }
}

/// `gg-ssh kapali <ad> <neden>` kodları. gg-ssh her kodu kısa bir Türkçe iletiye çevirir.
public enum SSHClosedReason: String, CaseIterable, Sendable {
    case accessDisabled = "erisim"
    case wrongCredentials = "sifre"
    case hostKeyChanged = "anahtar"
    case hostKeyMissing = "onay"
    case unreachable = "ulasilamadi"
    case timeout = "zaman"
    case serverRefused = "reddedildi"
    case nameConflict = "cakisma"
    case invalidRecord = "gecersiz"
    case secretMissing = "sir"
    case askpassUnavailable = "aktarim"
    /// Kayıtlı özel anahtar uygulamada açılamadı (desteklenmeyen biçim ya da bozuk dosya).
    case keyUnusable = "bicim"
    case notOpen = "baglanti"

    init(_ failure: SSHSessionFailure) {
        switch failure {
        case .unreachable: self = .unreachable
        case .wrongCredentials: self = .wrongCredentials
        case .hostKeyChanged: self = .hostKeyChanged
        case .hostKeyMissing: self = .hostKeyMissing
        case .serverRefused: self = .serverRefused
        case .other: self = .notOpen
        }
    }
}

/// `Include` edilen dosyanın türü.
public enum SSHRunConfigKind: Equatable, Sendable {
    /// Şifreli: terminal şifreyi sorar; anahtar, ajan ve ana bağlantı kullanılmaz.
    case prompt
    /// Şifresiz: uygulamanın açtığı ana bağlantı kullanılır; o yoksa hemen hata (yedek giriş yok).
    case passwordless
    /// Erişim kapalı ya da ana bağlantı açılamadı: hemen hata veren ProxyCommand.
    case closed(SSHClosedReason)
}

/// ssh_config metinlerini üretir (saf; dosya yazmaz). Her değer yazılmadan önce denetlenir.
///
/// Üretilen dosya `~/.ssh/config` başındaki blokla ilk sırada okunur; ssh_config'te ilk bulunan değer geçerli olduğu
/// için kullanıcının sonraki `Host` blokları bu ayarları ezemez. Birikimli tek yönerge `IdentityFile`'dır; onu
/// `PubkeyAuthentication no` + `IdentitiesOnly yes` + `IdentityAgent none` etkisiz bırakır.
public struct SSHConfigBuilder: Sendable {
    public let layout: SSHRunLayout
    public let ggSSHPath: String

    public init(layout: SSHRunLayout, ggSSHPath: String) {
        self.layout = layout
        self.ggSSHPath = ggSSHPath
    }

    // MARK: Include edilen dosya

    public func runConfig(for server: SSHServer, kind: SSHRunConfigKind) throws -> String {
        guard SSHConfigValues.isValidAlias(server.alias) else { throw SSHConfigValueError.alias }
        var lines: [String] = []
        switch kind {
        case .prompt:
            lines.append("# GateGlance tarafından üretildi; elle değiştirmeyin. Kip: Şifreli")
            lines += try destinationLines(server)
            lines += try hostKeyLines(server)
            lines += [
                "ControlMaster no",
                "ControlPath none",
                "ProxyCommand none",
                "PubkeyAuthentication no",
                "IdentityAgent none",
                "IdentitiesOnly yes",
                "IdentityFile none",
                "PKCS11Provider none",
                "GSSAPIAuthentication no",
                "HostbasedAuthentication no",
                "PasswordAuthentication yes",
                "KbdInteractiveAuthentication yes",
                "PreferredAuthentications keyboard-interactive,password",
            ]
        case .passwordless:
            guard !server.hostKeys.isEmpty else { throw SSHConfigValueError.hostKey }
            lines.append("# GateGlance tarafından üretildi; elle değiştirmeyin. Kip: Şifresiz")
            lines += try destinationLines(server)
            lines += try hostKeyLines(server)
            lines += [
                "ControlMaster no",
                "ControlPath " + (try SSHConfigValues.quotedPath(layout.controlPath(for: server.id))),
                "ControlPersist no",
                // Ana bağlantı yoksa ssh buraya düşer: TCP açılmaz, ileti yazılır, giriş denenmez.
                "ProxyCommand " + (try closedCommand(alias: server.alias, reason: .notOpen)),
            ]
            lines += noFallbackLines
        case .closed(let reason):
            lines.append("# GateGlance tarafından üretildi; elle değiştirmeyin. Kip: kapalı (\(reason.rawValue))")
            lines += [
                "CanonicalizeHostname no",
                "ControlMaster no",
                "ControlPath none",
                "ProxyCommand " + (try closedCommand(alias: server.alias, reason: reason)),
            ]
            lines += noFallbackLines
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Hiçbir yöntemle giriş denenmesin (ana bağlantıya bağlanan istemci giriş yapmaz).
    private var noFallbackLines: [String] {
        [
            "BatchMode yes",
            "PubkeyAuthentication no",
            "PasswordAuthentication no",
            "KbdInteractiveAuthentication no",
            "GSSAPIAuthentication no",
            "HostbasedAuthentication no",
            "IdentityAgent none",
            "IdentitiesOnly yes",
            "IdentityFile none",
            "PKCS11Provider none",
        ]
    }

    private func destinationLines(_ server: SSHServer) throws -> [String] {
        guard SSHConfigValues.isValidHost(server.host) else { throw SSHConfigValueError.host }
        guard SSHConfigValues.isValidUser(server.username) else { throw SSHConfigValueError.user }
        guard SSHConfigValues.isValidPort(server.port) else { throw SSHConfigValueError.port }
        return [
            "HostName \(server.host)",
            "Port \(server.port)",
            "User \(server.username)",
            "CanonicalizeHostname no",
        ]
    }

    private func hostKeyLines(_ server: SSHServer) throws -> [String] {
        guard !server.hostKeys.isEmpty else { return [] }
        for key in server.hostKeys { _ = try SSHConfigValues.parseHostKey(key) }
        return [
            "HostKeyAlias \(SSHRunLayout.hostKeyAlias(for: server.id))",
            "UserKnownHostsFile " + (try SSHConfigValues.quotedPath(layout.knownHostsFile(for: server.id))),
            "GlobalKnownHostsFile /dev/null",
            "StrictHostKeyChecking yes",
            "CheckHostIP no",
            "UpdateHostKeys no",
            "VerifyHostKeyDNS no",
            "KnownHostsCommand none",
        ]
    }

    /// `ProxyCommand` satırının değeri. ssh bunu `exec` ile kabuğa verir; yol tek tırnaklı, ad ve kod sabit kümeden.
    public func closedCommand(alias: String, reason: SSHClosedReason) throws -> String {
        guard SSHConfigValues.isValidAlias(alias) else { throw SSHConfigValueError.alias }
        return try SSHConfigValues.shellQuotedPath(ggSSHPath) + " kapali \(alias) \(reason.rawValue)"
    }

    /// Onaylı anahtarlar, `HostKeyAlias` adıyla.
    public func knownHosts(for server: SSHServer) throws -> String {
        let alias = SSHRunLayout.hostKeyAlias(for: server.id)
        return try server.hostKeys.map { line in
            let key = try SSHConfigValues.parseHostKey(line)
            return "\(alias) \(key.type) \(key.blob.base64EncodedString())"
        }.joined(separator: "\n") + "\n"
    }

    // MARK: Ana bağlantı

    /// `/usr/bin/ssh` argümanları. Ayar dosyası kullanılmaz (`-F /dev/null`): her değer süreç başlarken argümanda
    /// sabitlenir, aynı hesaptaki bir süreç sonradan değiştiremez. Varsayılan `~/.ssh/id_*` denenmez (`IdentityFile none`).
    public func masterArguments(for server: SSHServer, usePassword: Bool, agentSocket: String?) throws -> [String] {
        guard !server.hostKeys.isEmpty else { throw SSHConfigValueError.hostKey }
        guard SSHConfigValues.isValidHost(server.host) else { throw SSHConfigValueError.host }
        guard SSHConfigValues.isValidUser(server.username) else { throw SSHConfigValueError.user }
        guard SSHConfigValues.isValidPort(server.port) else { throw SSHConfigValueError.port }
        for key in server.hostKeys { _ = try SSHConfigValues.parseHostKey(key) }
        let useKey = agentSocket != nil
        var methods: [String] = []
        if useKey { methods.append("publickey") }
        if usePassword { methods += ["password", "keyboard-interactive"] }
        var options = [
            "HostName=\(server.host)",
            "Port=\(server.port)",
            "User=\(server.username)",
            "HostKeyAlias=\(SSHRunLayout.hostKeyAlias(for: server.id))",
            "UserKnownHostsFile=" + (try SSHConfigValues.quotedPath(layout.knownHostsFile(for: server.id))),
            "GlobalKnownHostsFile=/dev/null",
            "StrictHostKeyChecking=yes",
            "CheckHostIP=no",
            "UpdateHostKeys=no",
            "VerifyHostKeyDNS=no",
            "KnownHostsCommand=none",
            "ControlPath=" + (try SSHConfigValues.quotedPath(layout.controlPath(for: server.id))),
            "ControlMaster=yes",
            "ControlPersist=no",
            "ServerAliveInterval=10",
            "ServerAliveCountMax=3",
            "TCPKeepAlive=yes",
            "ConnectTimeout=10",
            "CanonicalizeHostname=no",
            "BatchMode=no",
            "NumberOfPasswordPrompts=1",
            "ForwardAgent=no",
            "ForwardX11=no",
            "ClearAllForwardings=yes",
            "PermitLocalCommand=no",
            "RequestTTY=no",
            "SessionType=none",
            "LogLevel=ERROR",
            "IdentityFile=none",
            "PKCS11Provider=none",
            "GSSAPIAuthentication=no",
            "HostbasedAuthentication=no",
            "PubkeyAuthentication=" + (useKey ? "yes" : "no"),
            "IdentityAgent=" + (try agentSocket.map { try SSHConfigValues.quotedPath($0) } ?? "none"),
            "PasswordAuthentication=" + (usePassword ? "yes" : "no"),
            "KbdInteractiveAuthentication=" + (usePassword ? "yes" : "no"),
            "PreferredAuthentications=" + methods.joined(separator: ","),
        ]
        options = options.flatMap { ["-o", $0] }
        return ["-F", "/dev/null", "-N", "-M", "-T"] + options + ["gateglance"]
    }

    // MARK: ~/.ssh/config bloğu

    public static let blockBegin = "# >>> GateGlance >>> (uygulama yönetir; elle değiştirmeyin)"
    public static let blockEnd = "# <<< GateGlance <<<"

    /// `~/.ssh/config` başına eklenen blok. `%n` kabukta tek tırnaklıdır (`*` açılmaz); `$(...)`, tırnak, boşluk ve
    /// `-` ile başlayan adları ssh komutu çalıştırmadan reddeder. Yol kayıttan üretilir: gg-ssh yalnız kayıtlı kısa
    /// adla birebir eşleşirse "evet" der, o ad da `/`, `*`, `?`, `[` içeremez. `Match all` blok sonrasını herkese açar.
    /// `test -x`: uygulama silinmişse koşul sessizce tutmaz (kabuk "No such file" yazmaz), ssh eskisi gibi çalışır.
    public static func connectorBlock(ggSSHPath: String, runDirectory: String) throws -> String {
        let exec = try SSHConfigValues.shellQuotedPath(ggSSHPath)
        try SSHConfigValues.validatePath(runDirectory)
        let include = SSHConfigValues.escapePercent(runDirectory)
        return [
            blockBegin,
            "Match exec \"test -x \(exec) && \(exec) hazirla '%n'\"",
            "  Include \"\(include)/%n.conf\"",
            "Match all",
            blockEnd,
        ].joined(separator: "\n") + "\n"
    }
}
