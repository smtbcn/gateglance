// gg-ssh: `ssh` ile GateGlance uygulaması arasındaki küçük aracı.
//
// Kullanım:
//   gg-ssh hazirla <ad>        `~/.ssh/config` içindeki `Match exec` satırından çağrılır. Çıkış 0: ad kayıtlı, ayar
//                              dosyası yazıldı (ssh onu `Include` eder). Çıkış 1: ad bilinmiyor ya da uygulama yok;
//                              ssh her zamanki gibi davranır.
//   gg-ssh kapali <ad> <neden> Üretilen ayardaki `ProxyCommand`. Kısa Türkçe ileti yazar ve hata ile çıkar; ssh
//                              hiçbir yere bağlanmaz, kullanıcının anahtarlarıyla yedek girişe düşmez. İletiden sonra
//                              uygulamaya en iyi çabayla `engellendi <ad>` der (yalnız hareket kaydı; en çok 200 ms,
//                              uygulama yoksa sessiz). Çıkış kodu ve ileti bundan etkilenmez.
//   askpass kipi               Yalnız uygulamanın başlattığı ana `ssh` çağırır (`SSH_ASKPASS`). Ortamda
//                              `GG_ASKPASS_NONCE` vardır; istem argv[1]'dedir. Sır yalnız stdout borusuna yazılır.
//
// Yalnız Darwin kullanılır (Foundation yok): her `ssh` çağrısına eklenen süre kısa kalsın.
// Bu ikili güven sınırı değildir; sırrı verip vermemeye uygulama karar verir (imza özeti, ebeveyn süreç, tek
// kullanımlık numara, istem türü). `GG_SSH_DIR` yalnız soket klasörünü değiştirir (testler için).
import Darwin

let exitYes: Int32 = 0
let exitNo: Int32 = 1
let maxAliasLength = 64
let maxPromptBytes = 512
let maxSecretBytes = 16384

// MARK: Yardımcılar

func monotonicMilliseconds() -> UInt64 {
    clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1_000_000
}

func isAlias(_ bytes: [UInt8]) -> Bool {
    guard !bytes.isEmpty, bytes.count <= maxAliasLength else { return false }
    for (index, byte) in bytes.enumerated() {
        let digit = byte >= 0x30 && byte <= 0x39
        let upper = byte >= 0x41 && byte <= 0x5A
        let lower = byte >= 0x61 && byte <= 0x7A
        if digit || upper || lower || byte == 0x5F { continue }
        if index > 0, byte == 0x2E || byte == 0x2D { continue }
        return false
    }
    return true
}

func isHex(_ bytes: [UInt8]) -> Bool {
    bytes.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
}

func hex(_ bytes: [UInt8]) -> [UInt8] {
    let digits = Array("0123456789abcdef".utf8)
    var result: [UInt8] = []
    result.reserveCapacity(bytes.count * 2)
    for byte in bytes {
        result.append(digits[Int(byte >> 4)])
        result.append(digits[Int(byte & 0x0F)])
    }
    return result
}

func environment(_ name: String) -> [UInt8]? {
    guard let value = getenv(name) else { return nil }
    let bytes = Array(String(cString: value).utf8)
    return bytes.isEmpty ? nil : bytes
}

func writeAll(_ fd: Int32, _ pointer: UnsafeRawPointer, _ count: Int) -> Bool {
    var offset = 0
    while offset < count {
        let written = write(fd, pointer + offset, count - offset)
        if written < 0 {
            if errno == EINTR { continue }
            return false
        }
        offset += written
    }
    return true
}

func writeAll(_ fd: Int32, _ bytes: [UInt8]) -> Bool {
    bytes.withUnsafeBytes { raw in writeAll(fd, raw.baseAddress!, raw.count) }
}

func printError(_ text: String) {
    _ = writeAll(2, Array(text.utf8) + [0x0A])
}

/// Soket klasörü: `GG_SSH_DIR` ya da kullanıcı veritabanındaki ev klasörü + `/.gateglance` (HOME'a bakılmaz).
func socketDirectory() -> [UInt8]? {
    if let override = environment("GG_SSH_DIR") { return override }
    guard let entry = getpwuid(getuid()), let home = entry.pointee.pw_dir else { return nil }
    return Array(String(cString: home).utf8) + Array("/.gateglance".utf8)
}

