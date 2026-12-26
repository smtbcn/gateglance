import Foundation

/// Ana sayfadaki "Son hareketler" listesinin bir kaydı. Kayıt adı değil kimlik taşır: ad, gösterilirken kayıttan okunur
/// (profil ya da sunucu yeniden adlandırılınca eski satırlar da yeni adı gösterir, silinince "Silinmiş kayıt" yazar).
public struct ActivityEvent: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case vpnConnected, vpnDisconnected, vpnDropped, serverEntered, serverBlocked

        /// Konu bir VPN profili mi (değilse sunucu).
        public var isVPN: Bool {
            switch self {
            case .vpnConnected, .vpnDisconnected, .vpnDropped: return true
            case .serverEntered, .serverBlocked: return false
            }
        }
    }

    /// VPN profilinin ya da sunucunun kimliği (`kind.isVPN` hangisi olduğunu söyler).
    public var subject: UUID
    public var kind: Kind
    /// Girişi yapan ya da engellenen program (ör. "Claude", "Terminal"); bilinmiyorsa nil.
    public var program: String?
    public var date: Date

    public init(subject: UUID, kind: Kind, program: String? = nil, date: Date) {
        self.subject = subject
        self.kind = kind
        self.program = program
        self.date = date
    }
}

extension ActivityEvent: Identifiable {
    public var id: String { "\(date.timeIntervalSinceReferenceDate)|\(subject.uuidString)|\(kind.rawValue)" }
}

/// Son hareketlerin saf listesi: en çok `limit` kayıt, en yeni başta. Depolama ve saat bu türde değildir.
public struct ActivityLog: Equatable, Sendable {
    public static let limit = 50

    /// En yeni başta.
    public private(set) var events: [ActivityEvent]

    public init(events: [ActivityEvent] = []) {
        let ordered = events.enumerated().sorted { lhs, rhs in
            lhs.element.date != rhs.element.date ? lhs.element.date > rhs.element.date : lhs.offset < rhs.offset
        }
        self.events = Array(ordered.prefix(Self.limit).map(\.element))
    }

    /// Aynı konu, tür ve program için bu süre içindeki ikinci kayıt tek kayıt sayılır (aynı anda açılan oturumlar,
    /// engellenen komutun yeniden denemesi).
    public static let collapseInterval: TimeInterval = 2

    /// Kaydı tarihine göre yerine koyar (aynı tarihliler arasında yeni olan başa gelir); sınırı aşan en eski kayıtlar atılır.
    /// Aynı konu, tür ve programın 2 sn içindeki kaydı varsa eklemez. Eklendiyse true.
    @discardableResult
    public mutating func add(_ event: ActivityEvent) -> Bool {
        let duplicate = events.contains {
            $0.subject == event.subject && $0.kind == event.kind && $0.program == event.program
                && abs($0.date.timeIntervalSince(event.date)) <= Self.collapseInterval
        }
        if duplicate { return false }
        let index = events.firstIndex { $0.date <= event.date } ?? events.count
        events.insert(event, at: index)
        if events.count > Self.limit { events.removeLast(events.count - Self.limit) }
        return true
    }

    /// Sunucuya en son girilen an; kayıt yoksa nil.
    public func lastEntry(for server: UUID) -> Date? {
        events.first { $0.kind == .serverEntered && $0.subject == server }?.date
    }

    public mutating func clear() {
        events = []
    }
}

/// VPN durum geçişlerinden hareket kaydı çıkarır. Yalnız gerçekten açık bir tünelin kapanması ya da kopması ve tünelin
/// açılması kayıttır. Uygulama açılışındaki ilk durum ve yardımcıya yeniden bağlandıktan sonraki ilk durum kayıt
/// değildir (yalnız başlangıç noktası olur); başarısız bağlanma "kapandı" sayılmaz.
public struct VPNEventDetector: Sendable {
    private var previous: TunnelStatus?

    public init() {}

    /// Yardımcıya yeniden bağlanılıyor: sıradaki durum yalnız başlangıç noktası olur.
    public mutating func rebase() { previous = nil }

    public mutating func observe(_ next: TunnelStatus) -> (subject: UUID, kind: ActivityEvent.Kind)? {
        // Yardımcı bağlantısı koptu: tünelin ne olduğu bilinmez, sıradaki gerçek durum başlangıç olur.
        if case .failed(.helperMissing) = next.state {
            previous = nil
            return nil
        }
        defer { previous = next }
        guard let previous else { return nil }
        if next.state.isOn, !previous.state.isOn {
            return next.profileID.map { ($0, .vpnConnected) }
        }
        if previous.state.isOn, !next.state.isOn {
            guard let subject = previous.profileID ?? next.profileID else { return nil }
            switch next.state {
            case .dropped, .failed: return (subject, .vpnDropped)
            case .off, .disconnecting: return (subject, .vpnDisconnected)
            default: return nil
            }
        }
        return nil
    }
}

/// Hareket satırının metni ve saati. Arayüzden bağımsızdır.
public enum ActivityPresentation {
    /// Kaydı silinmiş kimliğin yerine yazılan ad.
    public static let deletedName = "Silinmiş kayıt"

    /// `name`: konunun şimdiki adı (VPN profili ya da sunucu kısa adı); kayıt silinmişse nil.
    public static func text(_ event: ActivityEvent, name: String?) -> String {
        // Silinmiş kimlikte satır yine tam anlaşılır olur: "Silinmiş kayıt · bağlandı".
        let vpnName = name.map { $0 + " " } ?? deletedName + " · "
        let name = name ?? deletedName
        switch event.kind {
        case .vpnConnected: return vpnName + "bağlandı"
        case .vpnDisconnected: return vpnName + "kapandı"
        case .vpnDropped: return vpnName + "koptu"
        case .serverEntered:
            return event.program.map { "\(name) · \($0) girdi" } ?? "\(name) · girildi"
        case .serverBlocked:
            return event.program.map { "\(name) · giriş engellendi (\($0))" } ?? "\(name) · giriş engellendi"
        }
    }
}

/// Saat metni: bugünse "14:20", dünse "dün 14:20", daha eskiyse "24 Ara 14:20" (başka yıldaysa "24 Ara 2025 14:20").
public enum ClockText {
    private static let months = ["Oca", "Şub", "Mar", "Nis", "May", "Haz", "Tem", "Ağu", "Eyl", "Eki", "Kas", "Ara"]

    public static func short(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let time = date.hourMinuteText(calendar)
        if calendar.isDate(date, inSameDayAs: now) { return time }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "dün " + time
        }
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let month = months[min(max((parts.month ?? 1) - 1, 0), 11)]
        let year = parts.year != calendar.component(.year, from: now) ? " \(parts.year ?? 0)" : ""
        return "\(parts.day ?? 1) \(month)\(year) \(time)"
    }
}

private extension Date {
    /// "14:20": yerel ayardan bağımsız, iki haneli.
    func hourMinuteText(_ calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: self)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }
}
