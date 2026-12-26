import CommonCrypto
import CryptoKit
import Darwin
import Foundation
import GateGlanceCore
import Security

/// Kayıtlı özel anahtarın uygulamada açılamama nedeni.
enum SSHKeyLoadError: Error, Equatable {
    /// Parola yanlış ya da şifreli anahtarın parolası kayıtlı değil.
    case wrongPassphrase
    /// Biçim ya da tür desteklenmiyor; ileti ne yapılacağını söyler.
    case unsupported(String)
    /// Bozuk, kesik ya da kendi içinde tutarsız dosya.
    case corrupt

    var message: String {
        switch self {
        case .wrongPassphrase: return SSHSessionFailure.wrongCredentials.message
        case .unsupported(let text): return text
        case .corrupt: return "Kayıtlı özel anahtar okunamadı: dosya bozuk ya da eksik. Anahtar dosyasını yeniden seçin."
        }
    }

    static let encryptedPEM = unsupported(
        "Şifreli PEM anahtarı desteklenmiyor. `ssh-keygen -p -f <dosya>` ile OpenSSH biçimine çevirip yeniden seçin."
    )
    static let dsa = unsupported("DSA anahtarı desteklenmiyor. Yeni bir anahtar üretin: `ssh-keygen -t ed25519`.")
    static let securityKey = unsupported("Donanım güvenlik anahtarı (sk-) desteklenmiyor. Dosyada saklanan bir ed25519, ecdsa ya da rsa anahtarı seçin.")
    static let keyType = unsupported("Bu anahtar türü desteklenmiyor (desteklenen: ed25519, ecdsa, rsa).")
    static let cipher = unsupported(
        "Anahtarın şifreleme yöntemi desteklenmiyor. `ssh-keygen -p -Z aes256-ctr -f <dosya>` ile yeniden şifreleyip seçin."
    )
    static let rounds = unsupported(
        "Anahtarın parola turu çok yüksek (en çok \(SSHKeyFile.maxKDFRounds)). `ssh-keygen -p -a 64 -f <dosya>` ile yeniden şifreleyip seçin."
    )
    static let putty = unsupported("PuTTY anahtarı desteklenmiyor. PuTTYgen ile OpenSSH biçiminde dışa aktarıp seçin.")
    static let multipleKeys = unsupported("Dosyada birden fazla anahtar var; tek anahtarlı dosya seçin.")
    static let rsaSize = unsupported("RSA anahtarı 1024 ile 16384 bit arasında olmalı.")
}

/// Sıfırlanarak bırakılan tampon (çözülmüş anahtar, türetilmiş anahtar, ara değerler).
final class SensitiveBytes {
    let count: Int
    let pointer: UnsafeMutableRawPointer
    private let capacity: Int

    init(count: Int) {
        self.count = count
        capacity = max(count, 1)
        pointer = .allocate(byteCount: capacity, alignment: 16)
        pointer.initializeMemory(as: UInt8.self, repeating: 0, count: capacity)
    }

    convenience init(copying bytes: UnsafeRawBufferPointer) {
        self.init(count: bytes.count)
        if let base = bytes.baseAddress, bytes.count > 0 { pointer.copyMemory(from: base, byteCount: bytes.count) }
    }

    deinit {
        memset_s(pointer, capacity, 0, capacity)
        pointer.deallocate()
    }

    var bytes: UnsafeRawBufferPointer { UnsafeRawBufferPointer(start: pointer, count: count) }
    var mutableBytes: UnsafeMutableRawBufferPointer { UnsafeMutableRawBufferPointer(start: pointer, count: count) }
    subscript(index: Int) -> UInt8 {
        get { pointer.load(fromByteOffset: index, as: UInt8.self) }
        set { pointer.storeBytes(of: newValue, toByteOffset: index, as: UInt8.self) }
    }
}

/// SSH ve DER verisi için sınır denetimli okuyucu. Her uzunluk kalan baytla karşılaştırılır; kesik ya da kocaman
/// uzunluk `corrupt` olur, taşma ve çökme olmaz.
struct WireReader {
    private let data: UnsafeRawBufferPointer
    private(set) var offset = 0

    init(_ data: UnsafeRawBufferPointer) {
        self.data = data
    }

    var remaining: Int { data.count - offset }
    var isAtEnd: Bool { offset == data.count }

    mutating func take(_ count: Int) throws -> UnsafeRawBufferPointer {
        guard count >= 0, count <= remaining else { throw SSHKeyLoadError.corrupt }
        let slice = UnsafeRawBufferPointer(rebasing: data[offset..<(offset + count)])
        offset += count
        return slice
    }

    mutating func byte() throws -> UInt8 { try take(1)[0] }

    mutating func u32() throws -> UInt32 {
        let bytes = try take(4)
        return UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3])
    }

    /// SSH `string`: 4 baytlık uzunluk ve içerik. `max` üstü uzunluk bozuk sayılır.
    mutating func string(max: Int) throws -> UnsafeRawBufferPointer {
        let length = try u32()
        guard length <= UInt32(max) else { throw SSHKeyLoadError.corrupt }
        return try take(Int(length))
    }

    /// Yazdırılabilir ASCII ad (tür, şifre, KDF adları).
    mutating func name(max: Int = 64) throws -> String {
        let bytes = try string(max: max)
        guard bytes.allSatisfy({ $0 > 0x20 && $0 < 0x7f }) else { throw SSHKeyLoadError.corrupt }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// SSH `mpint`: eksi olmayan sayının baştaki sıfırları atılmış büyüklüğü.
    mutating func mpint(maxBytes: Int) throws -> UnsafeRawBufferPointer {
        let bytes = try string(max: maxBytes + 1)
        if let first = bytes.first, first & 0x80 != 0 { throw SSHKeyLoadError.corrupt }
        return BigNumber.stripped(bytes)
    }
}

/// SSH tel biçiminde yazıcı (açık anahtar, imza, ajan iletileri; sır taşımaz).
struct WireWriter {
    private(set) var bytes: [UInt8] = []

