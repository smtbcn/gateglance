import XCTest
@testable import GateGlanceCore

// Bütün değerler örnektir: adresler 192.0.2.0/24, 2001:db8::/32 ve example.com; anahtar gövdeleri anlamsız base64.
// Anahtar başlıkları kaynakta parça parça yazılır; depo tarayıcıları dosyayı gerçek anahtar sanmasın.

private func sure<T>(_ value: T) -> PastedValue<T> { PastedValue(value: value, isCertain: true) }
private func unsure<T>(_ value: T) -> PastedValue<T> { PastedValue(value: value, isCertain: false) }

private func pem(_ kind: String, _ lines: [String], headers: [String] = []) -> String {
    var text = "-----" + "BEGIN " + kind + "-----\n"
    if !headers.isEmpty { text += headers.joined(separator: "\n") + "\n\n" }
    return text + lines.joined(separator: "\n") + "\n-----" + "END " + kind + "-----\n"
}

private let openSSH = "OPENSSH " + "PRIVATE KEY"
private let rsaKind = "RSA " + "PRIVATE KEY"
private let keyLines = [
    "b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW",
    "QyNTUxOQAAACBkZW5lbWUtYW5haHRhci1kZWdpbC1nZXJjZWstMDAwMDAwMAAAAJBkZW5l",
    "bWUAAAALc3NoLWVkMjU1MTkAAAAgZGVuZW1l",
]
private let openSSHKey = pem(openSSH, keyLines)
private let pemHeaders = ["Proc-Type: 4,ENCRYPTED", "DEK-Info: AES-128-CBC,00112233445566778899AABBCCDDEEFF"]
private let pemLines = ["TWlJRXBBSUJBQUtDQVFFQWRlbmVtZWRlbmVtZWRlbmVtZWRlbmVtZWRlbmVtZWRlbmVt", "ZGVuZW1lLWtpbGl0bGk="]
private let encryptedPEM = pem(rsaKind, pemLines, headers: pemHeaders)

private let fp1 = "SHA256:AbCdEfGhIjKlMnOpQrStUvWxYz0123456789+/abcdE"
private let fp2 = "SHA256:deneme0000000000000000000000000000000000000"

private let h1 = String(repeating: "ab12", count: 16)
private let h2 = String(repeating: "0f", count: 32)
private let h3 = String(repeating: "c0ffee42", count: 8)

/// "AB:CD:..." biçimi (95 karakter).
private func colonUpper(_ hex: String) -> String {
    let chars = Array(hex.uppercased())
    return stride(from: 0, to: chars.count, by: 2).map { String(chars[$0..<$0 + 2]) }.joined(separator: ":")
}

/// "ab cd ..." biçimi.
private func spaced(_ hex: String) -> String {
    let chars = Array(hex)
    return stride(from: 0, to: chars.count, by: 2).map { String(chars[$0..<$0 + 2]) }.joined(separator: " ")
}

private let puttyKey = """
PuTTY-User-Key-File-3: ssh-ed25519
Encryption: none
Comment: deneme
Public-Lines: 2
AAAAC3NzaC1lZDI1NTE5AAAAIGFiY2RlZmdoaWprbG1ub3BxcnN0dXZ3eHl6MDEy
MzQ1
Private-Lines: 1
AAAAIHBhc3N3b3JkOiBub3QgcmVhbA==
Private-MAC: 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
"""

private struct ServerCase {
    let name: String
    let text: String
    let expected: PastedServer
    let line: UInt

    init(_ name: String, _ text: String, _ expected: PastedServer, line: UInt = #line) {
        self.name = name
        self.text = text
        self.expected = expected
        self.line = line
    }
}

private struct VPNCase {
    let name: String
    let text: String
    let expected: PastedVPN
    let line: UInt

    init(_ name: String, _ text: String, _ expected: PastedVPN, line: UInt = #line) {
        self.name = name
        self.text = text
        self.expected = expected
        self.line = line
    }
}

final class ConnectionPasteParserTests: XCTestCase {
    // MARK: Sunucu tablosu

