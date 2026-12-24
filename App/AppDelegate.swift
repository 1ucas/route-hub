import AppKit
import RouteHubCore
import RouteHubIPC

enum LaunchReason {
    /// Whether the connector opened the app, for an agent.
    static let isBackground = CommandLine.arguments.contains(Connector.backgroundArgument)

    /// Whether macOS opened the app at login. Only known while the launch event is handled.
    static var isLogin: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent else { return false }
        return event.eventID == kAEOpenApplication
            && event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private lazy var signInNotifier = SignInNotifier(model: model)

    func applicationWillFinishLaunching(_ notification: Notification) { signInNotifier.start() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if LaunchReason.isLogin { MainView.window?.close() }
        Task { await model.start() }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // The configs and the permission may have changed while the user was in another app.
        model.refreshAgents()
        Task { await model.refreshNotificationPermission() }
    }

    /// Some notifications wait until the user leaves the window.
    func applicationDidResignActive(_ notification: Notification) { signInNotifier.update() }

    /// Shows the window when a person opens the app while it runs without one. SwiftUI does not do
    /// this when the connector started the app.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        // Agents that start at the same time each open the app, which must not show it. Only a
        // person's opening makes the app active.
        guard sender.isActive, !hasVisibleWindows else { return true }
        model.openWindow()
        return false
    }

    /// The hub keeps running in the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Not when the Mac shuts down or the user logs out: the agents are closing too.
        if !isSystemQuit, !confirmQuit() { return .terminateCancel }
        // Whichever comes first: a local MCP gets time to end, but cannot keep the app open.
        Task {
            await model.stop()
            sender.reply(toApplicationShouldTerminate: true)
        }
        Task {
            try? await Task.sleep(for: .seconds(5))
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private var isSystemQuit: Bool {
        NSAppleEventManager.shared().currentAppleEvent?
            .attributeDescriptor(forKeyword: kAEQuitReason) != nil
    }

    private func confirmQuit() -> Bool {
        let agents = model.status?.agents ?? []
        guard !agents.isEmpty else { return true }
        let alert = NSAlert()
        alert.messageText =
            agents.count == 1 ? "An agent is using RouteHub" : "\(agents.count) agents are using RouteHub"
        let names = Set(agents.map(\.displayName)).sorted().formatted(.list(type: .and))
        alert.informativeText = "If you quit, \(names) will lose access to your MCPs."
        alert.addButton(withTitle: "Quit").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }
}
