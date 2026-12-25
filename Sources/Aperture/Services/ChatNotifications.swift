import Foundation
import UserNotifications

enum ChatNotifications {
    private static var available: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    static func authorize() async {
        guard available else { return }
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    static func post(_ title: String, body: String) {
        guard available else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: newID(), content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