    mutating func u32(_ value: UInt32) {
        bytes += [UInt8(truncatingIfNeeded: value >> 24), UInt8(truncatingIfNeeded: value >> 16),
                  UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)]
    }

    mutating func byte(_ value: UInt8) { bytes.append(value) }

    mutating func string<C: Collection>(_ value: C) where C.Element == UInt8 {
        u32(UInt32(value.count))
        bytes += value
    }

    mutating func string(_ text: String) { string(Array(text.utf8)) }

    mutating func mpint<C: Collection>(_ magnitude: C) where C.Element == UInt8 {
        let trimmed = Array(magnitude.drop { $0 == 0 })
        if let first = trimmed.first, first & 0x80 != 0 {
            string([0] + trimmed)
        } else {
            string(trimmed)
        }
    }
}

/// Büyük sayı yardımcıları (RSA'nın CRT üsleri için `d mod (p-1)`).
enum BigNumber {
    static func stripped(_ bytes: UnsafeRawBufferPointer) -> UnsafeRawBufferPointer {
        var start = 0
        while start < bytes.count, bytes[start] == 0 { start += 1 }
        return UnsafeRawBufferPointer(rebasing: bytes[start...])
    }

    /// `a mod m` (büyük uçlu baytlar, m > 0). Bit bit kaydırıp çıkarır; sonuç m uzunluğunda, sıfırlanan tamponda.
    static func modulo(_ a: UnsafeRawBufferPointer, _ m: UnsafeRawBufferPointer) -> SensitiveBytes? {
        let m = stripped(m)
        guard !m.isEmpty else { return nil }
        let length = m.count + 1
        let remainder = SensitiveBytes(count: length)
        let r = remainder.pointer.assumingMemoryBound(to: UInt8.self)
        for byteIndex in 0..<a.count {
            let byte = a[byteIndex]
            var bit = 7
            while bit >= 0 {
                // r = r * 2 + bit
                var carry = (byte >> UInt8(bit)) & 1
                var index = length - 1
                while index >= 0 {
                    let value = r[index]
                    r[index] = (value << 1) | carry
                    carry = value >> 7
                    index -= 1
                }
                if !less(r, length, m) { subtract(r, length, m) }
                bit -= 1
            }
        }
        let result = SensitiveBytes(count: m.count)
        result.pointer.copyMemory(from: r + 1, byteCount: m.count)
        return result
    }

    /// r (uzunluk m+1) < m mi.
    private static func less(_ r: UnsafeMutablePointer<UInt8>, _ length: Int, _ m: UnsafeRawBufferPointer) -> Bool {
        if r[0] != 0 { return false }
        for index in 0..<m.count {
            let left = r[index + 1]
            let right = m[index]
            if left != right { return left < right }
        }
        return false
    }

    private static func subtract(_ r: UnsafeMutablePointer<UInt8>, _ length: Int, _ m: UnsafeRawBufferPointer) {
        var borrow = 0
        var index = length - 1
        var mIndex = m.count - 1
        while index >= 0 {
            let right = mIndex >= 0 ? Int(m[mIndex]) : 0
            var value = Int(r[index]) - right - borrow
            if value < 0 {
                value += 256
                borrow = 1
            } else {
                borrow = 0
            }
            r[index] = UInt8(value)
            index -= 1
            mIndex -= 1
        }
    }
}

/// Uygulamanın içinde tutulan, yalnız imza atan özel anahtar. Anahtar baytları diske, argümana ya da başka sürece
/// gitmez; `wipe()` ile bırakılır (CryptoKit ve SecKey nesneleri kendi belleklerini sıfırlar ya da serbest bırakır).
final class SSHPrivateKey: @unchecked Sendable {
    enum Algorithm: Equatable, Sendable {
        case ed25519
        case ecdsa(Curve)
        case rsa(bits: Int)
    }

    enum Curve: Equatable, Sendable, CaseIterable {
        case p256, p384, p521

        var name: String {
            switch self {
            case .p256: return "nistp256"
            case .p384: return "nistp384"
            case .p521: return "nistp521"
            }
        }

        var typeName: String { "ecdsa-sha2-" + name }

        var fieldBytes: Int {
            switch self {
            case .p256: return 32
            case .p384: return 48
            case .p521: return 66
            }
        }
    }

    private enum Signer {
        case ed25519(Curve25519.Signing.PrivateKey)
        case p256(P256.Signing.PrivateKey)
        case p384(P384.Signing.PrivateKey)
        case p521(P521.Signing.PrivateKey)
        case rsa(SecKey)
    }

    let algorithm: Algorithm
    /// SSH tel biçiminde açık anahtar (ajan kimlik listesinde ve imza isteğinin eşleştirilmesinde).
    let publicBlob: [UInt8]
    private let lock = NSLock()
    private var signer: Signer?

    private init(algorithm: Algorithm, publicBlob: [UInt8], signer: Signer) {
        self.algorithm = algorithm
        self.publicBlob = publicBlob
        self.signer = signer
    }

    var typeName: String {
        switch algorithm {
        case .ed25519: return "ssh-ed25519"
        case .ecdsa(let curve): return curve.typeName
        case .rsa: return "ssh-rsa"
        }
    }

    var isWiped: Bool { lock.withLock { signer == nil } }

    /// Anahtar nesnesini bırakır; sonraki imza istekleri reddedilir.
    func wipe() {
        lock.withLock { signer = nil }
    }

    /// RSA için ajan bayrakları: 4 → rsa-sha2-512, 2 → rsa-sha2-256. SHA-1 (`ssh-rsa`) imzası atılmaz.
    static let flagRSASHA256: UInt32 = 2
    static let flagRSASHA512: UInt32 = 4

