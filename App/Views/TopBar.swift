import RouteHubCore
import SwiftUI

/// The name of the app, its pages, and how things are.
///
/// In the toolbar of the window, because a view under the title bar gets no clicks.
struct TopBar: ToolbarContent {
    var body: some ToolbarContent {
        if #available(macOS 26, *) {
            // Without the glass of the system.
            title.sharedBackgroundVisibility(.hidden)
            pages.sharedBackgroundVisibility(.hidden)
            actions.sharedBackgroundVisibility(.hidden)
        } else {
            title
            pages
            actions
        }
    }

    private var title: some ToolbarContent {
        ToolbarItem(placement: .navigation) { TopBarTitle() }
    }

    private var pages: some ToolbarContent {
        ToolbarItem(placement: .principal) { TopBarPages() }
    }

    private var actions: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) { TopBarActions() }
    }
}

private struct TopBarTitle: View {
    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 9)
                .fill(LinearGradient.brand().shadow(.inner(color: .white.opacity(0.35), radius: 0, y: 1)))
                .frame(width: 28, height: 28)
                .shadow(color: .brandGlow.opacity(0.35), radius: 6, y: 3)
                .overlay { Icon(.Icons.mcp, size: 16).foregroundStyle(.inkOnBrand) }
                .accessibilityHidden(true)
            Text("RouteHub")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.ink0)
        }
        .fixedSize()
    }
}

private struct TopBarPages: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        // Settings is not one of them, so none is selected there.
        SegmentedPicker(
            label: "Page", options: [(.controlCenter, "Control Center"), (.mcps, "MCPs"), (.usage, "Usage & Activity")],
            selection: $model.section)
    }
}

private struct TopBarActions: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 8) {
            status
            Button { model.refresh() } label: { Icon(.Icons.refresh) }
                .buttonStyle(IconButtonStyle())
                .help("Recheck connections and refresh agents (⌘R)")
                .accessibilityLabel("Recheck connections and refresh agents")
            Button { model.section = .settings } label: { Icon(.Icons.gear, size: 17) }
                .buttonStyle(IconButtonStyle(isActive: model.section == .settings))
                .help("Settings")
                .accessibilityLabel("Settings")
        }
        .padding(.trailing, 14)
        .fixedSize()
    }

    @ViewBuilder private var status: some View {
        switch model.status?.state {
        case .failed:
            StatusPill(text: "The hub is not running", tone: .danger)
        case .stopped, nil:
            StatusPill(text: "Starting…", tone: .neutral)
        case .running:
            let waiting = model.mcpsNeedingAttention
            if let first = waiting.first {
                Button { model.show(first) } label: {
                    StatusPill(
                        text: waiting.count == 1 ? "1 MCP needs attention" : "\(waiting.count) MCPs need attention",
                        tone: .warning)
                }
                .buttonStyle(.plain)
                .help("Show “\(first.id)”")
            } else if model.mcps.contains(where: { $0.state == .connecting }) {
                StatusPill(text: "Connecting…", tone: .info)
            } else {
                StatusPill(text: model.mcps.isEmpty ? "Hub running" : "Everything connected", tone: .good)
            }
        }
    }
}
