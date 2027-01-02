import RouteHubCore
import SwiftUI

/// The agents, the hub and the MCPs, with a line for each connection.
struct HubGraph: View {
    let agents: [GraphAgent]
    let mcps: [MCPStatus]
    let hub: HubStatus.State?
    /// The width to fill, and the height to stay in when that is possible.
    let space: CGSize
    let onReviewAgent: (_ id: GraphAgent.ID, _ isOn: Bool, _ isPreview: Bool) -> Void
    let onDirect: (DirectMCP) -> Void
    let onSelect: (MCPStatus) -> Void
    let onAdd: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let layout = GraphLayout(space: space, agents: agents, mcps: mcps.count)
        ZStack {
            HubBeams(beams: beams(layout), core: layout.core, isAnimated: !reduceMotion)
            ForEach(Array(agents.enumerated()), id: \.element.id) { index, agent in
                AgentNode(agent: agent, size: layout.agentNode) { onReviewAgent(agent.id, $0, $1) }
                    .position(layout.agent(index))
                if !agent.direct.isEmpty {
                    HStack(spacing: 5) {
                        ForEach(agent.direct.prefix(2)) { item in
                            DirectPill(item: item) { onDirect(item) }
                        }
                        if agent.direct.count > 2 {
                            Menu("+\(agent.direct.count - 2)") {
                                ForEach(agent.direct.dropFirst(2)) { item in
                                    Button(item.id) { onDirect(item) }
                                }
                            }
                            .fixedSize()
                        }
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.ink2)
                    .frame(width: layout.agentNode.width - 8, alignment: .leading)
                    .position(x: layout.agent(index).x, y: layout.agent(index).y + 55)
                }
            }
            HubCore(state: hub)
                .position(layout.core)
            ForEach(Array(mcps.enumerated()), id: \.element.id) { index, mcp in
                MCPNode(mcp: mcp, size: layout.mcpNode) { onSelect(mcp) }
                    .position(layout.mcp(index))
            }
            AddNode(size: layout.mcpNode, action: onAdd)
                .position(layout.mcp(mcps.count))
                .disabled(hub != .running)
        }
        .frame(width: layout.size.width, height: layout.size.height)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Connections")
    }

    private func beams(_ layout: GraphLayout) -> [Beam] {
        let toAgents = agents.enumerated().map { index, agent in
            Beam(from: layout.agentPort(index), to: layout.core, look: agent.beam)
        }
        let toMCPs = mcps.enumerated().map { index, mcp in
            Beam(from: layout.core, to: layout.mcpPort(index), look: mcp.beam)
        }
        let toAdd = Beam(from: layout.core, to: layout.mcpPort(0), look: .missing)
        return toAgents + (mcps.isEmpty ? [toAdd] : toMCPs)
    }
}

/// Where each node goes. The agents are at the left edge and the MCPs at the right one, with the
/// hub in the middle.
struct GraphLayout {
    let space: CGSize
    let agents: [GraphAgent]
    let mcps: Int

    // Reserve space for direct MCPs only under the agents that have them.
    private func agentHeight(_ count: Int) -> CGFloat {
        agents.prefix(count).reduce(0) { $0 + ($1.direct.isEmpty ? 94 : 122) }
    }
    private static let mcpGap: CGFloat = 66
    private static let compactGap: CGFloat = 52
    private static let margin: CGFloat = 20

    /// The MCPs, and the button that adds one.
    private var rows: Int { mcps + 1 }
    /// Lower nodes, when the others would not fit.
    private var isCompact: Bool { CGFloat(rows) * Self.mcpGap + Self.margin > space.height }
    private var gap: CGFloat { isCompact ? Self.compactGap : Self.mcpGap }
    private var nodeWidth: CGFloat { min(space.width * 0.27, 380) }

    var agentNode: CGSize { CGSize(width: nodeWidth, height: 78) }
    var mcpNode: CGSize { CGSize(width: nodeWidth, height: isCompact ? 44 : 56) }

    var size: CGSize {
        // The hub and its rings need the last one.
        let height = max(CGFloat(rows) * gap, agentHeight(agents.count), 220) + Self.margin
        return CGSize(width: space.width, height: height)
    }

    var core: CGPoint { CGPoint(x: size.width / 2, y: size.height / 2) }

