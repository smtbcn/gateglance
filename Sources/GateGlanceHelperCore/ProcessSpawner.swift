import Darwin
import Foundation
import GateGlanceCore

enum SpawnError: Error {
    case failed(Int32)
}

/// openfortivpn'i başlatan ve şifreyi boruya yazan düşük seviyeli işlemler.
enum ProcessSpawner {
    /// Ortam sıfırdan kurulur; çağıranın ortamı aktarılmaz (vekil, DYLD_*, OPENSSL_* değişkenleri dahil).
    static func environment(for paths: HelperPaths) -> [String: String] {
        [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "LANG": "C",
            "OPENSSL_CONF": "/dev/null",
            "OPENSSL_MODULES": paths.opensslModules,
            // Motor klasörü de derlemeye gömülü Homebrew yoludur; motor yalnız ayarla ya da `user-cert = pkcs11:` ile
            // yüklenir (ikisi de yok), yine de root'a ait klasöre çekilir.
            "OPENSSL_ENGINES": paths.opensslModules,
            "SSL_CERT_FILE": paths.caFile,
            // Kopyalanan libcrypto'nun varsayılan klasörü /opt/homebrew/etc/openssl@3/certs kullanıcının yazabildiği bir
            // yerdir; openfortivpn varsayılan yolları her zaman yükler. Bu yüzden root'a ait boş klasör verilir.
            "SSL_CERT_DIR": paths.certDir,
        ]
    }

    /// argv tam olarak `[yol, "-c", ayar]`. cwd `/`; CLOEXEC_DEFAULT (yalnız 0, 1, 2 açık kalır) ve yeni oturum.
    /// Çağıran sinyal maskesi ve yok sayılan sinyaller (SIGPIPE) çocuğa geçmez.
    static func spawn(path: String, arguments: [String], environment: [String: String], stdinFD: Int32, outputFD: Int32) throws -> Int32 {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, stdinFD, 0)
        posix_spawn_file_actions_adddup2(&actions, outputFD, 1)
        posix_spawn_file_actions_adddup2(&actions, outputFD, 2)
        posix_spawn_file_actions_addchdir_np(&actions, "/")

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var allSignals = sigset_t()
        sigfillset(&allSignals)
        var noSignals = sigset_t()
        sigemptyset(&noSignals)
        posix_spawnattr_setsigdefault(&attributes, &allSignals)
        posix_spawnattr_setsigmask(&attributes, &noSignals)
        let flags = POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSID | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
        posix_spawnattr_setflags(&attributes, Int16(flags))

        var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        var envp: [UnsafeMutablePointer<CChar>?] = environment.sorted { $0.key < $1.key }.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            for pointer in argv { free(pointer) }
            for pointer in envp { free(pointer) }
        }

        var pid: pid_t = 0
        let status = posix_spawn(&pid, path, &actions, &attributes, &argv, &envp)
        guard status == 0 else { throw SpawnError.failed(status) }
        return pid
    }

    /// Şifre + satır sonunu boruya yazar, ardından borunun yazma ucunu kapatır ve tamponu sıfırlar.
    /// Okuyan ölmüşse (EPIPE) SIGPIPE üretmez (`F_SETNOSIGPIPE`); `false` döner.
    @discardableResult
    static func writePasswordAndClose(_ secret: Secret, to fd: Int32) -> Bool {
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
        let capacity = secret.byteCount + 1
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 1)
        defer {
            memset_s(buffer, capacity, 0, capacity)
            buffer.deallocate()
        }
        secret.withUnsafeBytes { raw in
            if let base = raw.baseAddress, raw.count > 0 { buffer.copyMemory(from: base, byteCount: raw.count) }
        }
        buffer.storeBytes(of: 0x0A, toByteOffset: secret.byteCount, as: UInt8.self)

        var offset = 0
        var ok = true
        while offset < capacity {
            let written = Darwin.write(fd, buffer + offset, capacity - offset)
            if written < 0 {
                if errno == EINTR { continue }
                ok = false
                break
            }
            offset += written
        }
        Darwin.close(fd)
        return ok
    }

    /// Süreç çıkışını bekler ve çocuğu toplar (zombi bırakmaz). Çıkış kodu; sinyalle öldüyse nil.
    static func reap(_ pid: Int32) -> Int32? {
        var status: Int32 = 0
        while true {
            let result = waitpid(pid, &status, 0)
            if result == pid { break }
            if result < 0 && errno == EINTR { continue }
            return nil  // ECHILD: başkası topladı.
        }
        let signal = status & 0x7f
        return signal == 0 ? (status >> 8) & 0xff : nil
    }
}
