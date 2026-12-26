import Darwin
import Foundation
import GateGlanceCore

public enum ConfigError: Error, Equatable, Sendable {
    case invalidProfile
    case io
}

/// openfortivpn ayar dosyasını üretir. Yalnız bilinen alanlar yazılır; şifre, `pppd-plugin`, `pppd-call`,
/// `pppd-log`, `ca-file`, `user-cert`, `insecure-ssl` gibi anahtarlar hiçbir zaman yazılmaz.
/// Bağlantı anında profil yeniden denetlenir.
public enum ConfigWriter {
    /// Ayar metni. Profil geçersizse hata verir (satır sonu, `#`, `-` ile başlama gibi girdiler burada da elenir).
    public static func render(_ profile: VPNProfile) throws -> String {
        guard ProfileValidator.validate(profile).isValid else { throw ConfigError.invalidProfile }
        var lines = [
            "host = \(profile.host)",
            "port = \(profile.port)",
            "username = \(profile.username)",
        ]
        if let realm = profile.realm { lines.append("realm = \(realm)") }
        for cert in profile.trustedCerts { lines.append("trusted-cert = \(cert)") }
        // Kaynak varsayılanlarıyla aynı: DNS ve rotaları openfortivpn kurar, pppd DNS'i kullanılmaz, kendiliğinden yeniden bağlanma yok.
        lines += ["set-dns = 1", "set-routes = 1", "pppd-use-peerdns = 0", "persistent = 0"]
        return lines.joined(separator: "\n") + "\n"
    }

    /// `<dizin>/<profil kimliği>.conf` dosyasını 0600 ile yazar (var olan silinir, simge bağı izlenmez).
    public static func write(_ profile: VPNProfile, in directory: URL) throws -> URL {
        let text = try render(profile)
        let url = directory.appendingPathComponent("\(profile.id.uuidString).conf")
        unlink(url.path)
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ConfigError.io }
        defer { close(fd) }
        let data = Data(text.utf8)
        let ok = data.withUnsafeBytes { raw -> Bool in
            var offset = 0
            while offset < raw.count {
                let written = Darwin.write(fd, raw.baseAddress! + offset, raw.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                offset += written
            }
            return true
        }
        guard ok, fsync(fd) == 0 else {
            unlink(url.path)
            throw ConfigError.io
        }
        return url
    }
}
