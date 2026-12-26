import Darwin
import Foundation
import GateGlanceCore

/// Ana sayfadaki "Son hareketler" kayıtlarının dosyası (`~/.gateglance/hareketler.json`, 0600).
///
/// Dosyada yalnız konu kimliği, tür, program adı ve tarih durur (ad, adres, kullanıcı adı, komut, yol yoktur). En çok
/// 50 kayıt tutulur. Okuma `readPrivateFile` ile yapılır: sahibi bize ait olmayan, grup ya da herkese açık izinli, düz
/// olmayan (simge bağı) ya da çok büyük dosya, bozuk ya da bilinmeyen sürümlü içerik yok sayılır ve liste boş başlar.
/// Yazma sıralıdır (aktör) ve atomiktir; başarısızlık sessizdir. Her yazma ve silme artan bir sıra numarası taşır:
/// eski numaralı işlem, sonradan gelen "Temizle"nin sildiği kayıtları geri getiremez.
public actor ActivityStore {
    static let version = 1
    static let maxBytes = 64 * 1024

    public nonisolated let path: String
    private var latest = 0

    /// Dosyadaki biçim; yalnız bu alanlar yazılır.
    struct Envelope: Codable {
        var version: Int
        var events: [ActivityEvent]
    }

    public init(path: String) {
        self.path = path
    }

    /// Dosyadaki kayıtlar (en yeni başta, en çok 50). Okunamayan her durumda boş.
    public func load() -> [ActivityEvent] {
        guard let data = try? PrivateFiles.readPrivateFile(path, maxBytes: Self.maxBytes) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let envelope = try? decoder.decode(Envelope.self, from: data), envelope.version == Self.version else { return [] }
        let cleaned = envelope.events.map { event -> ActivityEvent in
            var copy = event
            copy.program = event.program.flatMap(ProgramNamer.sanitize)
            return copy
        }
        return ActivityLog(events: cleaned).events
    }

    /// Listeyi yazar. `sequence`, çağıranın artan sayacıdır; daha eski numaralı istek atılır.
    public func save(_ events: [ActivityEvent], sequence: Int) {
        guard sequence >= latest else { return }
        latest = sequence
        let envelope = Envelope(version: Self.version, events: ActivityLog(events: events).events)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(envelope) else { return }
        do {
            try PrivateFiles.ensureDirectory((path as NSString).deletingLastPathComponent)
            try PrivateFiles.writeAtomically(data, to: path)
        } catch {
            // Sessiz: kayıt dosyası yazılamazsa uygulama çalışmaya devam eder.
        }
    }

    /// Dosyayı siler ("Temizle"). Daha eski numaralı yazmalar sonradan gelse de dosyayı geri getiremez.
    public func clear(sequence: Int) {
        guard sequence >= latest else { return }
        latest = sequence
        if PrivateFiles.lstatInfo(path) != nil { unlink(path) }
    }
}