    func agent(_ index: Int) -> CGPoint {
        CGPoint(x: nodeWidth / 2, y: core.y - agentHeight(agents.count) / 2 + agentHeight(index) + 47)
    }

    func mcp(_ index: Int) -> CGPoint {
        CGPoint(x: size.width - nodeWidth / 2, y: core.y + offset(index, of: rows) * gap)
    }

    /// Where the line meets the node.
    func agentPort(_ index: Int) -> CGPoint { CGPoint(x: nodeWidth, y: agent(index).y) }
    func mcpPort(_ index: Int) -> CGPoint { CGPoint(x: size.width - nodeWidth, y: mcp(index).y) }

    private func offset(_ index: Int, of count: Int) -> CGFloat {
        CGFloat(index) - CGFloat(max(count, 1) - 1) / 2
    }
}

/// An agent in the graph: one that RouteHub can set up, or another one that is connected now.
struct GraphAgent: Identifiable {
    let id: String
    let name: String
    /// Nil when the user set up the agent by hand.
    let state: AgentState?
    /// The path of its config, to read.
    var config: String?
    var direct: [DirectMCP] = []
    let sessions: Int

    var isConnected: Bool { sessions > 0 }
    var isOn: Bool { state == .on || state == .outdated }

    /// Whether RouteHub can turn it on and off.
    var canChange: Bool {
        switch state {
        case .on, .off, .outdated: true
        case .notInstalled, .unreadable, nil: false
        }
    }

    var status: (text: String, tone: Tone) {
        if isConnected { return (sessions == 1 ? "1 session" : "\(sessions) sessions", .good) }
        return switch state {
        case .on: ("On, no session", .neutral)
        case .off, nil: ("Off", .neutral)
        case .outdated: ("Update needed", .warning)
        case .notInstalled: ("Not installed", .neutral)
        case .unreadable: ("Config has an error", .danger)
        }
    }

    var beam: Beam.Look {
        if isConnected { return .flowing }
        return switch state {
        case .on: .idle
        case .outdated: .stopped(.warning)
        case .unreadable: .stopped(.danger)
        case .off, .notInstalled, nil: .missing
        }
    }

    static func all(
        _ agents: [AgentStatus], connections: [AgentConnection], path: (URL) -> String
    ) -> [GraphAgent] {
        let known = agents.map { agent in
            GraphAgent(
                id: agent.id, name: agent.name, state: agent.state, config: path(agent.configFile),
                direct: agent.direct, sessions: connections.count { agent.opened($0) })
        }
        let others = connections.filter { connection in !agents.contains { $0.opened(connection) } }
        return known
            + Dictionary(grouping: others, by: \.displayName).sorted { $0.key < $1.key }.map { name, sessions in
                GraphAgent(id: "other:" + name, name: name, state: nil, sessions: sessions.count)
            }
    }
}

extension MCPStatus {
    fileprivate var beam: Beam.Look {
        switch state {
        case .connected: .flowing
        case .connecting: .idle
        case .needsSignIn: .stopped(.warning)
        case .failed: .stopped(.danger)
        case .off: .missing
        }
    }

    /// The state in the few words that fit in a node.
    var shortStatus: (text: String, tone: Tone) {
        if isSigningIn { return ("Signing in…", .info) }
        if health.isChecking { return ("Checking…", .info) }
        return switch state {
        case .connected: (enabledTools.count == 1 ? "1 tool" : "\(enabledTools.count) tools", .good)
        case .connecting: ("Connecting…", .neutral)
        case .needsSignIn: ("Sign-in needed", .warning)
        case .failed:
            switch health.issue {
            case .network: ("Unreachable", .warning)
            case .configuration: ("Check setup", .danger)
            case .credentials: ("Check credentials", .danger)
            case .discovery: ("Can’t list tools", .danger)
            default: ("Not connected", .danger)
            }
        case .off: (definition.isEnabled ? "Not started" : "Off", .neutral)
        }
    }
}

// MARK: - Nodes

private struct HubCore: View {
    let state: HubStatus.State?