/// Uygulamanın soketine bağlanır. Klasör bize ait ve 0700 olmalı. Uygulama yoksa hemen nil.
func connectToApp(timeoutMs: Int32) -> Int32? {
    guard let directory = socketDirectory() else { return nil }
    var info = stat()
    let directoryOK = (directory + [0]).withUnsafeBufferPointer { buffer in
        buffer.baseAddress!.withMemoryRebound(to: CChar.self, capacity: buffer.count) { lstat($0, &info) == 0 }
    }
    guard directoryOK, (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == getuid(), info.st_mode & 0o077 == 0 else {
        return nil
    }
    let path = directory + Array("/s".utf8)
    var address = sockaddr_un()
    let capacity = MemoryLayout.size(ofValue: address.sun_path)
    guard path.count < capacity else { return nil }
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    withUnsafeMutableBytes(of: &address.sun_path) { raw in
        for (index, byte) in path.enumerated() { raw[index] = byte }
        raw[path.count] = 0
    }

    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
    var one: Int32 = 1
    _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    let flags = fcntl(fd, F_GETFL)
    _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
    let result = withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    if result != 0 {
        guard errno == EINPROGRESS else {
            close(fd)
            return nil
        }
        var poller = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        var error: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        guard poll(&poller, 1, timeoutMs) == 1, getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length) == 0, error == 0 else {
            close(fd)
            return nil
        }
    }
    _ = fcntl(fd, F_SETFL, flags)
    return fd
}

/// Satır sonuna kadar okur (satır sonu dahil edilmez). Süre dolar, bağlantı kapanır ya da satır uzarsa nil.
func readLine(_ fd: Int32, timeoutMs: Int, maxLength: Int = 64) -> [UInt8]? {
    let deadline = monotonicMilliseconds() + UInt64(timeoutMs)
    var line: [UInt8] = []
    var byte: UInt8 = 0
    while line.count <= maxLength {
        let now = monotonicMilliseconds()
        guard now < deadline else { return nil }
        var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let ready = poll(&poller, 1, Int32(deadline - now))
        if ready < 0, errno == EINTR { continue }
        guard ready == 1 else { return nil }
        let count = read(fd, &byte, 1)
        if count == 1 {
            if byte == 0x0A { return line }
            line.append(byte)
        } else if count < 0, errno == EINTR {
            continue
        } else {
            return nil
        }
    }
    return nil
}

// MARK: Komutlar

func prepare(_ name: [UInt8]) -> Int32 {
    // Geçersiz ad (`../x`, `*`, boşluk...) uygulamaya hiç sorulmaz.
    guard isAlias(name), let fd = connectToApp(timeoutMs: 500) else { return exitNo }
    defer { close(fd) }
    guard writeAll(fd, Array("hazirla ".utf8) + name + [0x0A]), let first = readLine(fd, timeoutMs: 2000) else {
        return exitNo
    }
    if first == Array("evet".utf8) { return exitYes }
    if first == Array("bekle".utf8) {
        // Ad kayıtlı; uygulama ana bağlantıyı açarken "kapalı" yer tutucu ayarı yazdı ve yanıtı yazana kadar silmez.
        // Süre dolar ya da bağlantı kapanırsa da eşleşme sayılır: ssh yer tutucuyu okur, "zaman" iletisiyle başarısız
        // olur, kullanıcının anahtarlarıyla yedek girişe düşmez.
        let final = readLine(fd, timeoutMs: 40000)
        return final == Array("hayir".utf8) ? exitNo : exitYes
    }
    return exitNo
}

func closedMessage(name: [UInt8], reason: [UInt8]) -> String {
    let label = isAlias(name) ? "'\(String(decoding: name, as: UTF8.self))'" : "bu sunucu"
    switch String(decoding: reason, as: UTF8.self) {
    case "erisim": return "GateGlance: \(label) için erişim kapalı. Uygulamadan açabilirsiniz."
    case "sifre": return "GateGlance: \(label) için kayıtlı şifre ya da anahtar kabul edilmedi. Uygulamada düzeltin."
    case "anahtar": return "GateGlance: \(label) sunucusunun anahtarı değişti; bağlantı durduruldu."
    case "onay": return "GateGlance: \(label) sunucusunun anahtarı henüz onaylanmadı."
    case "ulasilamadi": return "GateGlance: \(label) sunucusuna ulaşılamadı. VPN açık mı?"
    case "zaman": return "GateGlance: \(label) için ana bağlantı zamanında açılamadı."
    case "reddedildi": return "GateGlance: \(label) sunucusu bağlantıyı kapattı."
    case "cakisma": return "GateGlance: \(label) adı başka bir kayıttan yalnız büyük/küçük harfle ayrılıyor; adlardan birini değiştirin."
    case "gecersiz": return "GateGlance: \(label) kaydındaki adres ya da kullanıcı adı geçersiz."
    case "sir": return "GateGlance: \(label) için şifre ya da anahtar kayıtlı değil."
    case "aktarim": return "GateGlance: \(label) için şifre ssh'a aktarılamadı (gg-ssh imzası doğrulanamadı)."
    case "bicim": return "GateGlance: \(label) için kayıtlı özel anahtar okunamadı ya da biçimi desteklenmiyor. Uygulamada anahtarı yeniden seçin."
    default:
        return "GateGlance: \(label) için ana bağlantı açık değil; uygulamadan bağlantıyı denetleyin. "
            + "Komut kendi ControlPath değerini veriyorsa (ör. Ansible) bu sunucu çalışmaz; o seçeneği kaldırın."
    }
}

