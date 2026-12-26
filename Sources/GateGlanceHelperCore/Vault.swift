import CryptoKit
import Foundation
import GateGlanceCore

public enum VaultError: Error, Equatable, Sendable {
    /// Dosya biçimi bozuk ya da kesik.
    case corrupt
    /// Dosya var ama bu anahtarla açılamıyor (yanlış anahtar ya da değiştirilmiş).
    case cannotOpen
    /// Kasa var, anahtar yok: yeni anahtar üretilmez.
    case keyMissing
    case keyUnavailable
    case insecurePermissions
    /// Daha yeni bir sürümün yazdığı kasa.
    case newerVersion
    case io
}

/// Kasanın şifresiz içeriği. Şifreler burada yalnız mühürlü (AES-GCM) biçimde durur.
struct VaultContents: Codable, Equatable {
    static let currentVersion = 1
    var version = VaultContents.currentVersion
    var profiles: [StoredProfile] = []
}

struct StoredProfile: Codable, Equatable {
    var profile: VPNProfile
    /// Şifrenin profil kimliğine bağlı AES-GCM mührü. Düz şifre yalnız bağlanırken açılır.
    var sealedPassword: Data?
}

/// Anahtarla mühürleme/açma. Düz şifre yalnız `Secret` içinde yaşar.
struct VaultCrypto {
    let key: SymmetricKey

    func seal(_ secret: Secret, for id: UUID) throws -> Data {
        let sealed = try secret.withUnsafeBytes {
            try AES.GCM.seal($0, using: key, authenticating: Self.context(id))
        }
        guard let combined = sealed.combined else { throw VaultError.corrupt }
        return combined
    }

    func open(_ blob: Data, for id: UUID) throws -> Secret {
        do {
            var plain = try AES.GCM.open(try AES.GCM.SealedBox(combined: blob), using: key, authenticating: Self.context(id))
            defer { FileSecurity.zero(&plain) }
            return Secret(data: plain)
        } catch {
            throw VaultError.cannotOpen
        }
    }

    private static func context(_ id: UUID) -> Data { Data("GateGlance password \(id.uuidString)".utf8) }
}

/// Şifreli, sürümlü kasa. AES-256-GCM; dosya atomik yazılır (geçici dosya + fsync + rename), 0600.
/// Bozuk ya da açılamayan kasanın üzerine hiçbir zaman boş kasa yazılmaz.
public final class VaultStore: @unchecked Sendable {
    private static let magic = Data("GGV1".utf8)
    private static let context = Data("GateGlance vault v1".utf8)

    private let paths: HelperPaths
    private let keys: KeyManager
    private let lock = NSLock()

    public init(paths: HelperPaths, keys: KeyManager) {
        self.paths = paths
        self.keys = keys
    }

    /// Kullanılan veri anahtarının türü (Secure Enclave ya da dosya). Anahtar yoksa `.notCreated`.
    public func keyKind() throws -> VaultKeyKind {
        switch try keys.recordedKind() {
        case .secureEnclave?: return .secureEnclave
        case .file?: return .file
        case nil: return .notCreated
        }
    }

    /// Kasa dosyası var mı (yoksa ilk kayıt anahtarı üretir).
    var exists: Bool { FileSecurity.exists(paths.vaultFile.path) }

    // MARK: Okuma

    /// Yazmadan okur. Kasa yoksa boş içerik döner; bozuk ya da açılamıyorsa hata verir.
    func read() throws -> (VaultContents, VaultCrypto?) {
        lock.lock()
        defer { lock.unlock() }
        return try readLocked()
    }

    private func readLocked() throws -> (VaultContents, VaultCrypto?) {
        let blob: Data?
        do {
            blob = try FileSecurity.readPrivateFile(paths.vaultFile)
        } catch StorageError.insecure {
            throw VaultError.insecurePermissions
        } catch {
            throw VaultError.io
        }
        guard let blob else { return (VaultContents(), nil) }

        guard blob.count > Self.magic.count + 28, blob.prefix(Self.magic.count) == Self.magic else { throw VaultError.corrupt }
        let key = try loadKey(createIfMissing: false)
        let combined = blob.dropFirst(Self.magic.count)
        let plain: Data
        do {
            plain = try AES.GCM.open(try AES.GCM.SealedBox(combined: combined), using: key, authenticating: Self.context)
        } catch {
            throw VaultError.cannotOpen
        }
        guard let contents = try? JSONDecoder().decode(VaultContents.self, from: plain) else { throw VaultError.corrupt }
        if contents.version > VaultContents.currentVersion { throw VaultError.newerVersion }
        return (contents, VaultCrypto(key: key))
    }

    private func loadKey(createIfMissing: Bool) throws -> SymmetricKey {
        do {
            return createIfMissing ? try keys.loadOrCreateKey() : try keys.loadKey()
        } catch KeyError.missing {
            throw VaultError.keyMissing
        } catch {
            throw VaultError.keyUnavailable
        }
    }

    // MARK: Yazma

    /// Okur, değiştirir, atomik yazar. Okuma başarısızsa hiçbir şey yazılmaz.
    @discardableResult
    func update<T>(_ body: (inout VaultContents, VaultCrypto) throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        var (contents, crypto) = try readLocked()
        let vaultExisted = crypto != nil
        // Kasa yokken anahtar yoksa ilk kayıtta üretilir; kasa varken anahtar eksikse zaten yukarıda hata verdi.
        let resolved = try crypto ?? VaultCrypto(key: loadKey(createIfMissing: !vaultExisted))
        let result = try body(&contents, resolved)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let plain = try encoder.encode(contents)
        do {
            let sealed = try AES.GCM.seal(plain, using: resolved.key, authenticating: Self.context)
            guard let combined = sealed.combined else { throw VaultError.corrupt }
            try FileSecurity.ensureDirectory(paths.supportDir)
            try FileSecurity.writeAtomically(Self.magic + combined, to: paths.vaultFile)
        } catch let error as VaultError {
            throw error
        } catch {
            throw VaultError.io
        }
        return result
    }

    // MARK: Üst düzey

    func storedProfiles() throws -> [StoredProfile] {
        try read().0.profiles
    }

    func openPassword(for id: UUID) throws -> Secret? {
        let (contents, crypto) = try read()
        guard let stored = contents.profiles.first(where: { $0.profile.id == id }), let blob = stored.sealedPassword else {
            return nil
        }
        guard let crypto else { throw VaultError.cannotOpen }
        return try crypto.open(blob, for: id)
    }
}
