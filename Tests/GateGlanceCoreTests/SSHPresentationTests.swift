import XCTest
@testable import GateGlanceCore

final class SSHPresentationTests: XCTestCase {
    // Geçici anahtarlarla üretilmiş açık anahtarlar; iz değerleri `ssh-keygen -l` çıktısıdır.
    private let ed25519 = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICZdTohRRip8NetbGAAZBQFLygoLZTQLsKkWY2LPqqbd"
    private let ed25519Fingerprint = "SHA256:0iNcGlRUrFDR1v0i1etbey/gwQkAH/PQLYmvFbWWHig"
    private let rsa = "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQDF1ehL0x1NBGI+gsSKGzVfwD2rcXNTijvDppO7bhgW2mcFx+/35kPUGvpkiZqesrQdXgHcL5wAbQP9pqZaw0rGyWjM8vSC48HMHjdeqEQsA5r2WZm1Kq8I7n6wGki/F9ihiiHk/lZBwWHCaET9p9v74gNKzd0AwHAcQya/JdDtqMfMfsqqSKj39knA6K3ePUzQtUdE8uAqP/h80eGgTm4lh+KEytZiCiES0RI/r3hTTM9N2VkAmO/VDWUNP6dztO82GKKANaNTDG3BbYwTLVmHEJTjafX6nA1+mFjqU3Fn2Yx2XjEy9cYFNF1Sc5MyQF4cTPSOjkGKR0eBVQKbN/Q9"
    private let rsaFingerprint = "SHA256:ppu2Sn9nvqu0fVlT3U9BKHBqHwjDaPfIeN8s0yS5sCE"

    private func entry(
        mode: SSHMode = .prompt, access: Bool = true, keys: [String] = [], password: Bool = false, key: Bool = false
    ) -> SSHServerEntry {
        SSHServerEntry(
            server: SSHServer(alias: "sunucu1", host: "sunucu1.example.com", username: "deneme", mode: mode, accessEnabled: access, hostKeys: keys),
            hasPassword: password, hasPrivateKey: key, hasPassphrase: false
        )
    }

    private func status(_ entry: SSHServerEntry, session: SSHSessionState? = nil, vpn: SSHPresentation.VPNNeed = .none, bypass: Bool = false) -> SSHPresentation.RowStatus {
        SSHPresentation.rowStatus(entry: entry, session: session, vpn: vpn, bypassWarning: bypass)
    }

    // MARK: Silinen VPN profili

    func testDeletedVPNProfileCountsAsNone() {
        let live = UUID(), gone = UUID()
        XCTAssertEqual(SSHPresentation.resolvedVPN(live, available: [live]), live)
        XCTAssertNil(SSHPresentation.resolvedVPN(gone, available: [live]))
        XCTAssertNil(SSHPresentation.resolvedVPN(nil, available: [live]))
        XCTAssertNil(SSHPresentation.resolvedVPN(live, available: []))

        func need(_ required: UUID?, active: UUID?, on: Bool) -> SSHPresentation.VPNNeed {
            SSHPresentation.vpnNeed(required: required, available: [live], active: active, activeIsOn: on)
        }
        XCTAssertEqual(need(nil, active: nil, on: false), .none)
        XCTAssertEqual(need(live, active: live, on: true), .satisfied)
        XCTAssertEqual(need(live, active: live, on: false), .missing)
        XCTAssertEqual(need(live, active: nil, on: false), .missing)
        // Silinmiş profil için "VPN kapalı" denmez.
        XCTAssertEqual(need(gone, active: nil, on: false), .none)
        XCTAssertEqual(need(gone, active: gone, on: true), .none)
    }

    // MARK: Kip metinleri

    func testModeTexts() {
        XCTAssertEqual(SSHPresentation.modeLabel(.prompt), "Şifreli")
        XCTAssertEqual(SSHPresentation.modeLabel(.passwordless), "Şifresiz")
        XCTAssertEqual(SSHPresentation.modeSentence(.prompt), "Terminal her girişte şifreyi sorar")
        XCTAssertEqual(SSHPresentation.modeSentence(.passwordless), "Bu Mac'teki her program şifre sormadan bağlanabilir")
    }

    func testExampleCommand() {
        XCTAssertEqual(SSHPresentation.exampleCommand(alias: "sunucu1"), "ssh sunucu1")
        XCTAssertEqual(SSHPresentation.exampleCommand(alias: " web-2.test "), "ssh web-2.test")
        XCTAssertEqual(SSHPresentation.exampleCommand(alias: ""), "ssh kısa-ad")
        // Tehlikeli ya da boşluklu adlar örnek olarak da gösterilmez.
        for bad in ["a b", "$(x)", "a;b", "a'b", "../x", "a*"] {
            XCTAssertEqual(SSHPresentation.exampleCommand(alias: bad), "ssh kısa-ad", bad)
        }
    }