    private static let serverCases: [ServerCase] = [
        // ssh komutları
        ServerCase("ssh kullanıcı@adres", "ssh root@192.0.2.10",
                   PastedServer(host: sure("192.0.2.10"), username: sure("root"))),
        ServerCase("ssh -p -i", "ssh -p 2222 -i ~/.ssh/k kullanici@192.0.2.10",
                   PastedServer(host: sure("192.0.2.10"), port: sure(2222), username: sure("kullanici"), identityFile: "~/.ssh/k")),
        ServerCase("bayraklar adresten sonra", "ssh kullanici@192.0.2.10 -i ~/.ssh/k -p 2222",
                   PastedServer(host: sure("192.0.2.10"), port: sure(2222), username: sure("kullanici"), identityFile: "~/.ssh/k")),
        ServerCase("-l ile kullanıcı", "ssh -l deploy -p 2200 example.com",
                   PastedServer(host: sure("example.com"), port: sure(2200), username: sure("deploy"))),
        ServerCase("bitişik -p ve -l", "ssh -p2222 -ldeploy 192.0.2.11",
                   PastedServer(host: sure("192.0.2.11"), port: sure(2222), username: sure("deploy"))),
        ServerCase("-o Port= ve User=", "ssh -o Port=2022 -o User=ops 192.0.2.12",
                   PastedServer(host: sure("192.0.2.12"), port: sure(2022), username: sure("ops"))),
        ServerCase("-o tırnaklı, boşluklu", "ssh -o \"Port 2023\" admin@192.0.2.13",
                   PastedServer(host: sure("192.0.2.13"), port: sure(2023), username: sure("admin"))),
        ServerCase("birleşik bayrak -vAp", "ssh -vAp 2201 root@192.0.2.14",
                   PastedServer(host: sure("192.0.2.14"), port: sure(2201), username: sure("root"))),
        ServerCase("ssh:// adresi", "ssh://deploy@example.com:2222",
                   PastedServer(host: sure("example.com"), port: sure(2222), username: sure("deploy"))),
        ServerCase("ssh komutunda IPv6 ssh://", "ssh ssh://root@[2001:db8::5]:2200",
                   PastedServer(host: sure("2001:db8::5"), port: sure(2200), username: sure("root"))),
        ServerCase("sshpass tek tırnak", "sshpass -p 'gizli şifre:1' ssh -p 2222 root@192.0.2.15",
                   PastedServer(host: sure("192.0.2.15"), port: sure(2222), username: sure("root"), password: sure("gizli şifre:1"))),
        ServerCase("sshpass çift tırnak kaçışlı", "sshpass -p \"a\\\"b c\" ssh root@192.0.2.16",
                   PastedServer(host: sure("192.0.2.16"), username: sure("root"), password: sure("a\"b c"))),
        ServerCase("istem ve ters tırnak", "`$ ssh root@192.0.2.17`",
                   PastedServer(host: sure("192.0.2.17"), username: sure("root"))),
        ServerCase("-J atlama sunucusu hedef sayılmaz", "ssh -J jump@192.0.2.1 root@192.0.2.18",
                   PastedServer(host: sure("192.0.2.18"), username: sure("root"))),
        ServerCase("ters bölüyle satır devamı", "ssh -p 2222 \\\n  -i ~/.ssh/k \\\n  root@192.0.2.19",
                   PastedServer(host: sure("192.0.2.19"), port: sure(2222), username: sure("root"), identityFile: "~/.ssh/k")),
        ServerCase("-- ve uzak komut", "ssh -p 2222 -- root@192.0.2.69 'uptime'",
                   PastedServer(host: sure("192.0.2.69"), port: sure(2222), username: sure("root"))),
        ServerCase("@ içeren kullanıcı son @'tan bölünür", "ssh ali@corp.example@192.0.2.67",
                   PastedServer(host: sure("192.0.2.67"), username: sure("ali@corp.example"))),
        ServerCase("-o küçük harf, boşluklu IdentityFile", "ssh -o port=2024 -o IdentityFile=\"~/.ssh/a b\" root@192.0.2.68",
                   PastedServer(host: sure("192.0.2.68"), port: sure(2024), username: sure("root"), identityFile: "~/.ssh/a b")),
        ServerCase("-l ile user@ çelişir", "ssh -l a b@192.0.2.70",
                   PastedServer(host: sure("192.0.2.70"), username: unsure("a"))),
        ServerCase("çıplak IPv6 hedef", "ssh admin@2001:db8::22",
                   PastedServer(host: sure("2001:db8::22"), username: sure("admin"))),
        ServerCase("düz cümlede ssh kelimesi", "Sunucuya ssh ile bağlanın.", PastedServer()),

        // adres biçimleri
        ServerCase("kullanıcı@adres:port", "kullanici@192.0.2.20:2222",
                   PastedServer(host: sure("192.0.2.20"), port: sure(2222), username: sure("kullanici"))),
        ServerCase("adres:port", "192.0.2.21:2200", PastedServer(host: sure("192.0.2.21"), port: sure(2200))),
        ServerCase("[IPv6]:port", "[2001:db8::21]:2222", PastedServer(host: sure("2001:db8::21"), port: sure(2222))),
        ServerCase("kullanıcı@alan adı e-posta olabilir", "deploy@app.example.com",
                   PastedServer(host: unsure("app.example.com"), username: unsure("deploy"))),
        ServerCase("cümle içinde kullanıcı@adres:port", "Bağlantı için deploy@192.0.2.60:2201 kullanılır",
                   PastedServer(host: unsure("192.0.2.60"), port: unsure(2201), username: unsure("deploy"))),
        ServerCase("terminaldeki şifre istemi", "root@192.0.2.73's password:",
                   PastedServer(host: unsure("192.0.2.73"), username: unsure("root"))),

        // etiketli satırlar
        ServerCase("Türkçe etiketler, iki nokta", "IP: 192.0.2.30\nPort: 2222\nKullanıcı adı: root\nŞifre: Gizli123",
                   PastedServer(host: sure("192.0.2.30"), port: sure(2222), username: sure("root"), password: sure("Gizli123"))),
        ServerCase("İngilizce etiketler, eşittir", "host = example.com\nport = 2200\nusername = deploy\npassword = s3cret",
                   PastedServer(host: sure("example.com"), port: sure(2200), username: sure("deploy"), password: sure("s3cret"))),
        ServerCase("sekmeyle ayrılmış", "Sunucu\t192.0.2.31\nKullanıcı\tops\nParola\tp@ss word",
                   PastedServer(host: sure("192.0.2.31"), username: sure("ops"), password: sure("p@ss word"))),
        ServerCase("etiket boşluk değer", "Hostname example.com\nPort 2201\nUser deploy\nPassword Gizli42",
                   PastedServer(host: sure("example.com"), port: sure(2201), username: unsure("deploy"), password: unsure("Gizli42"))),
        ServerCase("madde imi, kalın, ters tırnak", "- **IP:** 192.0.2.32\n* **Kullanıcı**: `root`\n1. Şifre: `abc def`",
                   PastedServer(host: sure("192.0.2.32"), username: sure("root"), password: unsure("abc def"))),
        ServerCase("markdown tablo", "| Alan | Değer |\n|---|---|\n| IP | 192.0.2.33 |\n| Port | 2222 |\n| Şifre | x1 |",
                   PastedServer(host: sure("192.0.2.33"), port: sure(2222), password: sure("x1"))),
        ServerCase("NBSP, sıfır genişlik, CRLF", "IP:\u{00A0}192.0.2.34\r\nKullan\u{200B}ıcı: root\r\nŞifre:\u{00A0}abc\u{200B}123\r\n",
                   PastedServer(host: sure("192.0.2.34"), username: sure("root"), password: sure("abc123"))),
        ServerCase("büyük harf Türkçe (İ, I)", "KULLANICI ADI: deploy\nŞİFRE: Abc!23\nSUNUCU İP: 192.0.2.35",
                   PastedServer(host: sure("192.0.2.35"), username: sure("deploy"), password: sure("Abc!23"))),
        ServerCase("Türkçe karaktersiz yazım", "Kullanici adi: ops\nSifre: q1w2\nIp adresi: 192.0.2.36",
                   PastedServer(host: sure("192.0.2.36"), username: sure("ops"), password: sure("q1w2"))),
        ServerCase("ayrışık (NFD) İ ve Ş", "I\u{0307}P: 192.0.2.37\nS\u{0327}ifre: n1",
                   PastedServer(host: sure("192.0.2.37"), password: sure("n1"))),
        ServerCase("Türkçe ekler", "IP'si: 192.0.2.64\nŞifreniz: Abc 1",
                   PastedServer(host: sure("192.0.2.64"), password: sure("Abc 1"))),
        ServerCase("tire ayraç", "IP - 192.0.2.66\nKullanıcı – deploy",
                   PastedServer(host: sure("192.0.2.66"), username: sure("deploy"))),
        ServerCase("etiketli IPv6 ve port", "Host: [2001:db8::73]:2200",
                   PastedServer(host: sure("2001:db8::73"), port: sure(2200))),
        ServerCase("Name etiketi", "Name: backup\nServer: backup.example.com\nUser: bkp",
                   PastedServer(alias: sure("backup"), host: sure("backup.example.com"), username: sure("bkp"))),
        ServerCase("Ad etiketi", "Ad: web-01\nIP: 192.0.2.57",
                   PastedServer(alias: sure("web-01"), host: sure("192.0.2.57"))),
        ServerCase("boşluklu ad emin değil", "Sunucu adı: Ana Sunucu\nAdres: 192.0.2.58",
                   PastedServer(alias: unsure("Ana Sunucu"), host: sure("192.0.2.58"))),
        ServerCase("port birimli", "Port: 2222/tcp", PastedServer(port: sure(2222))),
        ServerCase("değer alt satırda", "Şifre:\n  Z9 y8\nIP: 192.0.2.65",
                   PastedServer(host: sure("192.0.2.65"), password: unsure("Z9 y8"))),
        ServerCase("tek satırda çok alan", "IP: 192.0.2.38, Port: 2201, Kullanıcı: deploy, Şifre: x y",
                   PastedServer(host: sure("192.0.2.38"), port: sure(2201), username: sure("deploy"), password: sure("x y"))),

        // şifre değerleri
        ServerCase("şifrede boşluk ve özel karakter", "Şifre: a b:c=d#e@f\"g'h",
                   PastedServer(password: sure("a b:c=d#e@f\"g'h"))),
        ServerCase("şifre çift tırnakta", "Şifre: \"p@ss: w=rd\"", PastedServer(password: unsure("p@ss: w=rd"))),
        ServerCase("eşleşmeyen tırnak bozulmaz", "Password: 'abc\"", PastedServer(password: sure("'abc\""))),
        ServerCase("akıllı tırnak", "Parola: “x y”", PastedServer(password: unsure("x y"))),
        ServerCase("# ile başlayan şifre", "Şifre: #Gizli", PastedServer(password: sure("#Gizli"))),
        ServerCase("şifre satırın kalanını alır", "Kullanıcı: root Şifre: a#b Port: 22",
                   PastedServer(username: sure("root"), password: unsure("a#b Port: 22"))),
        ServerCase("şifrenin içinde İngilizce etiket", "Password: x9, User: y", PastedServer(password: unsure("x9, User: y"))),
        ServerCase("şifrede etiket olmayan iki nokta", "Şifre: rapor:22 a=b", PastedServer(password: sure("rapor:22 a=b"))),
        ServerCase("maskeli şifre yok sayılır", "IP: 192.0.2.56\nŞifre: ********", PastedServer(host: sure("192.0.2.56"))),
        ServerCase("boş tırnak ve boş kod parçası şifre değil", "Şifre: \"\"\nParola: ``", PastedServer()),
        ServerCase("yer tutucular yok sayılır", "Şifre: <şifreniz>\nKullanıcı: <kullanıcı>\nIP: <sunucu-ip>", PastedServer()),

        // kullanıcı / şifre çiftleri
        ServerCase("root / şifre çifti", "ssh 192.0.2.39\nroot / Gizli99",
                   PastedServer(host: sure("192.0.2.39"), username: unsure("root"), password: unsure("Gizli99"))),
        ServerCase("adres yoksa çift alınmaz", "root / Gizli99", PastedServer()),
        ServerCase("etiketli kullanıcı/şifre", "Kullanıcı/Şifre: admin/abc 123",
                   PastedServer(username: sure("admin"), password: sure("abc 123"))),

        // ~/.ssh/config
        ServerCase("ssh config Host bloğu",
                   "Host web1\n    HostName 192.0.2.40\n    User deploy\n    Port 2222\n    IdentityFile ~/.ssh/web1_ed25519",
                   PastedServer(alias: sure("web1"), host: sure("192.0.2.40"), port: sure(2222), username: sure("deploy"),
                                identityFile: "~/.ssh/web1_ed25519")),
        ServerCase("ssh config = ve joker blok",
                   "Host *\n    ServerAliveInterval 30\nHost db\n  HostName=db.example.com\n  User=postgres",
                   PastedServer(alias: sure("db"), host: sure("db.example.com"), username: sure("postgres"))),
        ServerCase("iki Host bloğu", "Host a\n  HostName 192.0.2.41\n  User u1\nHost b\n  HostName 192.0.2.42\n  User u2",
                   PastedServer(alias: unsure("a"), host: unsure("192.0.2.41"), username: unsure("u1"))),
        ServerCase("HostName'siz blok", "Host 192.0.2.43\n  User root",
                   PastedServer(host: sure("192.0.2.43"), username: sure("root"))),
        ServerCase("blokta bilinmeyen anahtar ve girintili şifre",
                   "Host web\n    ForwardX11 yes\n    HostName 192.0.2.76\n    User deploy\n    Şifre: Gizli1",
                   PastedServer(alias: sure("web"), host: sure("192.0.2.76"), username: sure("deploy"), password: sure("Gizli1"))),
        ServerCase("# satırı yorumdur", "# Port 2222\nssh root@192.0.2.71",
                   PastedServer(host: sure("192.0.2.71"), username: sure("root"))),

        // anahtarlar
        ServerCase("OpenSSH anahtar bloğu", "IP: 192.0.2.44\nKullanıcı: deploy\n" + openSSHKey,
                   PastedServer(host: sure("192.0.2.44"), username: sure("deploy"), privateKey: openSSHKey)),
        ServerCase("girintili, sonda boşluklu anahtar",
                   "Anahtar:\n" + openSSHKey.split(separator: "\n").map { "    \($0)   " }.joined(separator: "\n"),
                   PastedServer(privateKey: openSSHKey)),
        ServerCase("tek satıra yapışmış \\n'li anahtar",
                   "Anahtar: " + openSSHKey.split(separator: "\n").joined(separator: "\\n"),
                   PastedServer(privateKey: openSSHKey)),
        ServerCase("şifreli PEM başlıkları, CRLF ve fazla boş satır",
                   encryptedPEM.replacingOccurrences(of: "\n", with: "\r\n\r\n") + "Anahtar parolası: kilit",
                   PastedServer(privateKey: encryptedPEM, keyPassphrase: sure("kilit"))),
        ServerCase("anahtar bloğunun içi etiket sayılmaz",
                   "IP: 192.0.2.47\n" + "-----" + "BEGIN " + openSSH + "-----\n" + keyLines[0]
                       + "\nŞifre: yanlis\nPort: 9999\n-----" + "END " + openSSH + "-----\nKullanıcı: deploy",
                   PastedServer(host: sure("192.0.2.47"), username: sure("deploy"))),
        ServerCase("PuTTY anahtarı", "Host: 192.0.2.48\n" + puttyKey,
                   PastedServer(host: sure("192.0.2.48"), isPuTTYKey: true)),
        ServerCase("anahtar parolası ve parmak izi", "Anahtar parolası: kilit açık 1\nParmak izi: \(fp1)",
                   PastedServer(keyPassphrase: sure("kilit açık 1"), fingerprints: [fp1])),
        ServerCase("ssh iletisindeki parmak izi", "ED25519 key fingerprint is \(fp2).\nssh deploy@192.0.2.59",
                   PastedServer(host: sure("192.0.2.59"), username: sure("deploy"), fingerprints: [fp2])),
        ServerCase("kısa parmak izi alınmaz", "Parmak izi: SHA256:abc", PastedServer()),

        // tekrar ve çok sunucu
        ServerCase("aynı alan farklı değer", "IP: 192.0.2.50\nIP: 192.0.2.51", PastedServer(host: unsure("192.0.2.50"))),
        ServerCase("aynı alan aynı değer", "IP: 192.0.2.52\nssh root@192.0.2.52",
                   PastedServer(host: sure("192.0.2.52"), username: sure("root"))),
        ServerCase("iki ssh komutu", "ssh root@192.0.2.53\nssh admin@192.0.2.54",
                   PastedServer(host: unsure("192.0.2.53"), username: unsure("root"))),
        ServerCase("-p ile Port satırı çelişir", "ssh -p 2222 root@192.0.2.55\nPort: 22",
                   PastedServer(host: sure("192.0.2.55"), port: unsure(2222), username: sure("root"))),

        // değer uydurmama
        ServerCase("düz metinden değer uydurulmaz",
                   "Lütfen sunucu şifresini kimseyle paylaşmayın.\nKullanıcı adınızı yöneticiden isteyin.\nŞifre değiştirildi\nSunucu bilgileri\nPort numarası değişti",
                   PastedServer()),
        ServerCase("başlık ve bilinmeyen etiket", "## Sunucu bilgileri\nSunucu bilgileri: aşağıda\nNot: 192.0.2.99:22", PastedServer()),
        ServerCase("bilinmeyen etiket satırı atlanır", "Proxy: 192.0.2.61:3128\nssh root@192.0.2.62",
                   PastedServer(host: sure("192.0.2.62"), username: sure("root"))),
        ServerCase("VPN etiketi sunucuya karışmaz", "VPN kullanıcı adı: ali\nKullanıcı adı: root\nIP: 192.0.2.63",
                   PastedServer(host: sure("192.0.2.63"), username: sure("root"))),
        ServerCase("ASCII dışı adres reddedilir", "Sunucu: sunucı.example.com", PastedServer()),
        ServerCase("etiket değeri cümleyse kullanıcı alınmaz", "IP: 192.0.2.74\nKullanıcı: Sizin kullanıcı adınız",
                   PastedServer(host: sure("192.0.2.74"))),
        ServerCase("virgüllü kullanıcı listesi emin değil", "Kullanıcı: deploy, admin", PastedServer(username: unsure("deploy"))),
        ServerCase("protokol çifti kullanıcı/şifre değil", "ssh 192.0.2.75\nTCP / UDP\nEvet / Hayır",
                   PastedServer(host: sure("192.0.2.75"))),
    ]