func closed(name: [UInt8], reason: [UInt8]) -> Int32 {
    printError(closedMessage(name: name, reason: reason))
    // Yalnız bilerek durdurulan girişler "engellendi" sayılır; ulaşılamayan ya da düşen bağlantı engel değildir.
    if ["erisim", "anahtar", "onay"].contains(String(decoding: reason, as: UTF8.self)) { notifyBlocked(name) }
    return exitNo
}

/// Uygulamaya "bu ad için giriş engellendi" der (yalnız hareket kaydı için). En iyi çaba: uygulama yoksa, eskiyse ya da
/// bir hata olursa sessizce vazgeçilir; toplam bekleme en çok 200 ms. Çıkış kodu ve ileti bundan etkilenmez, hiçbir
/// erişim kararı bu yanıta bağlı değildir.
let blockedNoticeBudgetMs: UInt64 = 200

func notifyBlocked(_ name: [UInt8]) {
    guard isAlias(name) else { return }
    let start = monotonicMilliseconds()
    guard let fd = connectToApp(timeoutMs: 100) else { return }
    defer { close(fd) }
    guard writeAll(fd, Array("engellendi ".utf8) + name + [0x0A]) else { return }
    let spent = monotonicMilliseconds() - start
    guard spent < blockedNoticeBudgetMs else { return }
    _ = readLine(fd, timeoutMs: Int(blockedNoticeBudgetMs - spent))
}

/// ssh'ın şifre istemi için sırrı uygulamadan ister ve yalnız stdout borusuna yazar.
func askpass(prompt: [UInt8], nonce: [UInt8]) -> Int32 {
    // Onay istemleri (yes/no) hiçbir zaman yanıtlanmaz.
    if environment("SSH_ASKPASS_PROMPT") != nil { return exitNo }
    // Çıktı yalnız boruya: terminal ya da dosyaya sır yazılmaz.
    var info = stat()
    guard fstat(1, &info) == 0, (info.st_mode & S_IFMT) == S_IFIFO else { return exitNo }
    guard nonce.count == 32, isHex(nonce), let fd = connectToApp(timeoutMs: 500) else { return exitNo }
    defer { close(fd) }
    let request = Array("askpass ".utf8) + nonce + [0x20] + hex(Array(prompt.prefix(maxPromptBytes))) + [0x0A]
    guard writeAll(fd, request), readLine(fd, timeoutMs: 5000) == Array("evet".utf8) else { return exitNo }

    let capacity = maxSecretBytes + 1
    let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
    buffer.initialize(repeating: 0, count: capacity)
    defer {
        memset_s(buffer, capacity, 0, capacity)
        buffer.deallocate()
    }
    var count = 0
    let deadline = monotonicMilliseconds() + 5000
    while true {
        let now = monotonicMilliseconds()
        guard now < deadline else { return exitNo }
        var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let ready = poll(&poller, 1, Int32(deadline - now))
        if ready < 0, errno == EINTR { continue }
        guard ready == 1 else { return exitNo }
        // Tampon dolduysa bir bayt daha okunmaya çalışılır: veri varsa sır fazla uzundur.
        let room = count < maxSecretBytes ? maxSecretBytes - count : 1
        let got = read(fd, buffer + min(count, maxSecretBytes), room)
        if got < 0, errno == EINTR { continue }
        if got < 0 { return exitNo }
        if got == 0 { break }
        guard count < maxSecretBytes else { return exitNo }
        count += got
    }
    guard count > 0 else { return exitNo }
    buffer[count] = 0x0A
    return writeAll(1, buffer, count + 1) ? exitYes : exitNo
}

// MARK: Giriş

let arguments = CommandLine.arguments.map { Array($0.utf8) }

if let nonce = environment("GG_ASKPASS_NONCE") {
    exit(askpass(prompt: arguments.count > 1 ? arguments[1] : [], nonce: nonce))
}

switch arguments.count > 1 ? String(decoding: arguments[1], as: UTF8.self) : "" {
case "hazirla" where arguments.count == 3:
    exit(prepare(arguments[2]))
case "kapali" where arguments.count >= 3:
    exit(closed(name: arguments[2], reason: arguments.count > 3 ? arguments[3] : []))
default:
    printError("Kullanım: gg-ssh hazirla <ad> | gg-ssh kapali <ad> [neden]")
    exit(2)
}
