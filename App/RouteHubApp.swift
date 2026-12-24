import SwiftUI

@main
struct RouteHubApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        Window("RouteHub", id: MainView.windowID) {
            MainView()
                .environment(delegate.model)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1360, height: 850)
        // An agent that starts the app does not want a window.
        .defaultLaunchBehavior(LaunchReason.isBackground ? .suppressed : .presented)
        .restorationBehavior(.disabled)
        .commands { MainCommands(model: delegate.model) }

        MenuBarExtra {
            MenuBarContent()
                .environment(delegate.model)
        } label: {
            MenuBarLabel(model: delegate.model)
        }
    }
}
