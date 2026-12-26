import Darwin
import Foundation

/// Deneme kipinde `GATEGLANCE_TEST_SSH_HOME` ile verilen sahte ev klasörünün denetimi. Oturum katmanı bu klasörün
/// `.gateglance` ve `.ssh/config` yollarıyla çalışır; gerçek ev klasörüne ya da onun `.ssh` ve `.gateglance`
/// klasörlerine çıkan bir yol kabul edilmez. Yalnız `stat` ve `realpath` kullanır, hiçbir dosyayı okumaz ya da yazmaz.
public enum SSHTestHome {
    public enum Rejection: Error, Equatable, Sendable {
        case notAbsolute, missing, notDirectory, notOwned, writableByOthers, realHome, reachesRealFiles

        public var message: String {
            switch self {
            case .notAbsolute: return "Deneme klasörü tam yol olmalı."
            case .missing: return "Deneme klasörü bulunamadı."
            case .notDirectory: return "Deneme klasörü bir klasör değil."
            case .notOwned: return "Deneme klasörü size ait değil."
            case .writableByOthers: return "Deneme klasörüne başkaları yazabiliyor."
            case .realHome: return "Deneme klasörü gerçek ev klasörü olamaz."
            case .reachesRealFiles: return "Deneme klasöründeki .ssh ya da .gateglance gerçek klasöre çıkıyor."
            }
        }
    }

    /// Gerçek ev klasörü adayları: kullanıcı veritabanı, `NSHomeDirectory()` ve `HOME`.
    public static func currentRealHomes() -> [String] {
        var homes: [String] = []
        if let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir {
            homes.append(String(cString: directory))
        }
        homes.append(NSHomeDirectory())
        if let value = ProcessInfo.processInfo.environment["HOME"], !value.isEmpty { homes.append(value) }
        return homes
    }

    /// Geçerliyse simge bağları çözülmüş yolu döndürür.
    public static func validate(_ path: String, realHomes: [String]) -> Result<String, Rejection> {
        guard path.hasPrefix("/") else { return .failure(.notAbsolute) }
        guard let resolved = realPath(path), let info = statInfo(resolved) else { return .failure(.missing) }
        guard (info.st_mode & S_IFMT) == S_IFDIR else { return .failure(.notDirectory) }
        guard info.st_uid == getuid() else { return .failure(.notOwned) }
        guard info.st_mode & 0o022 == 0 else { return .failure(.writableByOthers) }
        for home in realHomes {
            guard let real = statInfo(realPath(home) ?? home) else { continue }
            if same(info, real) { return .failure(.realHome) }
            for sub in [".ssh", ".gateglance"] {
                // Deneme klasöründeki alt klasör gerçek olanın kendisiyse (simge bağı ya da aynı klasör) reddedilir.
                guard let mine = statInfo(resolved + "/" + sub), let theirs = statInfo(realPath(home + "/" + sub) ?? home + "/" + sub),
                      same(mine, theirs) else { continue }
                return .failure(.reachesRealFiles)
            }
        }
        return .success(resolved)
    }

    private static func same(_ a: stat, _ b: stat) -> Bool {
        a.st_dev == b.st_dev && a.st_ino == b.st_ino
    }

    private static func statInfo(_ path: String) -> stat? {
        var info = stat()
        return stat(path, &info) == 0 ? info : nil
    }

    private static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}

/// Deneme klasöründeki `deneme-sunucular.json`: deneme kipinde sahte sunucu hizmetini dolduran kayıtlar. Dosya
/// yalnız deneme klasörünün içinden okunur; anahtar yolu da o klasörün içinde kalmak zorundadır (gerçek `~/.ssh`
/// anahtarları okunamaz). Parola alanı yalnız bu deneme dosyasında bulunur; gerçek kipte böyle bir dosya yoktur.
///
///     [{"alias": "sunucu1", "host": "127.0.0.1", "port": 2222, "username": "deneme", "mode": "passwordless",
///       "hostKeys": ["ssh-ed25519 AAAA..."], "keyPath": "/…/anahtar", "passphrase": "…"}]
public enum SSHTestServersFile {
    public static let fileName = "deneme-sunucular.json"
    private static let maxFileBytes = 256 * 1024

