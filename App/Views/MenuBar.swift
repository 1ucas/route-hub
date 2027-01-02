import RouteHubCore
import SwiftUI

struct MenuBarLabel: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        (hasProblem ? Image(systemName: "exclamationmark.triangle") : Image(.menuBar))
            .accessibilityLabel(hasProblem ? "RouteHub, needs attention" : "RouteHub")
            // Here because the menu bar icon is there from the start, also without a window.
            .onAppear {
                model.openWindow = {
                    openWindow(id: MainView.windowID)
                    NSApp.activate()
                }
            }
    }

    private var hasProblem: Bool {
        if case .failed = model.status?.state { return true }
        return !model.mcpsNeedingAttention.isEmpty
    }
}

struct MenuBarContent: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Text(summary)
        if !model.mcpsNeedingAttention.isEmpty {
            Section("Needs attention") {
                ForEach(model.mcpsNeedingAttention) { mcp in
                    if mcp.state == .needsSignIn {
                        Button("Connect “\(mcp.id)”…") { model.signIn(mcp) }
                    } else {
                        Button("Show “\(mcp.id)”: \(mcp.shortStatus.text)") {
                            model.show(mcp)
                            model.openWindow()
                        }
                    }
                }
            }
        }
        Divider()
        Button("Recheck connections") { model.recheckConnections() }
        Button("Open RouteHub") { model.openWindow() }
        Button("Quit RouteHub") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private var summary: String {
        switch model.status?.state {
        case .running:
            let enabled = model.mcps.filter { $0.state != .off }
            guard !enabled.isEmpty else { return "No MCPs are on" }
            let connected = enabled.count { $0.state == .connected }
            let agents = model.status?.agents.count ?? 0
            return "\(connected) of \(enabled.count) MCPs connected, "
                + (agents == 1 ? "1 agent" : "\(agents) agents")
        case .failed: return "The hub is not running"
        case .stopped, nil: return "Starting…"
        }
    }
}
