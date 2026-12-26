import Foundation
@preconcurrency import UserNotifications

/// Bağlantı koptuğunda macOS bildirimi gösterir. İzin yalnız ilk başarılı bağlantıda istenir;
/// anlık görüntü ve test kipinde hiç istenmez.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    private let settings: Settings
    private let isAvailable: Bool

    init(settings: Settings, isTestMode: Bool) {
        self.settings = settings
        // UNUserNotificationCenter paket dışında (ör. `swift run`) çökerek kapanır.
        isAvailable = !isTestMode && Bundle.main.bundleURL.pathExtension == "app"
        super.init()
        if isAvailable { UNUserNotificationCenter.current().delegate = self }
    }

    func requestAuthorizationIfNeeded() {
        guard isAvailable, settings.notifications else { return }
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { current in
            guard current.authorizationStatus == .notDetermined else { return }
            center.requestAuthorization(options: [.alert]) { _, _ in }
        }
    }

    func notifyDropped(profileName: String) {
        guard isAvailable, settings.notifications else { return }
        let content = UNMutableNotificationContent()
        content.title = "VPN bağlantısı koptu"
        content.body = "\(profileName) koptu. Yeniden bağlanmak için menü çubuğu simgesine tıklayın."
        let request = UNNotificationRequest(identifier: "gateglance.dropped", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list])
    }
}
