import Foundation
import UserNotifications

/// Local notifications contain no terminal text, project name or host address.
@MainActor final class PanelNotices: NSObject, UNUserNotificationCenterDelegate {
    static let shared = PanelNotices()
    var select: ((String) -> Void)?
    private var enabled = false
    private var revision = 0

    func configure(_ on: Bool, denied: @escaping @MainActor () -> Void) {
        revision += 1
        let token = revision
        enabled = false
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        guard on else {
            center.removeAllPendingNotificationRequests()
            center.removeAllDeliveredNotifications()
            return
        }
        Task {
            let allowed = (try? await center.requestAuthorization(options: [.alert, .sound])) == true
            guard revision == token else { return }
            enabled = allowed
            if !allowed { denied() }
        }
    }

    func post(_ id: String, finished: Bool, sound: Bool) {
        guard enabled else { return }
        let content = UNMutableNotificationContent()
        content.title = "YAM"
        content.body = finished ? "An agent finished its turn." : "An agent needs your attention."
        if sound { content.sound = .default }
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }

    func clear(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ids)
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        await enabled ? [.banner, .sound] : []
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
            didReceive response: UNNotificationResponse) async {
        let id = response.notification.request.identifier
        await MainActor.run { select?(id) }
    }
}