    /// İmza: `string algoritma, string imza`. Anahtar bırakılmışsa ya da istek uygun değilse nil.
    func sign(_ data: Data, flags: UInt32) -> [UInt8]? {
        guard let signer = lock.withLock({ self.signer }) else { return nil }
        var writer = WireWriter()
        switch signer {
        case .ed25519(let key):
            guard let signature = try? key.signature(for: data) else { return nil }
            writer.string("ssh-ed25519")
            writer.string(Array(signature))
        case .p256(let key):
            guard let signature = try? key.signature(for: data) else { return nil }
            Self.writeECDSA(&writer, curve: .p256, raw: signature.rawRepresentation)
        case .p384(let key):
            guard let signature = try? key.signature(for: data) else { return nil }
            Self.writeECDSA(&writer, curve: .p384, raw: signature.rawRepresentation)
        case .p521(let key):
            guard let signature = try? key.signature(for: data) else { return nil }
            Self.writeECDSA(&writer, curve: .p521, raw: signature.rawRepresentation)
        case .rsa(let key):
            let algorithm: SecKeyAlgorithm
            let name: String
            if flags & Self.flagRSASHA512 != 0 {
                algorithm = .rsaSignatureMessagePKCS1v15SHA512
                name = "rsa-sha2-512"
            } else if flags & Self.flagRSASHA256 != 0 {
                algorithm = .rsaSignatureMessagePKCS1v15SHA256
                name = "rsa-sha2-256"
            } else {
                return nil
            }
            var error: Unmanaged<CFError>?
            guard let signature = SecKeyCreateSignature(key, algorithm, data as CFData, &error) as Data? else {
                error?.release()
                return nil
            }
            writer.string(name)
            writer.string(Array(signature))
        }
        return writer.bytes
    }

    private static func writeECDSA(_ writer: inout WireWriter, curve: Curve, raw: Data) {
        let size = curve.fieldBytes
        guard raw.count == size * 2 else { return }
        var inner = WireWriter()
        inner.mpint(raw.prefix(size))
        inner.mpint(raw.suffix(size))
        writer.string(curve.typeName)
        writer.string(inner.bytes)
    }

    // MARK: Okuma

    /// Dosya içeriği (ve varsa parola) ile anahtarı açar. Desteklenmeyen tür ve şifreler parola sorulmadan, KDF
    /// çalışmadan reddedilir. Ara tamponlar dönüşte sıfırlanır.
    static func load(_ file: UnsafeRawBufferPointer, passphrase: UnsafeRawBufferPointer?) throws -> SSHPrivateKey {
        guard file.count <= SSHKeyFile.maxBytes else { throw SSHKeyLoadError.corrupt }
        if file.starts(with: Array("PuTTY-User-Key-File".utf8)) { throw SSHKeyLoadError.putty }
        let block = try PEM.parse(file)
        switch block.label {
        case "OPENSSH PRIVATE KEY":
            return try OpenSSHContainer.load(block.body.bytes, passphrase: passphrase)
        case "RSA PRIVATE KEY":
            guard !block.encrypted else { throw SSHKeyLoadError.encryptedPEM }
            return try PKCS.rsaPKCS1(block.body.bytes)
        case "EC PRIVATE KEY":
            guard !block.encrypted else { throw SSHKeyLoadError.encryptedPEM }
            return try PKCS.sec1(block.body.bytes, curve: nil)
        case "PRIVATE KEY":
            guard !block.encrypted else { throw SSHKeyLoadError.encryptedPEM }
            return try PKCS.pkcs8(block.body.bytes)
        case "ENCRYPTED PRIVATE KEY":
            throw SSHKeyLoadError.encryptedPEM
        case "DSA PRIVATE KEY":
            throw SSHKeyLoadError.dsa
        default:
            throw SSHKeyLoadError.keyType
        }
    }

    /// `Secret` girdileriyle; tampon kopyalanmaz.
    static func loadResult(_ file: Secret, passphrase: Secret?) -> Result<SSHPrivateKey, SSHKeyLoadError> {
        file.withUnsafeBytes { fileBytes in
            func run(_ pass: UnsafeRawBufferPointer?) -> Result<SSHPrivateKey, SSHKeyLoadError> {
                do {
                    return .success(try load(fileBytes, passphrase: pass))
                } catch let error as SSHKeyLoadError {
                    return .failure(error)
                } catch {
                    return .failure(.corrupt)
                }
            }
            guard let passphrase else { return run(nil) }
            return passphrase.withUnsafeBytes { run($0) }
        }
    }

    // MARK: Anahtar nesneleri