    var body: some View {
        Circle()
            .fill(LinearGradient.brand().shadow(.inner(color: .white.opacity(0.4), radius: 0, y: 2)))
            .frame(width: 92, height: 92)
            .shadow(color: .brandGlow.opacity(0.45), radius: 20, y: 10)
            .overlay { Icon(.Icons.mcp, size: 42).foregroundStyle(.inkOnBrand) }
            .saturation(isRunning ? 1 : 0.2)
            .overlay(alignment: .bottom) {
                Text(label)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(isFailed ? .danger : .ink2)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(.backdrop.opacity(0.8), in: .capsule)
                    .overlay { Capsule().strokeBorder(.borderSubtle) }
                    .fixedSize()
                    .offset(y: 34)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
    }

    private var label: String {
        switch state {
        case .running: "hub running"
        case .failed: "hub not running"
        case .stopped, nil: "starting…"
        }
    }

    private var isRunning: Bool { state == .running }
    private var isFailed: Bool { if case .failed = state { true } else { false } }
}

private struct DirectPill: View {
    let item: DirectMCP
    let action: () -> Void
    @State private var hovered = false

    private let peach = Color(red: 1, green: 0.70, blue: 0.50)
    private let rose = Color(red: 0.94, green: 0.44, blue: 0.63)

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(item.id)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .lineLimit(1).truncationMode(.middle)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(peach)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 9).frame(height: 25)
            .foregroundStyle(.ink0)
            .background(
                LinearGradient(colors: [rose.opacity(hovered ? 0.33 : 0.19), peach.opacity(0.10)],
                               startPoint: .leading, endPoint: .trailing), in: Capsule())
            .overlay { Capsule().strokeBorder(peach.opacity(hovered ? 0.8 : 0.34)) }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help("Review direct MCP “\(item.id)” in \(item.agentName)")
        .accessibilityLabel("Review direct MCP \(item.id) in \(item.agentName)")
    }
}

private struct AgentNode: View {
    let agent: GraphAgent
    let size: CGSize
    let onReview: (_ isOn: Bool, _ isPreview: Bool) -> Void

    var body: some View {
        Button { isOutdated ? onReview(true, false) : onReview(!agent.isOn, true) } label: {
            HStack(spacing: 11) {
                AgentLogo(id: agent.id, size: 36)
                VStack(alignment: .leading, spacing: 3) {
                    Text(agent.name)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.ink0)
                    Text(agent.status.text)
                        .font(.system(size: 11.5))
                        .foregroundStyle(agent.status.tone == .neutral ? .ink2 : agent.status.tone.color)
                    if isOutdated {
                        Text("Review & update")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.warning)
                    } else if let config = agent.config {
                        Text(config)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.ink3)
                            .truncationMode(.middle)
                    }
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                // The place of the switch, which is no part of the button.
                if agent.canChange { Color.clear.frame(width: 42) }
            }
            .padding(.horizontal, 14)
            .frame(width: size.width, height: size.height)
        }
        // Stays where it is, or the switch would be left behind.
        .buttonStyle(NodeButtonStyle(tone: agent.status.tone, isLifted: false))
        .disabled(!agent.canChange)
        .help(help)
        .accessibilityLabel("\(agent.name), \(agent.status.text)")
        .accessibilityHint(help)
        .overlay(alignment: .trailing) {
            if agent.canChange {
                Toggle(
                    "Use RouteHub in \(agent.name)",
                    // Moves when the config has changed, not when it is clicked.
                    isOn: Binding { agent.isOn } set: { onReview($0, false) }
                )
                .toggleStyle(HubToggleStyle())
                .padding(.trailing, 14)
            }
        }
        .opacity(agent.state == .notInstalled && !agent.isConnected ? 0.55 : 1)
    }

    private var isOutdated: Bool { agent.state == .outdated }

    private var help: String {
        switch agent.state {
        case .on: "See what turning it off changes"
        case .off: "See what turning it on changes"
        case .outdated: "Review the connector path and agent ID"
        case .notInstalled, .unreadable: agent.config ?? ""
        case nil: "Set up by hand"
        }
    }
}