    // MARK: Satır durumu

    func testClosedAccessWinsOverEverything() {
        let closed = entry(mode: .passwordless, access: false, keys: [ed25519], password: true)
        let result = status(closed, session: .open, vpn: .missing, bypass: true)
        XCTAssertEqual(result.text, "Erişim kapalı")
        XCTAssertEqual(result.tone, .neutral)
    }

    func testPromptRows() {
        XCTAssertEqual(status(entry()).text, "Şifreli")
        XCTAssertEqual(status(entry(), vpn: .missing).text, "Şifreli · VPN kapalı")
        XCTAssertEqual(status(entry(), vpn: .satisfied).text, "Şifreli")
        let bypass = status(entry(), vpn: .missing, bypass: true)
        XCTAssertEqual(bypass.text, "Şifreli · Anahtarla atlanabilir")
        XCTAssertEqual(bypass.tone, .warning)
        XCTAssertNotNil(bypass.help)
    }

    func testPasswordlessRows() {
        let ready = entry(mode: .passwordless, keys: [ed25519], password: true)
        XCTAssertEqual(status(ready).text, "Hazır")
        XCTAssertEqual(status(ready, session: .closed).text, "Hazır")
        XCTAssertEqual(status(ready).tone, .neutral)
        XCTAssertEqual(status(ready, session: .opening).text, "Şifresiz · Bağlanıyor…")
        let open = status(ready, session: .open)
        XCTAssertEqual(open.text, "Şifresiz · Bağlı")
        XCTAssertEqual(open.tone, .good)
        XCTAssertEqual(status(ready, vpn: .missing).text, "Şifresiz · VPN kapalı")
    }