    static func ed25519(seed: UnsafeRawBufferPointer, expectedPublic: UnsafeRawBufferPointer?) throws -> SSHPrivateKey {
        guard seed.count == 32, let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: seed) else {
            throw SSHKeyLoadError.corrupt
        }
        let publicKey = [UInt8](key.publicKey.rawRepresentation)
        if let expectedPublic { guard publicKey.elementsEqual(expectedPublic) else { throw SSHKeyLoadError.corrupt } }
        var writer = WireWriter()
        writer.string("ssh-ed25519")
        writer.string(publicKey)
        return SSHPrivateKey(algorithm: .ed25519, publicBlob: writer.bytes, signer: .ed25519(key))
    }

    /// `scalar` baştaki sıfırları atılmış olabilir; alan boyuna sola sıfırla doldurulur.
    static func ecdsa(curve: Curve, scalar: UnsafeRawBufferPointer, expectedPoint: UnsafeRawBufferPointer?) throws -> SSHPrivateKey {
        let magnitude = BigNumber.stripped(scalar)
        guard !magnitude.isEmpty, magnitude.count <= curve.fieldBytes else { throw SSHKeyLoadError.corrupt }
        let padded = SensitiveBytes(count: curve.fieldBytes)
        padded.pointer.advanced(by: curve.fieldBytes - magnitude.count).copyMemory(from: magnitude.baseAddress!, byteCount: magnitude.count)
        let signer: Signer
        let point: Data
        do {
            switch curve {
            case .p256:
                let key = try P256.Signing.PrivateKey(rawRepresentation: padded.bytes)
                signer = .p256(key)
                point = key.publicKey.x963Representation
            case .p384:
                let key = try P384.Signing.PrivateKey(rawRepresentation: padded.bytes)
                signer = .p384(key)
                point = key.publicKey.x963Representation
            case .p521:
                let key = try P521.Signing.PrivateKey(rawRepresentation: padded.bytes)
                signer = .p521(key)
                point = key.publicKey.x963Representation
            }
        } catch {
            throw SSHKeyLoadError.corrupt
        }
        if let expectedPoint { guard point.elementsEqual(expectedPoint) else { throw SSHKeyLoadError.corrupt } }
        var writer = WireWriter()
        writer.string(curve.typeName)
        writer.string(curve.name)
        writer.string(Array(point))
        return SSHPrivateKey(algorithm: .ecdsa(curve), publicBlob: writer.bytes, signer: signer)
    }

    struct RSAParts {
        var n: UnsafeRawBufferPointer
        var e: UnsafeRawBufferPointer
        var d: UnsafeRawBufferPointer
        var p: UnsafeRawBufferPointer
        var q: UnsafeRawBufferPointer
        /// q⁻¹ mod p (OpenSSH `iqmp`, PKCS#1 `coefficient`).
        var qInverse: UnsafeRawBufferPointer
    }

    /// PKCS#1 `RSAPrivateKey` yeniden kurulur (CRT üsleri hesaplanır) ve SecKey'e verilir. DER tamponu sıfırlanır.
    static func rsa(_ parts: RSAParts) throws -> SSHPrivateKey {
        let n = BigNumber.stripped(parts.n)
        let e = BigNumber.stripped(parts.e)
        let p = BigNumber.stripped(parts.p)
        let q = BigNumber.stripped(parts.q)
        guard let top = n.first else { throw SSHKeyLoadError.corrupt }
        let bits = n.count * 8 - top.leadingZeroBitCount
        guard bits >= 1024, bits <= 16384 else { throw SSHKeyLoadError.rsaSize }
        guard !e.isEmpty, e.count <= 8, let pLast = p.last, let qLast = q.last, pLast & 1 == 1, qLast & 1 == 1,
              !BigNumber.stripped(parts.d).isEmpty, !BigNumber.stripped(parts.qInverse).isEmpty else {
            throw SSHKeyLoadError.corrupt
        }
        let pMinusOne = SensitiveBytes(copying: p)
        pMinusOne[p.count - 1] = pLast - 1
        let qMinusOne = SensitiveBytes(copying: q)
        qMinusOne[q.count - 1] = qLast - 1
        guard let dp = BigNumber.modulo(parts.d, pMinusOne.bytes), let dq = BigNumber.modulo(parts.d, qMinusOne.bytes) else {
            throw SSHKeyLoadError.corrupt
        }
        let integers = [n, e, BigNumber.stripped(parts.d), p, q, dp.bytes, dq.bytes, BigNumber.stripped(parts.qInverse)]
        let der = DER.rsaPrivateKey(integers)
        let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPrivate] as CFDictionary
        var error: Unmanaged<CFError>?
        let key: SecKey? = withExtendedLifetime(der) {
            guard let data = CFDataCreateWithBytesNoCopy(nil, der.pointer.assumingMemoryBound(to: UInt8.self), der.count, kCFAllocatorNull) else {
                return nil
            }
            return SecKeyCreateWithData(data, attributes, &error)
        }
        error?.release()
        guard let key, SecKeyIsAlgorithmSupported(key, .sign, .rsaSignatureMessagePKCS1v15SHA256) else {
            throw SSHKeyLoadError.corrupt
        }
        var writer = WireWriter()
        writer.string("ssh-rsa")
        writer.mpint(e)
        writer.mpint(n)
        return SSHPrivateKey(algorithm: .rsa(bits: bits), publicBlob: writer.bytes, signer: .rsa(key))
    }
}

// MARK: PEM

enum PEM {
    struct Block {
        var label: String
        /// Eski PEM şifrelemesi (`Proc-Type: 4,ENCRYPTED`).
        var encrypted: Bool
        var body: SensitiveBytes
    }

    /// İlk `-----BEGIN X-----` bloğunu çözer. Başlık satırları (eski PEM) atlanır; gövde sıfırlanan tampona çözülür.
    static func parse(_ file: UnsafeRawBufferPointer) throws -> Block {
        var lines: [Range<Int>] = []
        var start = 0
        for index in 0..<file.count where file[index] == 0x0A {
            lines.append(start..<index)
            start = index + 1
        }
        if start < file.count { lines.append(start..<file.count) }
        func text(_ range: Range<Int>) -> String {
            var end = range.upperBound
            while end > range.lowerBound, file[end - 1] == 0x0D || file[end - 1] == 0x20 || file[end - 1] == 0x09 { end -= 1 }
            guard end - range.lowerBound <= 128 else { return "" }
            return String(decoding: UnsafeRawBufferPointer(rebasing: file[range.lowerBound..<end]), as: UTF8.self)
        }
        let beginPrefix = "-----BEGIN "
        guard let beginIndex = lines.firstIndex(where: { text($0).hasPrefix(beginPrefix) }) else { throw SSHKeyLoadError.corrupt }
        let beginLine = text(lines[beginIndex])
        guard beginLine.hasSuffix("-----"), beginLine.count > beginPrefix.count + 5 else { throw SSHKeyLoadError.corrupt }
        let label = String(beginLine.dropFirst(beginPrefix.count).dropLast(5))
        guard label.count <= 64, label.allSatisfy({ $0.isASCII && ($0.isUppercase || $0 == " " || $0.isNumber) }) else {
            throw SSHKeyLoadError.corrupt
        }
        let endLine = "-----END \(label)-----"
        guard let endIndex = lines[(beginIndex + 1)...].firstIndex(where: { text($0) == endLine }) else { throw SSHKeyLoadError.corrupt }
        var bodyStart = beginIndex + 1
        var encrypted = false
        // Eski PEM başlıkları: "Ad: değer" satırları, ardından boş satır.
        if bodyStart < endIndex, text(lines[bodyStart]).contains(":") {
            while bodyStart < endIndex, !text(lines[bodyStart]).isEmpty {
                let header = text(lines[bodyStart])
                guard header.contains(":") else { throw SSHKeyLoadError.corrupt }
                if header.hasPrefix("Proc-Type:"), header.contains("ENCRYPTED") { encrypted = true }
                bodyStart += 1
            }
        }
        guard bodyStart <= endIndex else { throw SSHKeyLoadError.corrupt }
        let lower = bodyStart < endIndex ? lines[bodyStart].lowerBound : lines[endIndex].lowerBound
        let upper = lines[endIndex].lowerBound
        let body = try Base64.decode(UnsafeRawBufferPointer(rebasing: file[lower..<upper]))
        return Block(label: label, encrypted: encrypted, body: body)
    }
}