private struct MCPNode: View {
    let mcp: MCPStatus
    let size: CGSize
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                StatusDot(tone: mcp.shortStatus.tone)
                VStack(alignment: .leading, spacing: 2) {
                    Text(mcp.id)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.ink0)
                    Text(mcp.shortStatus.text)
                        .font(.system(size: 11.5))
                        .foregroundStyle(mcp.shortStatus.tone.color)
                }
                .lineLimit(1)
                .layoutPriority(1)
                Spacer(minLength: 0)
                // Whole, or not at all: a long name says the same.
                ViewThatFits(in: .horizontal) {
                    PrefixBadge(prefix: mcp.id).fixedSize()
                    Color.clear.frame(width: 0, height: 0)
                }
            }
            .padding(.horizontal, 14)
            .frame(width: size.width, height: size.height)
        }
        .buttonStyle(NodeButtonStyle(tone: mcp.shortStatus.tone))
        .opacity(mcp.state == .off ? 0.6 : 1)
        .accessibilityLabel("\(mcp.id), \(mcp.shortStatus.text)")
    }
}

private struct AddNode: View {
    let size: CGSize
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Icon(.Icons.plus, size: 15)
                Text("Add MCP").font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(.ink1)
            .frame(width: size.width, height: min(size.height, 46))
        }
        .buttonStyle(NodeButtonStyle(tone: .neutral, isDashed: true))
    }
}

/// How the agents see the tools of an MCP: `linear__*`.
struct PrefixBadge: View {
    let prefix: String

    var body: some View {
        Text(prefix + "__*")
            .font(.system(size: 10.5, design: .monospaced))
            .foregroundStyle(.cyan)
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(.cyan.opacity(0.1), in: .capsule)
            .overlay { Capsule().strokeBorder(.cyan.opacity(0.25)) }
    }
}

struct AgentLogo: View {
    let id: String
    let size: CGFloat

    var body: some View {
        Group {
            switch id {
            case "claude-code": logo(.Agents.claudeCode, background: Color(red: 0.961, green: 0.902, blue: 0.875))
            case "codex": logo(.Agents.codex, background: .white)
            case "cursor":
                Image(.Agents.cursor).resizable().scaledToFit().frame(width: size, height: size)
            case "hermes":
                Image(.Agents.hermes).resizable().scaledToFit().frame(width: size, height: size)
            case "opencode": logo(.Agents.opencode, background: Color(red: 0.075, green: 0.063, blue: 0.063))
            default:
                Icon(.Icons.terminal, size: size * 0.53)
                    .foregroundStyle(.ink2)
                    .frame(width: size, height: size)
                    .background(.control)
            }
        }
        .clipShape(.rect(cornerRadius: size * 0.3))
        .overlay { RoundedRectangle(cornerRadius: size * 0.3).strokeBorder(.white.opacity(0.08)) }
        .accessibilityHidden(true)
    }

    private func logo(_ image: ImageResource, background: Color) -> some View {
        Image(image).resizable().scaledToFit()
            .frame(width: size * 0.6, height: size * 0.6)
            .frame(width: size, height: size)
            .background(background)
    }
}

private struct NodeButtonStyle: ButtonStyle {
    let tone: Tone
    var isDashed = false
    var isLifted = true

    func makeBody(configuration: Configuration) -> some View {
        Face(style: self, label: configuration.label)
    }

    private struct Face: View {
        let style: NodeButtonStyle
        let label: Configuration.Label
        @State private var isHovered = false

        var body: some View {
            label
                .modifier(
                    NodeSurface(
                        tone: style.tone, isHovered: isHovered, isDashed: style.isDashed))
                .offset(y: isHovered && style.isLifted ? -2 : 0)
                .contentShape(.rect)
                .onHover { isHovered = $0 }
                .animation(Theme.easeOut, value: isHovered)
        }
    }
}

private struct NodeSurface: ViewModifier {
    let tone: Tone
    var isHovered = false
    var isDashed = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.large)
        content
            .background {
                shape.fill(.raised)
                    .shadow(color: glow, radius: 13)
                    .shadow(color: .black.opacity(isHovered ? 0.45 : 0), radius: 20, y: 16)
            }
            .overlay {
                shape.strokeBorder(
                    border, style: StrokeStyle(lineWidth: 1, dash: isDashed ? [4, 4] : []))
            }
    }

    private var border: Color {
        if isDashed { return .violet.opacity(isHovered ? 0.9 : 0.55) }
        return switch tone {
        case .good: .success.opacity(0.28)
        case .warning, .danger: tone.color.opacity(0.4)
        case .info: .cyan.opacity(0.35)
        case .neutral: isHovered ? .borderStrong : .borderSubtle
        }
    }

    private var glow: Color {
        tone.isProblem ? tone.color.opacity(0.12) : .clear
    }
}