    // MARK: VPN tablosu

    private static let vpnCases: [VPNCase] = [
        VPNCase("openfortivpn ayar dosyası",
                "host = vpn.example.com\nport = 10443\nusername = ali\npassword = p@ss = word\nrealm = kurum\ntrusted-cert = \(h1)\ntrusted-cert = \(h2)",
                PastedVPN(host: sure("vpn.example.com"), username: sure("ali"), password: sure("p@ss = word"), port: sure(10443),
                          realm: sure("kurum"), trustedCertificates: [h1, h2])),
        VPNCase("https adresi, port, yol, realm", "VPN adresi: https://vpn.example.com:10443/remote/login?realm=ik",
                PastedVPN(host: sure("vpn.example.com"), port: sure(10443), realm: sure("ik"))),
        VPNCase("tek başına https", "https://vpn.example.com", PastedVPN(host: sure("vpn.example.com"))),
        VPNCase("Ağ geçidi etiketi", "Ağ geçidi: 192.0.2.80\nKullanıcı adı: veli\nŞifre: Gizli 1",
                PastedVPN(host: sure("192.0.2.80"), username: sure("veli"), password: sure("Gizli 1"))),
        VPNCase("iki noktalı büyük harf SHA-256", "Sertifika parmak izi: \(colonUpper(h3))", PastedVPN(trustedCertificates: [h3])),
        VPNCase("boşluklu SHA-256", "SHA-256: \(spaced(h2))", PastedVPN(trustedCertificates: [h2])),
        VPNCase("openfortivpn komutu", "sudo openfortivpn vpn.example.com:8443 -u ali --realm=satis --trusted-cert \(h1)",
                PastedVPN(host: sure("vpn.example.com"), username: sure("ali"), port: sure(8443), realm: sure("satis"),
                          trustedCertificates: [h1])),
        VPNCase("farklı iki ağ geçidi", "Gateway: vpn1.example.com\nGateway: vpn2.example.com",
                PastedVPN(host: unsure("vpn1.example.com"))),
        VPNCase("profil adı", "Ad: Ofis VPN\nGateway: vpn.example.com",
                PastedVPN(name: sure("Ofis VPN"), host: sure("vpn.example.com"))),
        VPNCase("düz cümle", "VPN'e bağlanmadan önce yöneticinize danışın.", PastedVPN()),
        VPNCase("metinde serbest SHA-256", "Sunucu sertifikası özeti şöyle:\n\(h1.uppercased())", PastedVPN(trustedCertificates: [h1])),
        VPNCase("şifre sertifika sayılmaz", "Şifre: \(h2)", PastedVPN(password: sure(h2))),
        VPNCase("SSH etiketi VPN'e karışmaz", "SSH kullanıcı: root\nVPN kullanıcı: ali\nVPN: vpn.example.com",
                PastedVPN(host: sure("vpn.example.com"), username: sure("ali"))),
        VPNCase("CRLF ve NBSP", "Gateway:\u{00A0}vpn.example.com\r\nPort:\u{00A0}4443\r\n",
                PastedVPN(host: sure("vpn.example.com"), port: sure(4443))),
        VPNCase("açıklamalı port", "Port: 443 (varsayılan)", PastedVPN(port: sure(443))),
        VPNCase("realm etiketi", "Realm: muhasebe\nKullanıcı: ali", PastedVPN(username: sure("ali"), realm: sure("muhasebe"))),
        VPNCase("adres:port tek başına", "vpn.example.com:4443", PastedVPN(host: sure("vpn.example.com"), port: sure(4443))),
        VPNCase("VPN'de IPv6 desteklenmez", "Gateway: [2001:db8::1]:443", PastedVPN()),
        VPNCase("virgülle iki sertifika", "trusted-cert = \(h1), \(h2)", PastedVPN(trustedCertificates: [h1, h2])),
        VPNCase("aynı sertifika bir kez", "trusted-cert = \(h1)\nSHA256: \(colonUpper(h1))", PastedVPN(trustedCertificates: [h1])),
        VPNCase("VPN kullanıcı / şifre çifti", "vpn.example.com\nali / Gizli7",
                PastedVPN(host: unsure("vpn.example.com"), username: unsure("ali"), password: unsure("Gizli7"))),
        VPNCase("markdown VPN", "- **Gateway:** `vpn.example.com`\n- **Kullanıcı:** ali\n- **Şifre:** `a b`",
                PastedVPN(host: sure("vpn.example.com"), username: sure("ali"), password: unsure("a b"))),
    ]

