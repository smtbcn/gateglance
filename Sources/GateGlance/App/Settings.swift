import Combine
import Foundation
import ServiceManagement

/// Görünüm ve bildirim tercihleri; UserDefaults'a yalnız bunlar yazılır (profil ya da şifre asla).
@MainActor
final class Settings: ObservableObject {
    private enum Key {
        static let notifications = "gateglance.notifications"
    }

    private let defaults: UserDefaults

    @Published var notifications: Bool { didSet { defaults.set(notifications, forKey: Key.notifications) } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        notifications = defaults.object(forKey: Key.notifications) as? Bool ?? true
    }
}

/// Panelde kartta gösterilecek son kullanılan profilin kimliği. Yalnız kimlik saklanır (ad, adres, şifre değil).
struct LastProfileStore {
    private static let key = "gateglance.lastProfile"
    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    var id: UUID? { defaults.string(forKey: Self.key).flatMap(UUID.init(uuidString:)) }

    func save(_ id: UUID) {
        defaults.set(id.uuidString, forKey: Self.key)
    }
}

/// "Oturum açılınca başlat" (SMAppService). Varsayılan kapalı; hata kullanıcıya gösterilir.
@MainActor
final class LoginItem: ObservableObject {
    @Published private(set) var isEnabled = false
    @Published private(set) var errorMessage: String?

    init() {
        refresh()
    }

    func refresh() {
        let status = SMAppService.mainApp.status
        isEnabled = status == .enabled || status == .requiresApproval
        if status == .requiresApproval {
            errorMessage = "Onay bekliyor: Sistem Ayarları > Genel > Oturum Açma Öğeleri bölümünden izin verin."
        } else if status == .enabled {
            errorMessage = nil
        }
    }

    func setEnabled(_ enabled: Bool) {
        errorMessage = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            errorMessage = "Oturum açılışı ayarlanamadı: \(error.localizedDescription)"
        }
        let status = SMAppService.mainApp.status
        isEnabled = status == .enabled || status == .requiresApproval
        if errorMessage == nil, status == .requiresApproval {
            errorMessage = "Onay bekliyor: Sistem Ayarları > Genel > Oturum Açma Öğeleri bölümünden izin verin."
        }
    }
}
