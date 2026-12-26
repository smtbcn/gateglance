import CryptoKit
import Foundation

public enum KeyKind: String, Codable, Sendable {
    case file
    case secureEnclave
}

/// Anahtar dosyasının içeriği. Anahtarın hangi sağlayıcıyla saklandığı ilk oluşturmada kaydedilir.
public struct KeyRecord: Codable, Equatable, Sendable {
    public var version = 1
    public var kind: KeyKind
    /// `file`: ham 32 bayt anahtar.
    public var fileKey: Data?
    /// `secureEnclave`: sarılmış anahtar.
    public var wrapped: SecureEnclaveWrapped?

    public struct SecureEnclaveWrapped: Codable, Equatable, Sendable {
        public var privateKey: Data
        public var ephemeralPublicKey: Data
        public var sealedKey: Data
    }
}

public enum KeyError: Error, Equatable, Sendable {
    case missing
    case corrupt
    case providerUnavailable(KeyKind)
    case secureEnclaveFailed
    case alreadyExists
}

public protocol KeyProvider: Sendable {
    var kind: KeyKind { get }
    /// Yeni anahtar üretir; kaydedilecek kaydı da döndürür.
    func create() throws -> (key: SymmetricKey, record: KeyRecord)
    func load(_ record: KeyRecord) throws -> SymmetricKey
}

/// Anahtar root'a ait 0600 dosyada durur (Secure Enclave çalışmazsa ilk oluşturmada seçilir).
public struct FileKeyProvider: KeyProvider {
    public let kind = KeyKind.file
    public init() {}

    public func create() throws -> (key: SymmetricKey, record: KeyRecord) {
        let key = SymmetricKey(size: .bits256)
        var raw = key.withUnsafeBytes { Data($0) }
        defer { FileSecurity.zero(&raw) }
        return (key, KeyRecord(kind: .file, fileKey: raw, wrapped: nil))
    }

    public func load(_ record: KeyRecord) throws -> SymmetricKey {
        guard record.kind == .file, let raw = record.fileKey, raw.count == 32 else { throw KeyError.corrupt }
        return SymmetricKey(data: raw)
    }
}

/// Veri anahtarı Secure Enclave'deki bir P-256 anahtarıyla sarılır: geçici anahtarla ECDH + HKDF → AES-GCM.
public struct SecureEnclaveKeyProvider: KeyProvider {
    public let kind = KeyKind.secureEnclave
    private static let info = Data("GateGlance vault key wrap v1".utf8)

    public init() {}

    private static func wrapKey(_ shared: SharedSecret) -> SymmetricKey {
        shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(), sharedInfo: info, outputByteCount: 32)
    }

    public func create() throws -> (key: SymmetricKey, record: KeyRecord) {
        guard SecureEnclave.isAvailable else { throw KeyError.providerUnavailable(.secureEnclave) }
        do {
            let enclaveKey = try SecureEnclave.P256.KeyAgreement.PrivateKey()
            let ephemeral = P256.KeyAgreement.PrivateKey()
            let wrap = Self.wrapKey(try ephemeral.sharedSecretFromKeyAgreement(with: enclaveKey.publicKey))
            let dataKey = SymmetricKey(size: .bits256)
            var raw = dataKey.withUnsafeBytes { Data($0) }
            defer { FileSecurity.zero(&raw) }
            let sealed = try AES.GCM.seal(raw, using: wrap)
            guard let combined = sealed.combined else { throw KeyError.secureEnclaveFailed }
            let wrapped = KeyRecord.SecureEnclaveWrapped(
                privateKey: enclaveKey.dataRepresentation,
                ephemeralPublicKey: ephemeral.publicKey.x963Representation,
                sealedKey: combined
            )
            return (dataKey, KeyRecord(kind: .secureEnclave, fileKey: nil, wrapped: wrapped))
        } catch let error as KeyError {
            throw error
        } catch {
            throw KeyError.secureEnclaveFailed
        }
    }

    public func load(_ record: KeyRecord) throws -> SymmetricKey {
        guard record.kind == .secureEnclave, let wrapped = record.wrapped else { throw KeyError.corrupt }
        do {
            let enclaveKey = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: wrapped.privateKey)
            let ephemeral = try P256.KeyAgreement.PublicKey(x963Representation: wrapped.ephemeralPublicKey)
            let wrap = Self.wrapKey(try enclaveKey.sharedSecretFromKeyAgreement(with: ephemeral))
            var raw = try AES.GCM.open(try AES.GCM.SealedBox(combined: wrapped.sealedKey), using: wrap)
            defer { FileSecurity.zero(&raw) }
            guard raw.count == 32 else { throw KeyError.corrupt }
            return SymmetricKey(data: raw)
        } catch let error as KeyError {
            throw error
        } catch {
            // Secure Enclave çalışmıyorsa sessizce dosyaya düşülmez: hata verilir.
            throw KeyError.secureEnclaveFailed
        }
    }
}