    // MARK: Tablo testleri

    func testTableIsLargeEnough() {
        XCTAssertGreaterThanOrEqual(Self.serverCases.count + Self.vpnCases.count, 60)
        XCTAssertEqual(Set(Self.serverCases.map(\.name)).count, Self.serverCases.count, "sunucu durum adları benzersiz olmalı")
        XCTAssertEqual(Set(Self.vpnCases.map(\.name)).count, Self.vpnCases.count, "VPN durum adları benzersiz olmalı")
    }

    func testServerTable() {
        for item in Self.serverCases {
            assertServer(ConnectionPasteParser.server(from: item.text), item.expected, item.name, line: item.line)
        }
    }

    func testVPNTable() {
        for item in Self.vpnCases {
            assertVPN(ConnectionPasteParser.vpn(from: item.text), item.expected, item.name, line: item.line)
        }
    }

    // MARK: Sınır ve güvenlik

    func testEmptyAndBlankInput() {
        for text in ["", " ", "\n\n\t", "\u{200B}\u{FEFF}", "-----"] {
            XCTAssertEqual(ConnectionPasteParser.server(from: text), PastedServer())
            XCTAssertEqual(ConnectionPasteParser.vpn(from: text), PastedVPN())
        }
    }

    func testInputLimitIs64KB() {
        let head = "IP: 192.0.2.1\nŞifre: x9\n"
        let atLimit = head + String(repeating: " ", count: ConnectionPasteParser.maxInputBytes - head.utf8.count)
        XCTAssertEqual(atLimit.utf8.count, 64 * 1024)
        XCTAssertEqual(ConnectionPasteParser.server(from: atLimit).host, sure("192.0.2.1"))
        XCTAssertEqual(ConnectionPasteParser.vpn(from: atLimit).host, sure("192.0.2.1"))
        XCTAssertEqual(ConnectionPasteParser.server(from: atLimit + " "), PastedServer())
        XCTAssertEqual(ConnectionPasteParser.vpn(from: atLimit + " "), PastedVPN())
        // Sınır bayt cinsindendir: iki baytlık harfle bir fazla.
        XCTAssertEqual(ConnectionPasteParser.server(from: String(atLimit.dropLast()) + "ş"), PastedServer())
    }

