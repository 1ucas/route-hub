import AppKit
import RouteHubCore
import UserNotifications

/// Shows a notification for each MCP that needs a sign-in, with a button to connect it.
/// ``SignInNotifications`` decides when.
///
/// Without the permission nothing is shown, until the user allows it. The window and the menu bar
/// icon still say it.
final class SignInNotifier: NSObject, UNUserNotificationCenterDelegate {
    private static let category = "sign-in"
    private static let connect = "connect"

    private let model: AppModel
    private let center = UNUserNotificationCenter.current()
    /// Nil until it is known which notifications are there from before.
    private var notifications: SignInNotifications?
    /// What the user clicked before the MCPs were loaded. A click can open the app.
    private var clicks: [(action: String, mcp: MCPStatus.ID)] = []

    init(model: AppModel) { self.model = model }

    /// Has to be called before the app has launched, to get the click that opened it.
    func start() {
        center.delegate = self
        center.setNotificationCategories([
            UNNotificationCategory(
                identifier: Self.category,
                actions: [UNNotificationAction(identifier: Self.connect, title: "Connect")],
                intentIdentifiers: [])
        ])
        model.onStatusChange = { [weak self] in self?.update() }
        model.onNotificationsAllowed = { [weak self] in self?.update() }
        // The user can allow them in System Settings, and then not come back to RouteHub.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [model] _ in
            MainActor.assumeIsolated {
                guard model.notificationPermission != .allowed else { return }
                Task { await model.refreshNotificationPermission() }
            }
        }
        Task {
            notifications = SignInNotifications(posted: Set(await postedIdentifiers().compactMap(mcp)))
            update()
        }
    }

    /// Posts what is due. Also to call when the window is no longer in front.
    func update() {
        guard model.hasLoaded, let status = model.status, notifications != nil else { return }
        for click in clicks { handle(click.action, on: click.mcp) }
        clicks = []
        guard
            let change = notifications?.update(with: status, isWindowInFront: MainView.isInFront)
        else { return }
        center.removeDeliveredNotifications(withIdentifiers: change.removed.map(identifier))
        change.added.forEach(post)
        // Now the user knows what RouteHub is for. macOS asks only the first time.
        if change.didSignIn { model.requestNotificationPermission() }
    }

    private func post(_ mcp: MCPStatus.ID) {
        let content = UNMutableNotificationContent()
        content.title = "“\(mcp)” needs a sign-in"
        content.body = "Agents can’t use it until you connect."
        content.categoryIdentifier = Self.category
        let request = UNNotificationRequest(identifier: identifier(of: mcp), content: content, trigger: nil)
        Task {
            // Without the permission, macOS would not show it, and still keep it as delivered.
            guard await model.refreshNotificationPermission() == .allowed else {
                notifications?.skip(mcp)
                return
            }
            guard model.mcp(mcp)?.state == .needsSignIn else { return }
            try? await center.add(request)
        }
    }

    private func handle(_ action: String, on id: MCPStatus.ID) {
        guard let mcp = model.mcp(id) else { return }
        notifications?.acknowledge(id)
        if action == Self.connect {
            model.signIn(mcp)
        } else {
            model.show(mcp)
            model.openWindow()
        }
    }

    // MARK: - Identifiers

    /// Has the home folder too: a development run shares its notifications with the installed app.
    private var prefix: String { "sign-in:\(model.paths.home.path(percentEncoded: false)):" }

    private func identifier(of mcp: MCPStatus.ID) -> String { prefix + mcp }

    private func mcp(of identifier: String) -> MCPStatus.ID? {
        identifier.hasPrefix(prefix) ? String(identifier.dropFirst(prefix.count)) : nil
    }

    private nonisolated func postedIdentifiers() async -> [String] {
        await UNUserNotificationCenter.current().deliveredNotifications().map(\.request.identifier)
    }

    // MARK: - UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let action = response.actionIdentifier
        let identifier = response.notification.request.identifier
        await MainActor.run {
            guard let mcp = mcp(of: identifier) else { return }
            clicks.append((action, mcp))
            update()
        }
    }

    /// Shown also while the app is active, which it can be without its window in front.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions { [.banner, .list] }
}