    public enum LoadError: Error, Equatable, Sendable {
        case unreadable
        case invalid
        case keyOutsideHome(String)
        case keyUnreadable(String)

        public var message: String {
            switch self {
            case .unreadable: return "\(fileName) okunamadı."
            case .invalid: return "\(fileName) geçersiz."
            case .keyOutsideHome(let alias): return "\(alias): anahtar yolu deneme klasörünün dışında."
            case .keyUnreadable(let alias): return "\(alias): anahtar dosyası okunamadı."
            }
        }
    }

    private struct Item: Decodable {
        var alias: String
        var host: String
        var port: Int?
        var username: String
        var mode: SSHMode?
        var accessEnabled: Bool?
        var hostKeys: [String]?
        var keyPath: String?
        var passphrase: String?
    }

    /// Kimlikler sıradan türetilir (`5E2A0002-…-00000000000N`): çalıştırmalar arasında aynı kalır.
    public static func load(home: String) throws -> [FakeSSHServerService.Seed] {
        let path = home + "/" + fileName
        guard let handle = FileHandle(forReadingAtPath: path) else { throw LoadError.unreadable }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxFileBytes + 1), data.count <= maxFileBytes else { throw LoadError.unreadable }
        guard let items = try? JSONDecoder().decode([Item].self, from: data) else { throw LoadError.invalid }
        return try items.enumerated().map { index, item in
            let id = UUID(uuidString: String(format: "5E2A0002-0000-4000-8000-%012d", index + 1))!
            let server = SSHServer(
                id: id, alias: item.alias, host: item.host, port: item.port ?? 22, username: item.username,
                mode: item.mode ?? .prompt, accessEnabled: item.accessEnabled ?? true, hostKeys: item.hostKeys ?? []
            )
            var key: Secret?
            if let keyPath = item.keyPath {
                key = Secret(data: try readKey(keyPath, alias: item.alias, home: home))
            }
            return FakeSSHServerService.Seed(
                server: server, privateKey: key, passphrase: item.passphrase.map { Secret($0) }
            )
        }
    }

    private static func readKey(_ path: String, alias: String, home: String) throws -> Data {
        guard path.hasPrefix("/"), let resolved = realpath(path, nil) else { throw LoadError.keyUnreadable(alias) }
        defer { free(resolved) }
        let actual = String(cString: resolved)
        guard actual.hasPrefix(home + "/") else { throw LoadError.keyOutsideHome(alias) }
        guard let handle = FileHandle(forReadingAtPath: actual) else { throw LoadError.keyUnreadable(alias) }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: SSHKeyFile.maxBytes + 1), !data.isEmpty, data.count <= SSHKeyFile.maxBytes else {
            throw LoadError.keyUnreadable(alias)
        }
        return data
    }
}

/// Sunucu satırlarının durumu `.failed(.hostKeyChanged)` olduğunda "Anahtarı al" akışının bir kez açılması için izleyici.
/// Aynı sunucu için durum değişene kadar yeniden açmaz; durum başka bir şeye dönünce sıfırlanır.
public struct SSHHostKeyChangeTracker: Sendable {
    private var prompted: Set<UUID> = []

    public init() {}

    /// Yeni durum kümesini işler; ilk kez anahtar değişimi bildiren sunucuların kimlikleri döner.
    public mutating func update(_ states: [UUID: SSHSessionState]) -> [UUID] {
        let current = Set(states.compactMap { $0.value == .failed(.hostKeyChanged) ? $0.key : nil })
        let fresh = current.subtracting(prompted)
        prompted = current
        return fresh.sorted { $0.uuidString < $1.uuidString }
    }
}