    func testDescriptionsDoNotRevealSecrets() throws {
        let password = "Sızmasın-123"
        let passphrase = "Parola-456-gizli"
        let text = "IP: 192.0.2.90\nKullanıcı: root\nŞifre: \(password)\nAnahtar parolası: \(passphrase)\n" + openSSHKey
        let server = ConnectionPasteParser.server(from: text)
        XCTAssertEqual(server.password?.value, password)
        XCTAssertEqual(server.keyPassphrase?.value, passphrase)
        XCTAssertEqual(server.privateKey, openSSHKey)

        let vpn = ConnectionPasteParser.vpn(from: "Gateway: vpn.example.com\nŞifre: \(password)")
        XCTAssertEqual(vpn.password?.value, password)

        var outputs: [String] = []
        func collect(_ value: Any) {
            outputs.append("\(value)")
            outputs.append(String(describing: value))
            outputs.append(String(reflecting: value))
            var dumped = ""
            dump(value, to: &dumped)
            outputs.append(dumped)
            outputs.append(Mirror(reflecting: value).children.map { "\($0.label ?? "") \($0.value)" }.joined(separator: " "))
        }
        collect(server)
        collect([server])
        collect(Optional(server) as Any)
        collect(server.password as Any)
        collect(try XCTUnwrap(server.password))
        collect(try XCTUnwrap(server.keyPassphrase))
        collect(vpn)
        collect(try XCTUnwrap(vpn.password))
        for output in outputs {
            XCTAssertFalse(output.contains(password), output)
            XCTAssertFalse(output.contains(passphrase), output)
            XCTAssertFalse(output.contains(keyLines[1]), output)
        }
    }

