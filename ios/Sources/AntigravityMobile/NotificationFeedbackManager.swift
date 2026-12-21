import Foundation
import UserNotifications
import AntigravityCore
#if os(iOS) && canImport(UIKit)
import UIKit
#endif

/// Triggers haptics and local notifications when an active agent finishes a turn.
@MainActor
enum NotificationFeedbackManager {
    static func requestPermissionIfNeeded() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    static func notifyTurnCompleted(conversation: AGConversation) {
        #if os(iOS) && canImport(UIKit)
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.success)
        #endif

        guard Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = "Antigravity Finished"
        content.body = conversation.displayTitle
        content.sound = .default

        let req = UNNotificationRequest(
            identifier: "ag-done-\(conversation.id)-\(Int(Date().timeIntervalSince1970))",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
    }
}