enum Base64 {
    private static func value(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x41...0x5A: return byte - 0x41
        case 0x61...0x7A: return byte - 0x61 + 26
        case 0x30...0x39: return byte - 0x30 + 52
        case 0x2B: return 62
        case 0x2F: return 63
        default: return nil
        }
    }

    /// Boşluk ve satır sonları atlanır; başka karakter ya da yanlış dolgu bozuk sayılır.
    static func decode(_ text: UnsafeRawBufferPointer) throws -> SensitiveBytes {
        var symbols = 0
        var padding = 0
        for byte in text {
            if byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09 { continue }
            if byte == 0x3D {
                padding += 1
                continue
            }
            guard padding == 0, value(byte) != nil else { throw SSHKeyLoadError.corrupt }
            symbols += 1
        }
        guard symbols > 0, padding <= 2, (symbols + padding) % 4 == 0 else { throw SSHKeyLoadError.corrupt }
        let output = SensitiveBytes(count: (symbols + padding) / 4 * 3 - padding)
        var accumulator: UInt32 = 0
        var bits = 0
        var index = 0
        for byte in text {
            guard let digit = value(byte) else { continue }
            accumulator = (accumulator << 6) | UInt32(digit)
            bits += 6
            if bits >= 8 {
                bits -= 8
                guard index < output.count else { throw SSHKeyLoadError.corrupt }
                output[index] = UInt8(truncatingIfNeeded: accumulator >> UInt32(bits))
                index += 1
            }
        }
        accumulator = 0
        guard index == output.count else { throw SSHKeyLoadError.corrupt }
        return output
    }
}

// MARK: openssh-key-v1

enum OpenSSHContainer {
    static let magic = Array("openssh-key-v1\u{0}".utf8)

    enum KeyType: Equatable {
        case ed25519
        case ecdsa(SSHPrivateKey.Curve)
        case rsa

        var name: String {
            switch self {
            case .ed25519: return "ssh-ed25519"
            case .ecdsa(let curve): return curve.typeName
            case .rsa: return "ssh-rsa"
            }
        }

        /// Açık anahtar türünden; desteklenmeyen türler parola sorulmadan reddedilir.
        static func from(_ name: String) throws -> KeyType {
            switch name {
            case "ssh-ed25519": return .ed25519
            case "ssh-rsa": return .rsa
            case "ssh-dss": throw SSHKeyLoadError.dsa
            default:
                if let curve = SSHPrivateKey.Curve.allCases.first(where: { $0.typeName == name }) { return .ecdsa(curve) }
                if name.hasPrefix("sk-") { throw SSHKeyLoadError.securityKey }
                throw SSHKeyLoadError.keyType
            }
        }
    }

    struct Cipher {
        enum Mode { case none, ctr, cbc, gcm }
        var mode: Mode
        var keyLength: Int
        var ivLength: Int
        var blockSize: Int
        var tagLength: Int

        static func named(_ name: String) throws -> Cipher {
            switch name {
            case "none": return Cipher(mode: .none, keyLength: 0, ivLength: 0, blockSize: 8, tagLength: 0)
            case "aes128-ctr": return Cipher(mode: .ctr, keyLength: 16, ivLength: 16, blockSize: 16, tagLength: 0)
            case "aes192-ctr": return Cipher(mode: .ctr, keyLength: 24, ivLength: 16, blockSize: 16, tagLength: 0)
            case "aes256-ctr": return Cipher(mode: .ctr, keyLength: 32, ivLength: 16, blockSize: 16, tagLength: 0)
            case "aes128-cbc": return Cipher(mode: .cbc, keyLength: 16, ivLength: 16, blockSize: 16, tagLength: 0)
            case "aes192-cbc": return Cipher(mode: .cbc, keyLength: 24, ivLength: 16, blockSize: 16, tagLength: 0)
            case "aes256-cbc": return Cipher(mode: .cbc, keyLength: 32, ivLength: 16, blockSize: 16, tagLength: 0)
            case "aes128-gcm@openssh.com": return Cipher(mode: .gcm, keyLength: 16, ivLength: 12, blockSize: 16, tagLength: 16)
            case "aes256-gcm@openssh.com": return Cipher(mode: .gcm, keyLength: 32, ivLength: 12, blockSize: 16, tagLength: 16)
            default: throw SSHKeyLoadError.cipher
            }
        }
    }

    /// Dosya en çok 64 KB; uzunluk sınırları bunun altında tutulur.
    static let maxPublicBlob = 16 * 1024