    func testTypesAreNotCodable() {
        XCTAssertFalse((PastedServer() as Any) is Encodable)
        XCTAssertFalse((PastedServer() as Any) is Decodable)
        XCTAssertFalse((PastedVPN() as Any) is Encodable)
        XCTAssertFalse((PastedVPN() as Any) is Decodable)
        XCTAssertFalse((PastedValue(value: "x", isCertain: true) as Any) is Encodable)
        XCTAssertFalse((PastedValue(value: 1, isCertain: true) as Any) is Decodable)
    }

    /// `ssh-keygen` ile geçici klasörde üretilen gerçek anahtar, yaygın yapıştırma bozulmalarından sonra baytı baytına
    /// geri kurulmalı ve kayıt doğrulayıcısından geçmeli.
    func testRealKeysSurvivePasteDamage() throws {
        let pairs = [try SSHTestKeys.pair("ed25519"), try SSHTestKeys.pair("rsa", bits: 2048, pem: true)]
        for pair in pairs {
            let canonical = pair.privateKey.hasSuffix("\n") ? pair.privateKey : pair.privateKey + "\n"
            let lines = canonical.split(separator: "\n").map(String.init)
            let variants = [
                "Özel anahtar:\n" + canonical,
                lines.map { "    \($0)  " }.joined(separator: "\r\n"),
                "Anahtar: " + lines.joined(separator: "\\n"),
                "> " + lines.joined(separator: "\n> "),
                "IP: 192.0.2.91 " + lines.joined(separator: " ") + " Kullanıcı: root",
            ]
            for (index, variant) in variants.enumerated() {
                let server = ConnectionPasteParser.server(from: variant)
                XCTAssertEqual(server.privateKey, canonical, "biçim \(index)")
                XCTAssertNil(SSHServerValidator.privateKeyIssue(Secret(server.privateKey ?? "")), "biçim \(index)")
                XCTAssertNil(server.password, "biçim \(index)")
            }
            let glued = ConnectionPasteParser.server(from: variants[4])
            XCTAssertEqual(glued.host, sure("192.0.2.91"))
            XCTAssertEqual(glued.username, sure("root"))
        }
    }

