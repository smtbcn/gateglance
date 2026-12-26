import Combine
import Foundation
import GateGlanceCore
import GateGlanceSSH

/// Ana sayfadaki "Son hareketler" listesinin ekrandaki kaynağı. Liste kuralları `ActivityLog`dadır (Core).
/// `store` varsa (yalnız gerçek kipte) kayıtlar `~/.gateglance/hareketler.json` dosyasına yazılır; deneme, test ve
/// anlık görüntü kiplerinde dosya yoktur, liste yalnız bellektedir.
@MainActor
final class ActivityModel: ObservableObject {
    @Published private(set) var log: ActivityLog
    private let store: ActivityStore?
    /// Yazma ve silme istekleri artan numara taşır; dosya aktörü eski numaralıyı atar (Temizle sonrası eski yazma dönmez).
    private var sequence = 0
    /// Dosya okunana kadar yazılmaz (okunmamış eski kayıtların üstüne yazılmasın).
    private var loaded: Bool
    private var dirty = false
    private var clearedBeforeLoad = false

    init(events: [ActivityEvent] = [], store: ActivityStore? = nil) {
        log = ActivityLog(events: events)
        self.store = store
        loaded = store == nil
    }

    var events: [ActivityEvent] { log.events }

    func record(_ event: ActivityEvent) {
        guard log.add(event) else { return }
        persist()
    }

    func lastEntry(for server: UUID) -> Date? {
        log.lastEntry(for: server)
    }

    func clear() {
        guard !log.events.isEmpty else { return }
        log.clear()
        if !loaded { clearedBeforeLoad = true }
        sequence += 1
        guard let store else { return }
        let number = sequence
        Task { await store.clear(sequence: number) }
    }

    /// Açılışta dosyadaki kayıtları belleğe alır (dosya yoksa ya da okunamıyorsa boş). Açılıştan sonra gelen kayıtlar korunur.
    func loadStored() async {
        guard let store, !loaded else { return }
        let stored = await store.load()
        if !clearedBeforeLoad { for event in stored.reversed() { log.add(event) } }
        loaded = true
        if dirty {
            dirty = false
            persist()
        }
    }

    private func persist() {
        guard let store else { return }
        guard loaded else {
            dirty = true
            return
        }
        sequence += 1
        let number = sequence
        let snapshot = log.events
        Task { await store.save(snapshot, sequence: number) }
    }
}