    static func load(_ blob: UnsafeRawBufferPointer, passphrase: UnsafeRawBufferPointer?) throws -> SSHPrivateKey {
        var reader = WireReader(blob)
        guard try reader.take(magic.count).elementsEqual(magic) else { throw SSHKeyLoadError.corrupt }
        let cipherName = try reader.name()
        let kdfName = try reader.name()
        let kdfOptions = try reader.string(max: 2048)
        let keyCount = try reader.u32()
        guard keyCount >= 1 else { throw SSHKeyLoadError.corrupt }
        guard keyCount == 1 else { throw SSHKeyLoadError.multipleKeys }
        let publicBlob = try reader.string(max: maxPublicBlob)
        var publicReader = WireReader(publicBlob)
        let type = try KeyType.from(try publicReader.name())
        let cipher = try Cipher.named(cipherName)
        let available = reader.remaining
        let encrypted = try reader.string(max: available)
        let tag = try reader.take(cipher.tagLength)
        guard reader.isAtEnd, encrypted.count >= cipher.blockSize, encrypted.count % cipher.blockSize == 0 else {
            throw SSHKeyLoadError.corrupt
        }

        let plain: SensitiveBytes
        if cipher.mode == .none {
            guard kdfName == "none", kdfOptions.isEmpty else { throw SSHKeyLoadError.corrupt }
            plain = SensitiveBytes(copying: encrypted)
        } else {
            guard kdfName == "bcrypt" else { throw kdfName == "none" ? SSHKeyLoadError.corrupt : SSHKeyLoadError.cipher }
            var options = WireReader(kdfOptions)
            let salt = try options.string(max: BcryptPBKDF.maxSaltBytes)
            let rounds = try options.u32()
            guard options.isAtEnd, !salt.isEmpty, rounds >= 1 else { throw SSHKeyLoadError.corrupt }
            guard rounds <= UInt32(BcryptPBKDF.maxRounds) else { throw SSHKeyLoadError.rounds }
            guard let passphrase, !passphrase.isEmpty else { throw SSHKeyLoadError.wrongPassphrase }
            let material = SensitiveBytes(count: cipher.keyLength + cipher.ivLength)
            do {
                try BcryptPBKDF.derive(password: passphrase, salt: salt, rounds: Int(rounds), into: material.mutableBytes)
            } catch {
                throw SSHKeyLoadError.corrupt
            }
            let key = UnsafeRawBufferPointer(rebasing: material.bytes[0..<cipher.keyLength])
            let iv = UnsafeRawBufferPointer(rebasing: material.bytes[cipher.keyLength...])
            plain = try decrypt(cipher, encrypted, tag: tag, key: key, iv: iv)
        }

        var inner = WireReader(plain.bytes)
        let check1 = try inner.u32()
        let check2 = try inner.u32()
        guard check1 == check2 else {
            throw cipher.mode == .none ? SSHKeyLoadError.corrupt : SSHKeyLoadError.wrongPassphrase
        }
        guard try inner.name() == type.name else { throw SSHKeyLoadError.corrupt }
        let key: SSHPrivateKey
        switch type {
        case .ed25519:
            let publicKey = try inner.string(max: 32)
            let secret = try inner.string(max: 64)
            guard publicKey.count == 32, secret.count == 64,
                  UnsafeRawBufferPointer(rebasing: secret[32...]).elementsEqual(publicKey) else { throw SSHKeyLoadError.corrupt }
            key = try SSHPrivateKey.ed25519(seed: UnsafeRawBufferPointer(rebasing: secret[0..<32]), expectedPublic: publicKey)
        case .ecdsa(let curve):
            guard try inner.name() == curve.name else { throw SSHKeyLoadError.corrupt }
            let point = try inner.string(max: 1 + 2 * curve.fieldBytes)
            let scalar = try inner.mpint(maxBytes: curve.fieldBytes)
            key = try SSHPrivateKey.ecdsa(curve: curve, scalar: scalar, expectedPoint: point)
        case .rsa:
            let limit = 16384 / 8 + 1
            let n = try inner.mpint(maxBytes: limit)
            let e = try inner.mpint(maxBytes: limit)
            let d = try inner.mpint(maxBytes: limit)
            let iqmp = try inner.mpint(maxBytes: limit)
            let p = try inner.mpint(maxBytes: limit)
            let q = try inner.mpint(maxBytes: limit)
            key = try SSHPrivateKey.rsa(.init(n: n, e: e, d: d, p: p, q: q, qInverse: iqmp))
        }
        guard key.publicBlob.elementsEqual(publicBlob) else {
            key.wipe()
            throw SSHKeyLoadError.corrupt
        }
        _ = try inner.string(max: 4096)  // yorum
        // Dolgu: 1, 2, 3, ...
        var expected: UInt8 = 1
        while !inner.isAtEnd {
            guard try inner.byte() == expected else {
                key.wipe()
                throw SSHKeyLoadError.corrupt
            }
            expected &+= 1
        }
        return key
    }

    /// Şifre çözme; GCM etiketi tutmazsa parola yanlıştır.
    static func decrypt(_ cipher: Cipher, _ encrypted: UnsafeRawBufferPointer, tag: UnsafeRawBufferPointer,
                        key: UnsafeRawBufferPointer, iv: UnsafeRawBufferPointer) throws -> SensitiveBytes {
        let output = SensitiveBytes(count: encrypted.count)
        switch cipher.mode {
        case .none:
            output.pointer.copyMemory(from: encrypted.baseAddress!, byteCount: encrypted.count)
        case .cbc:
            var moved = 0
            let status = CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), 0, key.baseAddress, key.count,
                                 iv.baseAddress, encrypted.baseAddress, encrypted.count, output.pointer, output.count, &moved)
            guard status == kCCSuccess, moved == encrypted.count else { throw SSHKeyLoadError.corrupt }
        case .ctr:
            try ctr(encrypted, key: key, iv: iv, into: output)
        case .gcm:
            do {
                let nonce = try AES.GCM.Nonce(data: iv)
                let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: encrypted, tag: tag)
                var opened = try AES.GCM.open(box, using: SymmetricKey(data: key))
                defer { opened.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
                guard opened.count == output.count else { throw SSHKeyLoadError.corrupt }
                opened.withUnsafeBytes { output.pointer.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
            } catch let error as SSHKeyLoadError {
                throw error
            } catch CryptoKitError.authenticationFailure {
                throw SSHKeyLoadError.wrongPassphrase
            } catch {
                throw SSHKeyLoadError.corrupt
            }
        }
        return output
    }

    /// AES-CTR: büyük uçlu 128 bit sayaç, ECB ile şifrelenip veriyle XOR'lanır.
    private static func ctr(_ input: UnsafeRawBufferPointer, key: UnsafeRawBufferPointer, iv: UnsafeRawBufferPointer,
                            into output: SensitiveBytes) throws {
        var cryptor: CCCryptorRef?
        guard CCCryptorCreate(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode),
                              key.baseAddress, key.count, nil, &cryptor) == kCCSuccess, let cryptor else {
            throw SSHKeyLoadError.corrupt
        }
        defer { CCCryptorRelease(cryptor) }
        let counter = SensitiveBytes(copying: iv)
        let stream = SensitiveBytes(count: 16)
        var offset = 0
        while offset < input.count {
            var moved = 0
            guard CCCryptorUpdate(cryptor, counter.pointer, 16, stream.pointer, 16, &moved) == kCCSuccess, moved == 16 else {
                throw SSHKeyLoadError.corrupt
            }
            let count = min(16, input.count - offset)
            for index in 0..<count { output[offset + index] = input[offset + index] ^ stream[index] }
            offset += count
            var position = 15
            while position >= 0 {
                counter[position] &+= 1
                if counter[position] != 0 { break }
                position -= 1
            }
        }
    }
}