    // MARK: Rastgele girdi ve kötü girdi

    func testRandomInputNeverCrashesAndKeepsInvariants() {
        var generator = SplitMix64(seed: 0x6761_7465_676C_616E)
        let pieces = [
            "ssh ", "sshpass ", "-p ", "-p", "-l ", "-i ", "-o ", "Port=", "User=", "-J ", "--", "root", "@", ":", "::",
            "[", "]", "192.0.2.", "2001:db8::", "example.com", "22", "2222", "65536", "0", " ", "  ", "\t", "\n", "\r\n",
            "\\", "\\n", "'", "\"", "`", "“", "”", "*", "**", "_", "#", "|", "/", " / ", ",", ";", "=", "-", "–",
            "IP", "Port", "Kullanıcı", "kullanıcı adı", "Şifre", "ŞİFRE", "Parola", "Password", "Host", "HostName",
            "User", "Name", "Ad", "Anahtar parolası", "Parmak izi", "Gateway", "Ağ geçidi", "realm", "trusted-cert",
            "IdentityFile", "Match", "openfortivpn ", "--realm=", "https://", "ssh://", "SHA256:", fp1, h1, colonUpper(h2),
            "-----", "-----" + "BEGIN ", "-----" + "END ", openSSH, rsaKind, "PRIVATE KEY", keyLines[0], keyLines[2],
            "Proc-Type: 4,ENCRYPTED", "PuTTY-User-Key-File-3: ", "Private-MAC: ", "\u{00A0}", "\u{200B}", "\u{0307}",
            "İ", "ı", "ş", "😀", "\u{202E}", "\u{0000}", "<", ">", "(", ")", "'s", "ve", "and",
        ]
        for _ in 0..<1_500 {
            var text = ""
            let count = Int(generator.next() % 120)
            for _ in 0..<count {
                if generator.next() % 13 == 0 {
                    let value = UInt32(truncatingIfNeeded: generator.next() % 0x3_0000)
                    if let scalar = Unicode.Scalar(value) { text.unicodeScalars.append(scalar) }
                } else {
                    text += pieces[Int(generator.next() % UInt64(pieces.count))]
                }
            }
            checkInvariants(text)
        }
    }

    /// Geri izleme ya da iç içe arama yok: en kötü girdiler de 64 KB'de kısa sürmeli ve süre girdiyle doğru orantılı
    /// büyümeli (karesel olsaydı dört kat girdi on altı kat sürerdi).
    func testPathologicalInputsStayLinear() {
        let generators: [(String, (Int) -> String)] = [
            ("etiket yağmuru", { String(repeating: "a: ", count: $0 / 3) }),
            ("tek satırda çok etiket", { String(repeating: "Kullanıcı: a ", count: $0 / 16) }),
            ("ssh yağmuru", { String(repeating: "ssh ", count: $0 / 4) }),
            ("kapanmayan anahtar başlıkları", { String(repeating: "-----" + "BEGIN " + openSSH + "-----", count: $0 / 36) }),
            ("farklı türde kapanmayan başlıklar", { n in
                (0..<(n / 40)).map { "-----" + "BEGIN K\($0) PRIVATE KEY-----" }.joined()
            }),
            ("eşleşmeyen tırnaklar", { "ssh " + String(repeating: "\"a'b", count: $0 / 4) }),
            ("Host satırları", { String(repeating: "Host x\n\n", count: $0 / 8) }),
            ("boş değerli etiketler", { String(repeating: "Şifre:\n", count: $0 / 8) }),
            ("işaret yığını", { String(repeating: "@[:]", count: $0 / 4) }),
            ("uzun ayırıcılı etiket", { "user" + String(repeating: " ", count: $0 - 12) + "name: x" }),
            ("anahtar içinde kaçış", { "-----" + "BEGIN " + openSSH + "-----" + String(repeating: "\\n", count: $0 / 2 - 40) }),
            ("rastgele onaltılık", { String(repeating: "ab:", count: $0 / 3) }),
            ("çizgi yığını", { String(repeating: "-", count: $0) }),
        ]
        for (name, make) in generators {
            let small = make(16 * 1024)
            let large = make(60 * 1024)
            XCTAssertLessThanOrEqual(large.utf8.count, ConnectionPasteParser.maxInputBytes, name)
            let smallTime = measureParse(small)
            let largeTime = measureParse(large)
            XCTAssertLessThan(largeTime, 2.0, "\(name): \(largeTime) s")
            XCTAssertLessThan(largeTime, smallTime * 10 + 0.1, "\(name): \(smallTime) s → \(largeTime) s")
        }
    }

