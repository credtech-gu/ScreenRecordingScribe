import Foundation
@preconcurrency import UserNotifications

/// Local completion notifications. Content deliberately contains counts only,
/// never recording names or folder paths.
enum BatchNotifier {
    static func requestAuthorizationIfNeeded() {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
    }

    static func notifyFinished(completed: Int, failed: Int, cancelled: Int, queued: Int) {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized ||
                    settings.authorizationStatus == .provisional
            else { return }
            let content = UNMutableNotificationContent()
            content.title = queued > 0 ? "ScreenRecordingScribe batch paused" : "ScreenRecordingScribe batch finished"
            var parts = ["\(completed) completed"]
            if failed > 0 { parts.append("\(failed) failed") }
            if cancelled > 0 { parts.append("\(cancelled) cancelled") }
            if queued > 0 { parts.append("\(queued) queued") }
            content.body = parts.joined(separator: ", ")
            content.sound = .default
            let request = UNNotificationRequest(
                identifier: "screenscribe.batch.\(UUID().uuidString)",
                content: content,
                trigger: nil
            )
            UNUserNotificationCenter.current().add(request)
        }
    }
}
