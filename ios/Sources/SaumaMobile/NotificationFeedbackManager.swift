import Foundation
import UserNotifications
import SaumaCore
#if os(iOS) && canImport(UIKit)
import UIKit
#endif

private final class ForegroundNotificationDelegate: NSObject, UNUserNotificationCenterDelegate, Sendable {
    static let shared = ForegroundNotificationDelegate()

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .list])
    }
}

/// Triggers haptics and local notifications when an active agent finishes a turn or appears stuck.
@MainActor
enum NotificationFeedbackManager {
    static func requestPermissionIfNeeded() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = ForegroundNotificationDelegate.shared
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    static func notifyTurnCompleted(conversation: AGConversation) {
        #if os(iOS) && canImport(UIKit)
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.success)
        #endif

        guard Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = "Agent Finished"
        content.body = conversation.displayTitle
        content.sound = .default

        let req = UNNotificationRequest(
            identifier: "ag-done-\(conversation.id)-\(Int(Date().timeIntervalSince1970))",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
    }

    static func notifyAgentStuck(conversation: AGConversation, idleSeconds: Int) {
        #if os(iOS) && canImport(UIKit)
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.warning)
        #endif

        guard Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = "Agent May Be Stuck"
        content.body = "\(conversation.displayTitle) — no output for \(AGStuckThreshold.formatDuration(idleSeconds))"
        content.sound = .default

        let req = UNNotificationRequest(
            identifier: "ag-stuck-\(conversation.id)-\(Int(Date().timeIntervalSince1970))",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
    }
}
