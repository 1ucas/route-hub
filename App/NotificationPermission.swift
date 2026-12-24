import AppKit
import UserNotifications

/// Whether macOS shows the notifications of the app. The user decides, and macOS keeps it.
enum NotificationPermission {
    case notAsked, blocked, allowed

    static nonisolated func current() async -> Self {
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .notDetermined: .notAsked
        case .denied: .blocked
        default: .allowed
        }
    }

    /// Brings up the prompt of macOS, and returns when the user has answered. macOS shows it only
    /// until the first answer.
    static nonisolated func request() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: .alert)
    }

    /// Opens the page of the app in System Settings, under Notifications.
    static func openSystemSettings() {
        let page = "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        guard let url = URL(string: "\(page)?id=\(Bundle.main.bundleIdentifier ?? "")") else { return }
        NSWorkspace.shared.open(url)
    }
}