/// Anahtarı yükler ya da ilk kez oluşturur. Seçim yalnız ilk oluşturmada yapılır ve dosyaya yazılır;
/// sonradan seçilen sağlayıcı çalışmazsa başka sağlayıcıya geçilmez.
public struct KeyManager: Sendable {
    private let file: URL
    private let owner: uid_t
    private let providers: [KeyProvider]

    /// `providers`: ilk oluşturmada sırayla denenir.
    public init(file: URL, providers: [KeyProvider], owner: uid_t = geteuid()) {
        self.file = file
        self.providers = providers
        self.owner = owner
    }

    public var exists: Bool { FileSecurity.exists(file.path) }

    /// Kayıtlı anahtar türü; anahtar dosyası yoksa nil. Anahtarı açmaz.
    public func recordedKind() throws -> KeyKind? {
        let data: Data?
        do {
            data = try FileSecurity.readPrivateFile(file, owner: owner)
        } catch {
            throw KeyError.corrupt
        }
        guard let data else { return nil }
        guard let record = try? JSONDecoder().decode(KeyRecord.self, from: data), record.version == 1 else {
            throw KeyError.corrupt
        }
        return record.kind
    }

    public func loadKey() throws -> SymmetricKey {
        let data: Data?
        do {
            data = try FileSecurity.readPrivateFile(file, owner: owner)
        } catch {
            throw KeyError.corrupt
        }
        guard let data else { throw KeyError.missing }
        guard let record = try? JSONDecoder().decode(KeyRecord.self, from: data), record.version == 1 else {
            throw KeyError.corrupt
        }
        guard let provider = providers.first(where: { $0.kind == record.kind }) else {
            throw KeyError.providerUnavailable(record.kind)
        }
        return try provider.load(record)
    }

    /// Yoksa oluşturur. Anahtar dosyası varsa asla yenisini yazmaz. Yeni kayıt yazılmadan önce aynı sağlayıcıyla geri
    /// açılır ve anahtar karşılaştırılır: açılamayan (ör. Secure Enclave anahtarı üretilip sonra kullanılamayan) ya da
    /// başka anahtar veren kayıt yazılmaz, sıradaki sağlayıcı denenir. Yazılsaydı seçim sonradan değişmediği için kasa
    /// kalıcı olarak kilitlenirdi.
    public func loadOrCreateKey() throws -> SymmetricKey {
        if exists { return try loadKey() }
        var lastError: Error = KeyError.providerUnavailable(.file)
        for provider in providers {
            do {
                let created = try provider.create()
                guard try provider.load(created.record) == created.key else { throw KeyError.corrupt }
                let data = try JSONEncoder().encode(created.record)
                // Aynı anda ikinci oluşturma, var olan dosyanın üzerine yazamaz.
                guard !exists else { return try loadKey() }
                try FileSecurity.writeAtomically(data, to: file)
                return created.key
            } catch {
                lastError = error
            }
        }
        throw lastError
    }
}