    // MARK: Yardımcılar

    /// İki ölçümün küçüğü: makine yükünden gelen tek seferlik gecikme testi kırmasın.
    private func measureParse(_ text: String) -> Double {
        let clock = ContinuousClock()
        let runs = (0..<2).map { _ in
            clock.measure {
                _ = ConnectionPasteParser.server(from: text)
                _ = ConnectionPasteParser.vpn(from: text)
            }
        }
        let elapsed = runs.min() ?? .zero
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    }

    private func checkInvariants(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        let server = ConnectionPasteParser.server(from: text)
        let vpn = ConnectionPasteParser.vpn(from: text)
        XCTAssertEqual(server, ConnectionPasteParser.server(from: text), "aynı girdi aynı sonucu vermeli", file: file, line: line)
        XCTAssertEqual(vpn, ConnectionPasteParser.vpn(from: text), "aynı girdi aynı sonucu vermeli", file: file, line: line)

        if let port = server.port { XCTAssertTrue((1...65535).contains(port.value), file: file, line: line) }
        if let port = vpn.port { XCTAssertTrue((1...65535).contains(port.value), file: file, line: line) }
        if let host = server.host { XCTAssertNil(SSHServerValidator.hostIssue(host.value), host.value, file: file, line: line) }
        if let host = vpn.host {
            if case .failure = ProfileValidator.validateHost(host.value) { XCTFail("geçersiz VPN adresi", file: file, line: line) }
        }
        if let key = server.privateKey {
            XCTAssertNil(SSHServerValidator.privateKeyIssue(Secret(key)), file: file, line: line)
        }
        for fingerprint in server.fingerprints {
            let body = fingerprint.dropFirst("SHA256:".count)
            XCTAssertTrue(fingerprint.hasPrefix("SHA256:") && body.count == 43, fingerprint, file: file, line: line)
            XCTAssertTrue(body.unicodeScalars.allSatisfy { $0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0) || $0 == "+" || $0 == "/") },
                          fingerprint, file: file, line: line)
        }
        XCTAssertEqual(Set(server.fingerprints).count, server.fingerprints.count, file: file, line: line)
        for cert in vpn.trustedCertificates {
            XCTAssertTrue(cert.count == 64 && cert.unicodeScalars.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) },
                          cert, file: file, line: line)
        }
        XCTAssertEqual(Set(vpn.trustedCertificates).count, vpn.trustedCertificates.count, file: file, line: line)
        let values = [server.alias, server.host, server.username, server.password, server.keyPassphrase,
                      vpn.name, vpn.host, vpn.username, vpn.password, vpn.realm].compactMap { $0?.value }
        for value in values {
            XCTAssertFalse(value.isEmpty, file: file, line: line)
            XCTAssertFalse(value.contains("\n") || value.contains("\r"), file: file, line: line)
        }
    }

    private func show<T>(_ value: PastedValue<T>?) -> String {
        guard let value else { return "nil" }
        return "\(value.value) [\(value.isCertain ? "emin" : "emin değil")]"
    }

    private func assertServer(_ got: PastedServer, _ want: PastedServer, _ name: String, line: UInt) {
        let file: StaticString = #filePath
        XCTAssertEqual(show(got.alias), show(want.alias), "\(name): alias", file: file, line: line)
        XCTAssertEqual(show(got.host), show(want.host), "\(name): host", file: file, line: line)
        XCTAssertEqual(show(got.port), show(want.port), "\(name): port", file: file, line: line)
        XCTAssertEqual(show(got.username), show(want.username), "\(name): username", file: file, line: line)
        XCTAssertEqual(show(got.password), show(want.password), "\(name): password", file: file, line: line)
        XCTAssertEqual(got.privateKey, want.privateKey, "\(name): privateKey", file: file, line: line)
        XCTAssertEqual(show(got.keyPassphrase), show(want.keyPassphrase), "\(name): keyPassphrase", file: file, line: line)
        XCTAssertEqual(got.identityFile, want.identityFile, "\(name): identityFile", file: file, line: line)
        XCTAssertEqual(got.fingerprints, want.fingerprints, "\(name): fingerprints", file: file, line: line)
        XCTAssertEqual(got.isPuTTYKey, want.isPuTTYKey, "\(name): isPuTTYKey", file: file, line: line)
    }

    private func assertVPN(_ got: PastedVPN, _ want: PastedVPN, _ name: String, line: UInt) {
        let file: StaticString = #filePath
        XCTAssertEqual(show(got.name), show(want.name), "\(name): name", file: file, line: line)
        XCTAssertEqual(show(got.host), show(want.host), "\(name): host", file: file, line: line)
        XCTAssertEqual(show(got.port), show(want.port), "\(name): port", file: file, line: line)
        XCTAssertEqual(show(got.username), show(want.username), "\(name): username", file: file, line: line)
        XCTAssertEqual(show(got.password), show(want.password), "\(name): password", file: file, line: line)
        XCTAssertEqual(show(got.realm), show(want.realm), "\(name): realm", file: file, line: line)
        XCTAssertEqual(got.trustedCertificates, want.trustedCertificates, "\(name): trustedCertificates", file: file, line: line)
    }
}

/// Tohumlu, taşınabilir sözde rastgele üreteç: rastgele girdi testi her koşuda aynı dizgileri üretir.
private struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