// MARK: PKCS#1, PKCS#8, SEC1

enum DER {
    struct Element {
        var tag: UInt8
        var content: UnsafeRawBufferPointer
    }

    /// Tek TLV öğesi; belirsiz uzunluk ve 4 bayttan uzun uzunluk alanı bozuk sayılır.
    static func element(_ reader: inout WireReader) throws -> Element {
        let tag = try reader.byte()
        let first = try reader.byte()
        var length = 0
        if first < 0x80 {
            length = Int(first)
        } else {
            let count = Int(first & 0x7f)
            guard count >= 1, count <= 4 else { throw SSHKeyLoadError.corrupt }
            for _ in 0..<count { length = (length << 8) | Int(try reader.byte()) }
        }
        return Element(tag: tag, content: try reader.take(length))
    }

    static func expect(_ reader: inout WireReader, tag: UInt8) throws -> UnsafeRawBufferPointer {
        let element = try element(&reader)
        guard element.tag == tag else { throw SSHKeyLoadError.corrupt }
        return element.content
    }

    /// Eksi olmayan INTEGER'ın büyüklüğü.
    static func unsignedInteger(_ reader: inout WireReader) throws -> UnsafeRawBufferPointer {
        let content = try expect(&reader, tag: 0x02)
        guard let first = content.first, first & 0x80 == 0 else { throw SSHKeyLoadError.corrupt }
        return BigNumber.stripped(content)
    }

    static func smallInteger(_ reader: inout WireReader) throws -> Int {
        let magnitude = try unsignedInteger(&reader)
        guard magnitude.count <= 2 else { throw SSHKeyLoadError.corrupt }
        return magnitude.reduce(0) { $0 << 8 | Int($1) }
    }

    /// PKCS#1 `RSAPrivateKey` (sürüm 0) sıfırlanan tampona yazılır.
    static func rsaPrivateKey(_ integers: [UnsafeRawBufferPointer]) -> SensitiveBytes {
        func lengthSize(_ length: Int) -> Int { length < 0x80 ? 1 : (length <= 0xff ? 2 : (length <= 0xffff ? 3 : 4)) }
        func integerContent(_ value: UnsafeRawBufferPointer) -> Int {
            guard let first = value.first else { return 1 }
            return value.count + (first & 0x80 != 0 ? 1 : 0)
        }
        let contents = [3] + integers.map { 1 + lengthSize(integerContent($0)) + integerContent($0) }
        let sequenceLength = contents.reduce(0, +)
        let total = 1 + lengthSize(sequenceLength) + sequenceLength
        let output = SensitiveBytes(count: total)
        var offset = 0
        func put(_ byte: UInt8) {
            output[offset] = byte
            offset += 1
        }
        func putLength(_ length: Int) {
            switch lengthSize(length) {
            case 1: put(UInt8(length))
            case 2: put(0x81); put(UInt8(length))
            case 3: put(0x82); put(UInt8(length >> 8)); put(UInt8(length & 0xff))
            default: put(0x83); put(UInt8(length >> 16)); put(UInt8((length >> 8) & 0xff)); put(UInt8(length & 0xff))
            }
        }
        put(0x30)
        putLength(sequenceLength)
        put(0x02); put(0x01); put(0x00)
        for value in integers {
            put(0x02)
            putLength(integerContent(value))
            if value.isEmpty {
                put(0)
            } else {
                if value[0] & 0x80 != 0 { put(0) }
                for byte in value { put(byte) }
            }
        }
        return output
    }
}

