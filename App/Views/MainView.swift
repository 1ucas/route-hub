import RouteHubCore
import SwiftUI

struct MainView: View {
    static let windowID = "main"
    static var window: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix(windowID) == true }
    }

    /// Whether the user is looking at the window.
    static var isInFront: Bool {
        NSApp.isActive && window?.occlusionState.contains(.visible) == true
    }

    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(.borderSubtle)
                .frame(height: 1)
                .padding(.top, Theme.topBarHeight)
            if let failure = model.failure {
                Notice(title: failure.title, detail: failure.message, tone: .danger) {
                    Button("Dismiss") { model.failure = nil }.buttonStyle(.link())
                }
                .padding(.horizontal, 32)
                .padding(.top, 16)
            }
            switch model.section {
            case .controlCenter: ControlCenterView()
            case .mcps: MCPsView()
            case .usage: UsageView()
            case .settings: SettingsView()
            }
        }
        .background { AuroraBackground() }
        .background(.backdrop)
        .ignoresSafeArea()
        .toolbar { TopBar() }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        // A window of 1280 by 720. The title bar is not in this height.
        .frame(minWidth: 1280, minHeight: 720 - Theme.topBarHeight)
        .preferredColorScheme(.dark)
        .tint(.violet)
        // In the Dock and the app switcher only while there is a window.
        .onAppear {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate()
        }
        .onDisappear { NSApp.setActivationPolicy(.accessory) }
    }
}

struct MainCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            // Never disabled: the menu does not follow the state of the hub, and the form does.
            Button("Add MCP…") { model.startAdding() }
                .keyboardShortcut("n")
        }
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { model.section = .settings }
                .keyboardShortcut(",")
        }
        CommandGroup(before: .toolbar) {
            Button("Control Center") { model.section = .controlCenter }
                .keyboardShortcut("1")
            Button("MCPs") { model.section = .mcps }
                .keyboardShortcut("2")
            Button("Usage & Activity") { model.section = .usage }
                .keyboardShortcut("3")
            Button("Recheck connections and refresh agents") { model.refresh() }
                .keyboardShortcut("r")
            Divider()
        }
        CommandGroup(replacing: .help) {}
    }
}