    // MARK: Ana sayfa durum metni

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Istanbul")!
        return calendar
    }

    /// 26 Aralık 2026 15:00 (İstanbul).
    private var now: Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 15, minute: 0))! }

    private func home(
        _ entry: SSHServerEntry, session: SSHSessionState? = nil, vpn: SSHPresentation.VPNNeed = .none, bypass: Bool = false,
        usage: ServerUsage? = nil, last: Date? = nil
    ) -> String {
        SSHPresentation.homeStatus(
            entry: entry, session: session, vpn: vpn, bypassWarning: bypass, usage: usage, lastEntry: last, now: now, calendar: calendar
        )
    }

    func testHomeStatusForOpenPasswordlessServer() {
        let ready = entry(mode: .passwordless, keys: [ed25519], password: true)
        XCTAssertEqual(home(ready, session: .open, usage: ServerUsage(sessions: 2, programs: ["Claude", "Terminal"])), "Kullanılıyor · 2 oturum")
        XCTAssertEqual(home(ready, session: .open, usage: ServerUsage(sessions: 1)), "Kullanılıyor · 1 oturum")
        XCTAssertEqual(home(ready, session: .open, usage: ServerUsage(sessions: 0)), "Bağlı · boşta")
        // Oturum sayısı ölçülemediyse sayı uydurulmaz.
        XCTAssertEqual(home(ready, session: .open, usage: ServerUsage(sessions: nil)), "Bağlı")
        XCTAssertEqual(home(ready, session: .open), "Bağlı")
    }

    func testHomeStatusReadyShowsLastEntry() {
        let ready = entry(mode: .passwordless, keys: [ed25519], password: true)
        XCTAssertEqual(home(ready), "Hazır")
        XCTAssertEqual(home(ready, session: .closed), "Hazır")
        let today = calendar.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 14, minute: 20))!
        XCTAssertEqual(home(ready, last: today), "Hazır · son giriş 14:20")
        let yesterday = calendar.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 9, minute: 5))!
        XCTAssertEqual(home(ready, last: yesterday), "Hazır · son giriş dün 09:05")
        let older = calendar.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 14, minute: 20))!
        XCTAssertEqual(home(ready, last: older), "Hazır · son giriş 24 Ara 14:20")
        // Son giriş yalnız "Hazır" satırında yazılır.
        XCTAssertEqual(home(ready, session: .open, last: today), "Bağlı")
    }

    func testHomeStatusClosedAccessAndPrompt() {
        let closed = entry(mode: .passwordless, access: false, keys: [ed25519], password: true)
        XCTAssertEqual(home(closed, session: .open, usage: ServerUsage(sessions: 3)), "Kapalı")
        XCTAssertEqual(home(entry(access: false)), "Kapalı")
        XCTAssertEqual(home(entry()), "Terminalde girerken şifre sorar")
        XCTAssertEqual(home(entry(), vpn: .satisfied), "Terminalde girerken şifre sorar")
        XCTAssertEqual(home(entry(), vpn: .missing), "VPN kapalı")
        XCTAssertEqual(home(entry(), bypass: true), "Anahtarla atlanabilir")
    }

    func testHomeStatusProblemsDropTheModePrefix() {
        let ready = entry(mode: .passwordless, keys: [ed25519], key: true)
        XCTAssertEqual(home(ready, session: .opening), "Bağlanıyor…")
        XCTAssertEqual(home(ready, vpn: .missing), "VPN kapalı")
        XCTAssertEqual(home(ready, session: .failed(.wrongCredentials)), "Giriş reddedildi")
        XCTAssertEqual(home(ready, session: .failed(.hostKeyChanged)), "Anahtar değişti")
        XCTAssertEqual(home(entry(mode: .passwordless, keys: [], password: true)), "Anahtar onaysız")
        XCTAssertEqual(home(entry(mode: .passwordless, keys: [ed25519])), "Giriş bilgisi yok")
    }

    func testHomeProgramsText() {
        XCTAssertNil(SSHPresentation.homePrograms(nil))
        XCTAssertNil(SSHPresentation.homePrograms(ServerUsage(sessions: 0)))
        XCTAssertEqual(SSHPresentation.homePrograms(ServerUsage(sessions: 1, programs: ["Claude"])), "Claude")
        XCTAssertEqual(SSHPresentation.homePrograms(ServerUsage(sessions: 2, programs: ["Claude", "Terminal"])), "Claude, Terminal")
        XCTAssertEqual(SSHPresentation.homePrograms(ServerUsage(sessions: 3, programs: ["Claude", "Terminal", "VS Code", "Xcode"])), "Claude, Terminal +2")
    }

    func testPasswordlessProblemsComeFirst() {
        let noKey = entry(mode: .passwordless, keys: [], password: true)
        XCTAssertEqual(status(noKey, session: .open).text, "Şifresiz · Anahtar onaysız")
        XCTAssertEqual(status(noKey).tone, .warning)
        let noSecret = entry(mode: .passwordless, keys: [ed25519])
        XCTAssertEqual(status(noSecret).text, "Şifresiz · Giriş bilgisi yok")
    }

    func testFailureRows() {
        let ready = entry(mode: .passwordless, keys: [ed25519], key: true)
        let wrong = status(ready, session: .failed(.wrongCredentials))
        XCTAssertEqual(wrong.text, "Şifresiz · Giriş reddedildi")
        XCTAssertEqual(wrong.tone, .warning)
        XCTAssertEqual(wrong.help, SSHSessionFailure.wrongCredentials.message)
        let changed = status(ready, session: .failed(.hostKeyChanged))
        XCTAssertEqual(changed.tone, .danger)
        XCTAssertEqual(changed.text, "Şifresiz · Anahtar değişti")
        // Ulaşılamıyor ve VPN kapalı ise asıl sebep VPN'dir.
        XCTAssertEqual(status(ready, session: .failed(.unreachable), vpn: .missing).text, "Şifresiz · VPN kapalı")
        XCTAssertEqual(status(ready, session: .failed(.unreachable), vpn: .satisfied).text, "Şifresiz · Ulaşılamadı")
    }

    func testEveryFailureHasShortText() {
        let all: [SSHSessionFailure] = [.unreachable, .wrongCredentials, .hostKeyChanged, .hostKeyMissing, .serverRefused, .other("x")]
        for failure in all {
            let text = SSHPresentation.shortFailure(failure)
            XCTAssertFalse(text.isEmpty)
            XCTAssertLessThanOrEqual(text.count, 18, text)
        }
        // Ham hata metni satıra taşınmaz.
        XCTAssertEqual(SSHPresentation.shortFailure(.other("ayrıntı")), "Hata")
    }

    // MARK: Şifresiz ön koşulu

    func testPasswordlessBlocker() {
        XCTAssertEqual(SSHPresentation.passwordlessBlocker(entry(keys: [ed25519])), "Şifresiz için önce şifre ya da özel anahtar kaydedin.")
        XCTAssertEqual(SSHPresentation.passwordlessBlocker(entry(password: true)), "Şifresiz için önce sunucu anahtarını onaylayın.")
        XCTAssertNil(SSHPresentation.passwordlessBlocker(entry(keys: [ed25519], key: true)))
    }

    // MARK: Hata metinleri

    func testFailureTextByKind() {
        XCTAssertEqual(SSHPresentation.failureText(SSHServiceError.authorizationRequired, action: .setMode), "Sistem onayı alınamadı; değişiklik yapılmadı.")
        XCTAssertEqual(SSHPresentation.failureText(SSHServiceError.helperUnavailable, action: .load), "Sunucular okunamadı. Yardımcıya ulaşılamadı.")
        XCTAssertEqual(SSHPresentation.failureText(SSHServiceError.helperUnavailable, action: .setAccess), "Yardımcıya ulaşılamadı.")
        XCTAssertEqual(SSHPresentation.failureText(SSHServiceError.aliasInUse, action: .save), SSHServiceError.aliasInUse.message)
        struct Unknown: Error, CustomStringConvertible { var description: String { "ham ayrıntı" } }
        for action in [SSHPresentation.Action.load, .start, .save, .delete, .setMode, .setAccess, .scanHostKey, .installConnector, .removeConnector] {
            let text = SSHPresentation.failureText(Unknown(), action: action)
            XCTAssertFalse(text.contains("ham"), "\(action)")
            XCTAssertTrue(text.hasSuffix(".") || text.hasSuffix("?"), text)
        }
    }

    // MARK: Terminal bağlantısı

    func testConnectorTexts() {
        XCTAssertEqual(SSHPresentation.connectorText(.installed).tone, .good)
        XCTAssertEqual(SSHPresentation.connectorText(.notInstalled).title, "Kurulu değil")
        XCTAssertEqual(SSHPresentation.connectorText(.damaged).tone, .warning)
        XCTAssertFalse(SSHPresentation.connectorText(.damaged).detail.isEmpty)
        XCTAssertFalse(SSHPresentation.connectorText(.unreadable).detail.isEmpty)
        XCTAssertEqual(SSHPresentation.connectorText(nil).title, "Denetleniyor…")
        let moved = SSHPresentation.connectorText(.notAtStart)
        XCTAssertEqual(moved.tone, .warning)
        XCTAssertTrue(moved.detail.contains("Kaldır"), moved.detail)
        let unsupported = SSHPresentation.connectorText(.unsupported("OpenSSH 9.9 gerekir."))
        XCTAssertEqual(unsupported.title, "Kurulamaz")
        XCTAssertEqual(unsupported.detail, "OpenSSH 9.9 gerekir.")
        XCTAssertNotEqual(unsupported.tone, .good)
    }

    func testCardTextForInstalledHelper() {
        let status = TunnelStatus(state: .failed(.helperMissing), profileID: UUID())
        let notInstalled = CardPresentation.text(status: status, noResponse: false, hasProfiles: true, hasPassword: true)
        XCTAssertEqual(notInstalled.title, "Yardımcı kurulu değil")
        let installed = CardPresentation.text(status: status, noResponse: false, hasProfiles: true, hasPassword: true, helperInstalled: true)
        XCTAssertEqual(installed.title, "Yardımcıya bağlanılamadı")
        XCTAssertEqual(installed.detail, SSHPresentation.helperUnreachableDetail)
        // Yardımcıya ulaşılamıyorsa profil listesi de boştur; kart "profil yok" demez.
        let noProfiles = CardPresentation.text(status: status, noResponse: false, hasProfiles: false, hasPassword: false, helperInstalled: true)
        XCTAssertEqual(noProfiles.title, "Yardımcıya bağlanılamadı")
        XCTAssertEqual(CardPresentation.text(status: status, noResponse: false, hasProfiles: false, hasPassword: false).title, "Yardımcı kurulu değil")
        // Kurulu yardımcıda "kurulu değil" denmez; iki olasılık da söylenir.
        XCTAssertTrue(installed.detail?.contains("çalışmıyor") == true)
        XCTAssertTrue(installed.detail?.contains("onaylanmadı") == true)
    }

    // MARK: Sunucu anahtarı

    func testFingerprintMatchesOpenSSH() {
        XCTAssertEqual(SSHHostKeyFormat.fingerprint(ed25519), ed25519Fingerprint)
        XCTAssertEqual(SSHHostKeyFormat.fingerprint(rsa), rsaFingerprint)
        XCTAssertEqual(SSHHostKeyFormat.fingerprint("sunucu1.example.com " + ed25519 + " yorum"), ed25519Fingerprint)
        XCTAssertNil(SSHHostKeyFormat.fingerprint("ssh-ed25519 !!!"))
        XCTAssertNil(SSHHostKeyFormat.fingerprint("rastgele metin"))
        XCTAssertEqual(SSHHostKeyFormat.type(rsa), "ssh-rsa")
    }

    func testNormalizeDropsNameAndComment() {
        XCTAssertEqual(SSHHostKeyFormat.normalize("[sunucu1.example.com]:2222 " + ed25519 + " yorum"), ed25519)
        XCTAssertEqual(SSHHostKeyFormat.normalize(ed25519 + "  "), ed25519)
        XCTAssertNil(SSHHostKeyFormat.normalize(""))
    }

    private func scanned(_ lines: String...) -> [SSHHostKey] {
        lines.map { SSHHostKey(line: $0, fingerprint: SSHHostKeyFormat.fingerprint($0) ?? "?") }
    }

    func testFirstTimeComparison() {
        let result = SSHHostKeyComparison.compare(stored: [], scanned: scanned(ed25519, rsa))
        guard case .firstTime(let new) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(new.map(\.type), ["ssh-ed25519", "ssh-rsa"])
        XCTAssertEqual(new.map(\.fingerprint), [ed25519Fingerprint, rsaFingerprint])
    }

    func testSameIgnoresOrderAndComments() {
        let result = SSHHostKeyComparison.compare(stored: [rsa, ed25519], scanned: scanned(ed25519 + " yorum", rsa))
        guard case .same(let keys) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(keys.count, 2)
    }

    func testChangedAndMissingTypeBothCountAsChange() {
        let other = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
        let changed = SSHHostKeyComparison.compare(stored: [ed25519], scanned: scanned(other))
        guard case .changed(let old, let new) = changed else { return XCTFail("\(changed)") }
        XCTAssertEqual(old.first?.fingerprint, ed25519Fingerprint)
        XCTAssertNotEqual(new.first?.fingerprint, ed25519Fingerprint)

        // Sunucu bir türü artık göstermiyorsa da kullanıcıya sorulur.
        let fewer = SSHHostKeyComparison.compare(stored: [ed25519, rsa], scanned: scanned(ed25519))
        if case .changed = fewer {} else { XCTFail("\(fewer)") }
    }

    func testLinesToStoreAreNormalizedAndUnique() {
        let lines = SSHHostKeyComparison.lines(from: scanned(ed25519 + " yorum", ed25519, rsa))
        XCTAssertEqual(lines, [ed25519, rsa])
    }

    // MARK: Özel anahtar dosyası

    /// Yalnız başlığı geçerli `openssh-key-v1` kabuğu (gizli bölüm sıfır); kaydetme denetimi başlığa bakar.
    private func openSSHKey(cipher: String = "none", kdf: String = "none", rounds: UInt32? = nil, count: UInt32 = 1,
                            type: String = "ssh-ed25519") -> Data {
        func u32(_ value: UInt32) -> [UInt8] { withUnsafeBytes(of: value.bigEndian, Array.init) }
        func string(_ bytes: [UInt8]) -> [UInt8] { u32(UInt32(bytes.count)) + bytes }
        let options = rounds.map { string([UInt8](repeating: 1, count: 16)) + u32($0) } ?? []
        var bytes = Array("openssh-key-v1\u{0}".utf8)
        bytes += string(Array(cipher.utf8)) + string(Array(kdf.utf8)) + string(options) + u32(count)
        bytes += string(string(Array(type.utf8)) + string([UInt8](repeating: 7, count: 32)))
        bytes += string([UInt8](repeating: 0, count: 32))
        let body = Data(bytes).base64EncodedString(options: .lineLength64Characters).replacingOccurrences(of: "\r\n", with: "\n")
        return Data("-----BEGIN OPENSSH PRIVATE KEY-----\n\(body)\n-----END OPENSSH PRIVATE KEY-----\n".utf8)
    }

    private func pem(_ label: String, headers: String = "") -> Data {
        Data("-----BEGIN \(label)-----\n\(headers)MAMCAQA=\n-----END \(label)-----\n".utf8)
    }

    func testKeyFileCheckReadsOpenSSHHeader() {
        XCTAssertEqual(SSHKeyFile.check(openSSHKey()), .ok)
        for type in ["ssh-rsa", "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521"] {
            XCTAssertEqual(SSHKeyFile.check(openSSHKey(type: type)), .ok, type)
        }
        for cipher in ["aes256-ctr", "aes256-cbc", "aes256-gcm@openssh.com", "aes128-ctr"] {
            XCTAssertEqual(SSHKeyFile.check(openSSHKey(cipher: cipher, kdf: "bcrypt", rounds: 16)), .ok, cipher)
        }
        XCTAssertEqual(SSHKeyFile.check(openSSHKey(cipher: "aes256-ctr", kdf: "bcrypt", rounds: UInt32(SSHKeyFile.maxKDFRounds))), .ok)
        let unsupported: [(String, Data)] = [
            ("chacha20", openSSHKey(cipher: "chacha20-poly1305@openssh.com", kdf: "bcrypt", rounds: 16)),
            ("aşırı tur", openSSHKey(cipher: "aes256-ctr", kdf: "bcrypt", rounds: UInt32(SSHKeyFile.maxKDFRounds) + 1)),
            ("en büyük tur", openSSHKey(cipher: "aes256-ctr", kdf: "bcrypt", rounds: .max)),
            ("dsa", openSSHKey(type: "ssh-dss")), ("güvenlik anahtarı", openSSHKey(type: "sk-ssh-ed25519@openssh.com")),
            ("iki anahtar", openSSHKey(count: 2)),
        ]
        for (label, data) in unsupported { XCTAssertEqual(SSHKeyFile.check(data), .unsupported, label) }
        let notAKey: [(String, Data)] = [
            ("gövdesiz", Data("-----BEGIN OPENSSH PRIVATE KEY-----\nAAAA\n-----END OPENSSH PRIVATE KEY-----\n".utf8)),
            ("kapanmayan", Data("-----BEGIN OPENSSH PRIVATE KEY-----\nAAAA\n".utf8)),
            ("sıfır anahtar", openSSHKey(count: 0)), ("sıfır tur", openSSHKey(cipher: "aes256-ctr", kdf: "bcrypt", rounds: 0)),
            ("şifreli ama KDF yok", openSSHKey(cipher: "aes256-ctr", kdf: "none")),
        ]
        for (label, data) in notAKey { XCTAssertEqual(SSHKeyFile.check(data), .notAKey, label) }
    }

    func testKeyFileCheckPEMLabels() {
        for label in ["RSA PRIVATE KEY", "EC PRIVATE KEY", "PRIVATE KEY"] { XCTAssertEqual(SSHKeyFile.check(pem(label)), .ok, label) }
        XCTAssertEqual(SSHKeyFile.check(pem("RSA PRIVATE KEY", headers: "Proc-Type: 4,ENCRYPTED\nDEK-Info: AES-128-CBC,00\n\n")), .unsupported)
        for label in ["ENCRYPTED PRIVATE KEY", "DSA PRIVATE KEY", "BILINMEYEN PRIVATE KEY"] {
            XCTAssertEqual(SSHKeyFile.check(pem(label)), .unsupported, label)
        }
        XCTAssertTrue(SSHKeyFileCheck.unsupported.message?.contains("ssh-keygen -p") == true)
    }

    func testKeyFileCheck() {
        XCTAssertEqual(SSHKeyFile.check(Data(ed25519.utf8)), .publicKey)
        XCTAssertEqual(SSHKeyFile.check(Data("-----BEGIN PUBLIC KEY-----\nx\n-----END PUBLIC KEY-----".utf8)), .publicKey)
        XCTAssertEqual(SSHKeyFile.check(Data("PuTTY-User-Key-File-3: ssh-ed25519\n".utf8)), .unsupported)
        XCTAssertEqual(SSHKeyFile.check(Data("merhaba".utf8)), .notAKey)
        XCTAssertEqual(SSHKeyFile.check(Data()), .notAKey)
        XCTAssertEqual(SSHKeyFile.check(Data(repeating: 65, count: SSHKeyFile.maxBytes + 1)), .tooLarge)
        for result in [SSHKeyFileCheck.publicKey, .tooLarge, .unsupported, .notAKey] { XCTAssertNotNil(result.message) }
        XCTAssertNil(SSHKeyFileCheck.ok.message)
    }

    // MARK: Sır planı

    private let none = SSHCredentialPlanner.Stored(password: false, privateKey: false, passphrase: false)

    private func describe(_ change: SecretChange) -> String {
        switch change {
        case .keep: return "keep"
        case .set(let secret): return "set:" + secret.revealed()
        case .remove: return "remove"
        }
    }

    private func plan(_ input: SSHCredentialPlanner.Input) -> String {
        let result = SSHCredentialPlanner.plan(input)
        return [result.password, result.privateKey, result.passphrase].map(describe).joined(separator: ",")
    }

    func testNewPasswordReplacesStoredKeyAndPassphrase() {
        let stored = SSHCredentialPlanner.Stored(password: false, privateKey: true, passphrase: true)
        let input = SSHCredentialPlanner.Input(kind: .password, stored: stored, password: Secret("yeni"))
        XCTAssertEqual(plan(input), "set:yeni,remove,remove")
        // Kayıtlı olmayan sır için "kaldır" üretilmez.
        XCTAssertEqual(plan(SSHCredentialPlanner.Input(kind: .password, stored: none, password: Secret("yeni"))), "set:yeni,keep,keep")
    }

    func testNewKeyDropsOldPassphraseUnlessNewOneGiven() {
        let stored = SSHCredentialPlanner.Stored(password: true, privateKey: true, passphrase: true)
        let withoutPassphrase = SSHCredentialPlanner.Input(kind: .privateKey, stored: stored, privateKey: Secret("anahtar"))
        XCTAssertEqual(plan(withoutPassphrase), "remove,set:anahtar,remove")
        let withPassphrase = SSHCredentialPlanner.Input(kind: .privateKey, stored: stored, privateKey: Secret("anahtar"), passphrase: Secret("parola"))
        XCTAssertEqual(plan(withPassphrase), "remove,set:anahtar,set:parola")
    }

    func testNothingTypedKeepsEverything() {
        let stored = SSHCredentialPlanner.Stored(password: true, privateKey: true, passphrase: true)
        XCTAssertEqual(plan(SSHCredentialPlanner.Input(kind: .password, stored: stored)), "keep,keep,keep")
        XCTAssertEqual(plan(SSHCredentialPlanner.Input(kind: .privateKey, stored: stored)), "keep,keep,keep")
        // Boş yazılan alan "değiştirme" demektir.
        XCTAssertEqual(plan(SSHCredentialPlanner.Input(kind: .password, stored: stored, password: Secret(""))), "keep,keep,keep")
    }

    func testExplicitRemovals() {
        let stored = SSHCredentialPlanner.Stored(password: true, privateKey: true, passphrase: true)
        var input = SSHCredentialPlanner.Input(kind: .password, stored: stored)
        input.removePassword = true
        XCTAssertEqual(plan(input), "remove,keep,keep")

        // Anahtar kaldırılınca parolası da gider.
        input = SSHCredentialPlanner.Input(kind: .privateKey, stored: stored)
        input.removePrivateKey = true
        XCTAssertEqual(plan(input), "keep,remove,remove")

        input = SSHCredentialPlanner.Input(kind: .privateKey, stored: stored)
        input.removePassphrase = true
        XCTAssertEqual(plan(input), "keep,keep,remove")

        // Kayıtlı olmayanı kaldırma isteği yok sayılır.
        input = SSHCredentialPlanner.Input(kind: .password, stored: none)
        input.removePassword = true
        input.removePrivateKey = true
        input.removePassphrase = true
        XCTAssertEqual(plan(input), "keep,keep,keep")
    }

    func testPassphraseAloneForStoredKey() {
        let stored = SSHCredentialPlanner.Stored(password: false, privateKey: true, passphrase: false)
        let input = SSHCredentialPlanner.Input(kind: .privateKey, stored: stored, passphrase: Secret("parola"))
        XCTAssertEqual(plan(input), "keep,keep,set:parola")
    }

    func testKeepsSecretAndCanLogIn() {
        let stored = SSHCredentialPlanner.Stored(password: true, privateKey: false, passphrase: false)
        let keep = SSHCredentialChanges()
        XCTAssertTrue(SSHCredentialPlanner.keepsSecret(stored: stored, changes: keep))
        XCTAssertTrue(SSHCredentialPlanner.canLogIn(stored: stored, changes: keep))
        let remove = SSHCredentialChanges(password: .remove)
        XCTAssertFalse(SSHCredentialPlanner.keepsSecret(stored: stored, changes: remove))
        XCTAssertFalse(SSHCredentialPlanner.canLogIn(stored: stored, changes: remove))
        // Yalnız parola kalırsa girişe yetmez ama sır kalmış sayılır.
        let onlyPassphrase = SSHCredentialPlanner.Stored(password: false, privateKey: false, passphrase: true)
        XCTAssertTrue(SSHCredentialPlanner.keepsSecret(stored: onlyPassphrase, changes: keep))
        XCTAssertFalse(SSHCredentialPlanner.canLogIn(stored: onlyPassphrase, changes: keep))
        XCTAssertTrue(SSHCredentialPlanner.canLogIn(stored: none, changes: SSHCredentialChanges(privateKey: .set(Secret("k")))))
    }

    // MARK: Form

    func testPortParsing() {
        XCTAssertEqual(SSHFormDraft.parsePort("22"), 22)
        XCTAssertEqual(SSHFormDraft.parsePort(" 2222 "), 2222)
        XCTAssertEqual(SSHFormDraft.parsePort("65535"), 65535)
        for bad in ["", "0", "65536", "-1", "22a", "2 2", "٢٢", "1e3", "+22"] {
            XCTAssertNil(SSHFormDraft.parsePort(bad), bad)
        }
    }

    func testDraftFromServer() {
        let server = SSHServer(alias: "a", host: "h.example.com", port: 2200, username: "u")
        XCTAssertEqual(SSHFormDraft(server: server), SSHFormDraft(alias: "a", host: "h.example.com", port: "2200", username: "u"))
        XCTAssertEqual(SSHFormDraft().port, "22")
    }

    func testFormChecks() {
        let ok = SSHFormChecks.errors(mode: .passwordless, hasHostKeys: true, canLogIn: true, authKind: .password, portValid: true)
        XCTAssertTrue(ok.isEmpty)
        let prompt = SSHFormChecks.errors(mode: .prompt, hasHostKeys: false, canLogIn: false, authKind: .password, portValid: true)
        XCTAssertTrue(prompt.isEmpty, "Şifreli kipte sır ve anahtar zorunlu değil")
        let missing = SSHFormChecks.errors(mode: .passwordless, hasHostKeys: false, canLogIn: false, authKind: .privateKey, portValid: false)
        XCTAssertEqual(Set(missing.keys), [.port, .privateKey, .hostKeys])
        XCTAssertEqual(missing[.privateKey], SSHServiceError.secretMissing.message)
        let password = SSHFormChecks.errors(mode: .passwordless, hasHostKeys: true, canLogIn: false, authKind: .password, portValid: true)
        XCTAssertEqual(Set(password.keys), [.password])
    }

    // MARK: Pencere açıkken değişen kip

    /// Kullanıcı kipe dokunmadıysa ve kayıtlı kip pencere açıldığından beri değiştiyse form kayıtlı kipe çekilir ve
    /// kullanıcıya söylenir; böylece kayıt eski kipi geri yazmaz (ör. menüden Şifreli yapılan sunucu Şifresiz'e dönmez).
    func testModeChangedSinceOpeningRefreshesForm() {
        let refresh = SSHPresentation.modeRefresh(opened: .passwordless, stored: .prompt, edited: .passwordless)
        XCTAssertEqual(refresh?.mode, .prompt)
        XCTAssertEqual(refresh?.notice.contains("Şifreli"), true, refresh?.notice ?? "")
        let other = SSHPresentation.modeRefresh(opened: .prompt, stored: .passwordless, edited: .prompt)
        XCTAssertEqual(other?.mode, .passwordless)
        XCTAssertEqual(other?.notice.contains("Şifresiz"), true, other?.notice ?? "")
    }

    func testModeRefreshLeavesFormAloneOtherwise() {
        // Kayıt değişmedi.
        XCTAssertNil(SSHPresentation.modeRefresh(opened: .prompt, stored: .prompt, edited: .prompt))
        XCTAssertNil(SSHPresentation.modeRefresh(opened: .prompt, stored: .prompt, edited: .passwordless))
        // Kullanıcı kipi kendisi değiştirdi: seçimi geçerli (gerekirse yardımcı onay sorar).
        XCTAssertNil(SSHPresentation.modeRefresh(opened: .prompt, stored: .passwordless, edited: .passwordless))
        XCTAssertNil(SSHPresentation.modeRefresh(opened: .passwordless, stored: .prompt, edited: .prompt))
        // Yeni kayıt ya da kayıt silindi: yenilenecek bir şey yok.
        XCTAssertNil(SSHPresentation.modeRefresh(opened: .prompt, stored: nil, edited: .prompt))
    }

    // MARK: Erişim alanı

    /// Var olan kayıtta erişimi yalnız `setAccess` değiştirir; yeni kayıtta verilen değer geçerlidir.
    func testSavedServerKeepsStoredAccess() {
        let stored = SSHServer(alias: "eski", host: "eski.example.com", username: "deneme", mode: .prompt, accessEnabled: false)
        var incoming = stored
        incoming.alias = "yeni"
        incoming.accessEnabled = true
        let merged = SSHServerRules.applyingStoredAccess(incoming, stored: stored)
        XCTAssertEqual(merged.alias, "yeni")
        XCTAssertFalse(merged.accessEnabled)

        var openStored = stored
        openStored.accessEnabled = true
        incoming.accessEnabled = false
        XCTAssertTrue(SSHServerRules.applyingStoredAccess(incoming, stored: openStored).accessEnabled)

        XCTAssertFalse(SSHServerRules.applyingStoredAccess(incoming, stored: nil).accessEnabled)
        incoming.accessEnabled = true
        XCTAssertTrue(SSHServerRules.applyingStoredAccess(incoming, stored: nil).accessEnabled)
    }
}