enum PKCS {
    static let rsaEncryption: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01]
    static let ecPublicKey: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01]
    static let ed25519: [UInt8] = [0x2B, 0x65, 0x70]
    static let dsa: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x38, 0x04, 0x01]
    static let curves: [([UInt8], SSHPrivateKey.Curve)] = [
        ([0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07], .p256),
        ([0x2B, 0x81, 0x04, 0x00, 0x22], .p384),
        ([0x2B, 0x81, 0x04, 0x00, 0x23], .p521),
    ]

    static let primeField: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x01, 0x01]
    /// Açık parametreli eğriler (LibreSSL'li ssh-keygen PEM'i böyle yazar) asal ve mertebeden tanınır.
    static let explicitCurves: [(prime: String, order: String, curve: SSHPrivateKey.Curve)] = [
        ("FFFFFFFF00000001000000000000000000000000FFFFFFFFFFFFFFFFFFFFFFFF",
         "FFFFFFFF00000000FFFFFFFFFFFFFFFFBCE6FAADA7179E84F3B9CAC2FC632551", .p256),
        ("FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFFFF0000000000000000FFFFFFFF",
         "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFC7634D81F4372DDF581A0DB248B0A77AECEC196ACCC52973", .p384),
        ("01" + String(repeating: "FF", count: 65),
         "01FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFA51868783BF2F966B7FCC0148F709A5D03BB5C9B8899C47AEBB6FB71E91386409", .p521),
    ]

    static func curve(_ oid: UnsafeRawBufferPointer) throws -> SSHPrivateKey.Curve {
        guard let match = curves.first(where: { $0.0.elementsEqual(oid) }) else { throw SSHKeyLoadError.keyType }
        return match.1
    }

    /// `ECParameters`: ya eğri adı (OID) ya da açık parametreler (sürüm, asal alan, a/b, taban noktası, mertebe).
    static func curve(parameters reader: inout WireReader) throws -> SSHPrivateKey.Curve {
        let element = try DER.element(&reader)
        if element.tag == 0x06 { return try curve(element.content) }
        guard element.tag == 0x30 else { throw SSHKeyLoadError.corrupt }
        var explicit = WireReader(element.content)
        guard try DER.smallInteger(&explicit) == 1 else { throw SSHKeyLoadError.corrupt }
        var field = WireReader(try DER.expect(&explicit, tag: 0x30))
        guard try DER.expect(&field, tag: 0x06).elementsEqual(primeField) else { throw SSHKeyLoadError.keyType }
        let prime = try DER.unsignedInteger(&field)
        _ = try DER.expect(&explicit, tag: 0x30)  // a, b
        _ = try DER.expect(&explicit, tag: 0x04)  // taban noktası: türetilen açık anahtar [1] ile karşılaştırılır
        let order = try DER.unsignedInteger(&explicit)
        func same(_ value: UnsafeRawBufferPointer, _ hex: String) -> Bool {
            let digits = Array(hex.utf8)
            guard digits.count == value.count * 2 else { return false }
            return value.indices.allSatisfy { index in
                UInt8(String(decoding: digits[(index * 2)..<(index * 2 + 2)], as: UTF8.self), radix: 16) == value[index]
            }
        }
        guard let match = explicitCurves.first(where: { same(prime, $0.prime) && same(order, $0.order) }) else {
            throw SSHKeyLoadError.keyType
        }
        return match.curve
    }

    static func rsaPKCS1(_ der: UnsafeRawBufferPointer) throws -> SSHPrivateKey {
        var outer = WireReader(der)
        var reader = WireReader(try DER.expect(&outer, tag: 0x30))
        let version = try DER.smallInteger(&reader)
        guard version == 0 else { throw version == 1 ? SSHKeyLoadError.keyType : SSHKeyLoadError.corrupt }
        let n = try DER.unsignedInteger(&reader)
        let e = try DER.unsignedInteger(&reader)
        let d = try DER.unsignedInteger(&reader)
        let p = try DER.unsignedInteger(&reader)
        let q = try DER.unsignedInteger(&reader)
        _ = try DER.unsignedInteger(&reader)  // dp: yeniden hesaplanır
        _ = try DER.unsignedInteger(&reader)  // dq
        let qInverse = try DER.unsignedInteger(&reader)
        guard reader.isAtEnd else { throw SSHKeyLoadError.corrupt }
        return try SSHPrivateKey.rsa(.init(n: n, e: e, d: d, p: p, q: q, qInverse: qInverse))
    }

    /// SEC1 `ECPrivateKey`. Eğri ya içinde ([0]) ya da PKCS#8 parametresinde gelir.
    static func sec1(_ der: UnsafeRawBufferPointer, curve outerCurve: SSHPrivateKey.Curve?) throws -> SSHPrivateKey {
        var outer = WireReader(der)
        var reader = WireReader(try DER.expect(&outer, tag: 0x30))
        guard try DER.smallInteger(&reader) == 1 else { throw SSHKeyLoadError.corrupt }
        let scalar = try DER.expect(&reader, tag: 0x04)
        var curve = outerCurve
        var point: UnsafeRawBufferPointer?
        while !reader.isAtEnd {
            let element = try DER.element(&reader)
            var inner = WireReader(element.content)
            switch element.tag {
            case 0xA0:
                let named = try PKCS.curve(parameters: &inner)
                guard curve == nil || curve == named else { throw SSHKeyLoadError.corrupt }
                curve = named
            case 0xA1:
                let bits = try DER.expect(&inner, tag: 0x03)
                guard bits.first == 0, bits.count > 1 else { throw SSHKeyLoadError.corrupt }
                point = UnsafeRawBufferPointer(rebasing: bits[1...])
            default:
                break
            }
        }
        guard let curve else { throw SSHKeyLoadError.corrupt }
        return try SSHPrivateKey.ecdsa(curve: curve, scalar: scalar, expectedPoint: point)
    }

    static func pkcs8(_ der: UnsafeRawBufferPointer) throws -> SSHPrivateKey {
        var outer = WireReader(der)
        var reader = WireReader(try DER.expect(&outer, tag: 0x30))
        let version = try DER.smallInteger(&reader)
        guard version == 0 || version == 1 else { throw SSHKeyLoadError.corrupt }
        var algorithm = WireReader(try DER.expect(&reader, tag: 0x30))
        let oid = try DER.expect(&algorithm, tag: 0x06)
        let privateKey = try DER.expect(&reader, tag: 0x04)
        if oid.elementsEqual(rsaEncryption) { return try rsaPKCS1(privateKey) }
        if oid.elementsEqual(ecPublicKey) {
            let curve = try PKCS.curve(parameters: &algorithm)
            return try sec1(privateKey, curve: curve)
        }
        if oid.elementsEqual(ed25519) {
            var inner = WireReader(privateKey)
            let seed = try DER.expect(&inner, tag: 0x04)
            guard inner.isAtEnd else { throw SSHKeyLoadError.corrupt }
            return try SSHPrivateKey.ed25519(seed: seed, expectedPublic: nil)
        }
        if oid.elementsEqual(dsa) { throw SSHKeyLoadError.dsa }
        throw SSHKeyLoadError.keyType
    }
}
