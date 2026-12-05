import UserNotifications

/// "Added: …" notifications, sent by Adit itself so they carry its name and
/// icon. (Sent from the Python script with osascript they came from Script
/// Editor, and clicking one opened it.) Clicking one does nothing more.
final class Notify: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notify()
    private var asked = false

    func post(_ message: String) {
        guard Settings.shared.notify, !message.isEmpty else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let send = {
            let content = UNMutableNotificationContent()
            content.body = message
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
        if asked { send(); return }
        center.requestAuthorization(options: [.alert]) { granted, error in
            self.asked = true
            if let error { log("notification permission: \(error.localizedDescription)") }
            if granted { send() }
        }
    }

    /// Shown even while Adit's own window is in front.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        completionHandler()
    }
}
