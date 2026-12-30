import RouteHubCore
import SwiftUI

/// The whole hub at a glance, with a switch for each agent.
struct ControlCenterView: View {
    @Environment(AppModel.self) private var model
    @State private var review: ConfigReview?

    @State private var direct: DirectMCP?

    private static let padding: CGFloat = 32
    private static let maxWidth: CGFloat = 1560
    /// What the title, the note and the space around them need.
    private static let heightBesideGraph: CGFloat = 230

    var body: some View {
        let agents = GraphAgent.all(
            model.agents, connections: model.status?.agents ?? [], path: model.shortPath)
        GeometryReader { window in
            ScrollView {
                VStack(spacing: 0) {
                    notices
                    Hero(agents: agents)
                    Spacer(minLength: 20)
                    HubGraph(
                        agents: agents, mcps: model.mcps, hub: model.status?.state,
                        space: CGSize(
                            width: min(window.size.width, Self.maxWidth) - 2 * Self.padding,
                            height: window.size.height - Self.heightBesideGraph),
                        onReviewAgent: review, onDirect: { direct = $0 }, onSelect: { model.show($0) }, onAdd: { model.startAdding() }
                    )
                    Spacer(minLength: 20)
                    Text("Turning an agent on adds one entry to its own config and changes nothing else.\nYou see the change before it is made, and a backup is kept.")
                        .font(.system(size: 12))
                        .lineSpacing(3)
                        .foregroundStyle(.ink3)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, Self.padding)
                .padding(.top, 26)
                .padding(.bottom, 22)
                .frame(maxWidth: Self.maxWidth, minHeight: window.size.height)
                .frame(maxWidth: .infinity)
            }
        }
        .sheet(item: $direct) { MigrationReview(item: $0) }
        .sheet(item: $review) { ConfigReviewDialog(review: $0) }
    }

    @ViewBuilder private var notices: some View {
        VStack(spacing: 10) {
            HubFailure()
            ForEach(model.agents) { agent in
                if case .unreadable(let reason) = agent.state {
                    Notice(
                        title: "The config of \(agent.name) can’t be read",
                        detail: "\(model.shortPath(agent.configFile)): \(reason)", tone: .danger)
                }
            }
            if !model.isInApplications {
                Notice(
                    title: "Move RouteHub to the Applications folder",
                    detail: "Agents store the path of the app. If it moves later, they lose the connection until you update them.",
                    tone: .warning)
            }
        }
        // No space without notices.
        .padding(.bottom, hasNotices ? 24 : 0)
    }

    private var hasNotices: Bool {
        if case .failed = model.status?.state { return true }
        return !model.isInApplications
            || model.agents.contains { if case .unreadable = $0.state { true } else { false } }
    }

    private func review(_ id: AgentStatus.ID, isOn: Bool, isPreview: Bool) {
        guard let agent = model.agents.first(where: { $0.id == id }) else { return }
        do {
            guard let change = try model.change(agent, isOn: isOn) else { return model.refreshAgents() }
            review = ConfigReview(agent: agent, isOn: isOn, isPreview: isPreview, change: change)
        } catch {
            model.failure = .init(
                title: "\(agent.name) could not be changed", message: error.localizedDescription)
        }
    }
}

/// Why the hub is not running, when it is not.
struct HubFailure: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if case .failed(let reason) = model.status?.state {
            Notice(title: "The hub is not running", detail: reason, tone: .danger) {
                Button("Try again") { model.restart() }.buttonStyle(.link(.accent))
            }
        }
    }
}

private struct Hero: View {
    @Environment(AppModel.self) private var model
    let agents: [GraphAgent]

    var body: some View {
        HStack(spacing: 28) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 7) {
                    Icon(.Icons.mcp, size: 14).foregroundStyle(.violet)
                    Text("One hub, every agent").eyebrowStyle()
                }
                .padding(.bottom, 11)
                HStack(spacing: 0) {
                    Text("MCP ").foregroundStyle(.ink0)
                    Text("Control Center").foregroundStyle(LinearGradient.brand(aspect: 6))
                }
                .font(.system(size: 30, weight: .bold))
                .tracking(-0.9)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 7)
                Text(
                    "Sign in to each MCP once. Every agent on this Mac then shares the same connection, through a hub that runs locally."
                )
                .font(.system(size: 13.5))
                .lineSpacing(5)
                .foregroundStyle(.ink2)
                .frame(maxWidth: 400, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            stats
        }
    }

    private var stats: some View {
        let on = model.mcps.filter { $0.state != .off }
        let agentsOn = agents.count { $0.isOn || $0.isConnected }
        return HStack(spacing: 10) {
            StatTile(
                label: "MCPs online", value: on.count { $0.state == .connected }, total: on.count)
            StatTile(label: "Tools", value: model.mcps.reduce(0) { $0 + $1.enabledTools.count })
            StatTile(
                label: "Agents on", value: agentsOn,
                total: agents.count { $0.state != .notInstalled || $0.isConnected },
                isGood: agentsOn > 0)
            StatTile(label: "Tool calls", value: model.status?.callCount ?? 0)
                .help("Since RouteHub opened")
        }
        .fixedSize()
    }
}

/// A number with its name.
private struct StatTile: View {
    let label: String
    let value: Int
    var total: Int?
    var isGood = false
    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 1) {
                Text(value, format: .number.notation(.compactName))
                    .font(.system(size: 24, weight: .bold))
                    .tracking(-0.5)
                    .monospacedDigit()
                    .foregroundStyle(isGood ? .success : .ink0)
                if let total, total > 0 {
                    Text("/\(total)")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.ink4)
                }
            }
            Text(label)
                .eyebrowStyle(size: 11, weight: .medium)
                .lineLimit(1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(width: 128, height: 78, alignment: .topLeading)
        .cardSurface(isHovered ? .cardHover : .card, border: isHovered ? .borderMuted : .borderSubtle)
        .onHover { isHovered = $0 }
        .animation(Theme.easeOut, value: isHovered)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(total.map { "\(value) of \($0)" } ?? "\(value)")
    }
}
