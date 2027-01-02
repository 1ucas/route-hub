import RouteHubCore
import SwiftUI

/// Everything about one MCP: its state, what to do about it, and its tools.
struct MCPDetail: View {
    @Environment(AppModel.self) private var model
    let mcp: MCPStatus

    @State private var showsAdvanced = false
    @State private var filter = ""
    @State private var showsOutput: Bool?
    @State private var showsCache = false
    @State private var isRemoving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            connection
            problem
            if mcp.state != .off { health }
            agentAccess
            advanced
            if !mcp.errorOutput.isEmpty { output }
        }
        .sheet(isPresented: $isRemoving) {
            Dialog(
                icon: .Icons.trash, title: "Remove \(mcp.id)?",
                actionTitle: "Remove", isDestructive: true, action: { model.remove(mcp) }
            ) {
                Text("Its sign-in and secrets are deleted, and the agents lose its tools.")
                    .font(.system(size: 13))
                    .lineSpacing(4)
                    .foregroundStyle(.ink2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
            }
            .frame(width: 420)
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            title
            Spacer(minLength: 0)
            actions
        }
    }

    private var title: some View {
        HStack(spacing: 10) {
            StatusDot(tone: mcp.shortStatus.tone)
            Text(mcp.id)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.ink0)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            PrefixBadge(prefix: mcp.id)
                .help("Agents see its tools with this prefix")
            Badge(badge, tone: mcp.shortStatus.tone)
        }
    }

    private var actions: some View {
        HStack(spacing: 4) {
            nextStep
            Button("Edit") { model.editedMCP = MCPDraft(editing: mcp.definition) }
                .buttonStyle(.link())
            Button("Remove") { isRemoving = true }
                .buttonStyle(.link(.danger))
            Toggle(
                "Use \(mcp.id)",
                isOn: Binding { mcp.definition.isEnabled } set: { model.setEnabled($0, mcp) }
            )
            .toggleStyle(HubToggleStyle())
            .padding(.leading, 6)
            .help(mcp.definition.isEnabled ? "Disconnect for every agent" : "Reconnect with saved agent settings")
        }
        .fixedSize()
    }

    private var badge: String { mcp.state == .connected && !mcp.health.isChecking ? "Connected" : mcp.shortStatus.text }

    @ViewBuilder private var nextStep: some View {
        if mcp.isSigningIn {
            Button("Cancel sign-in") { model.reconnect(mcp) }.buttonStyle(.link(.warning))
        } else if mcp.state == .needsSignIn {
            Button("Connect") { model.signIn(mcp) }
                .buttonStyle(.link(.accent))
                .help("Opens the browser to sign in")
        } else if mcp.state == .failed {
            Button("Retry connection") { model.recheck(mcp) }.buttonStyle(.link(.accent))
        }
    }

    // MARK: Connection

    @ViewBuilder private var connection: some View {
        switch mcp.definition.connection {
        case .oauth(let url, let clientID):
            CodeLine(text: url.absoluteString) { CopyButton(text: url.absoluteString, name: "URL") }
            if let clientID { fact("Client ID", clientID) }
        case .headers(let url, let names):
            CodeLine(text: url.absoluteString) { CopyButton(text: url.absoluteString, name: "URL") }
            fact("Headers", names.formatted(.list(type: .and)))
        case .command(let executable, let arguments, let names):
            let command = ShellWords.join([executable] + arguments)
            CodeLine(text: command) { CopyButton(text: command, name: "command") }
            if !names.isEmpty { fact("Environment", names.formatted(.list(type: .and))) }
        }
    }

    private func fact(_ name: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(name).fieldLabelStyle()
            Text(value)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.ink2)
                .textSelection(.enabled)
        }
        .padding(.horizontal, 2)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var problem: some View {
        if mcp.isSigningIn {
            Text("Waiting for you to sign in, in the browser…").noteStyle()
        } else if let problem = mcp.problem {
            Text(problem)
                .font(.system(size: 12.5))
                .lineSpacing(3)
                .foregroundStyle(mcp.shortStatus.tone.isProblem ? mcp.shortStatus.tone.color : .ink2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        } else if mcp.state == .needsSignIn {
            Text("Connect to sign in once, in the browser. Agents with access share the connection.").noteStyle()
        }
    }

    private var health: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Connection health").font(.system(size: 13, weight: .semibold)).foregroundStyle(.ink0)
                Spacer()
                if mcp.state == .connected {
                    Button("Recheck") { model.recheck(mcp) }
                        .buttonStyle(.link(.accent))
                        .disabled(mcp.health.isChecking)
                }
            }
            if let date = mcp.health.lastConnected {
                fact("Last connected", date.formatted(date: .abbreviated, time: .standard))
            }
            if let date = mcp.health.lastChecked {
                let timing = mcp.health.latency.map {
                    $0 < .milliseconds(1) ? "<1 ms" : $0.formatted(.units(allowed: [.milliseconds], width: .abbreviated))
                }
                fact("Last tool list", date.formatted(date: .abbreviated, time: .standard))
                if let timing { fact("Tool list latency", timing) }
            } else {
                Text("No successful check this session.").noteStyle()
            }
            if mcp.health.issue == .network {
                Text("Check your network or VPN, then retry the connection.").noteStyle()
            } else if mcp.health.issue == .discovery {
                Text("Check the server’s tools/list support and your account permissions.").noteStyle()
            }
        }
    }

    // MARK: Agent access

    private var agentAccess: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Agent access").font(.system(size: 15, weight: .semibold)).foregroundStyle(.ink0)
                Spacer()
                let count = AgentDefinition.all.count { mcp.definition.isEnabled(for: $0.id) }
                Badge(mcp.definition.isEnabled ? "\(count) of \(AgentDefinition.all.count) allowed" : "Paused",
                      tone: count > 0 ? .info : .neutral)
            }
            let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: AgentDefinition.all.count)
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(AgentDefinition.all) { agent in
                    AgentAccessCard(agent: agent, mcp: mcp)
                }
            }
            if !mcp.definition.isEnabled {
                Text("This MCP is off. Your choices apply when you turn it back on.").noteStyle()
            } else if model.agents.contains(where: { $0.state == .outdated }) {
                HStack {
                    Text("Review outdated connectors and restart those agents to apply access reliably.")
                        .noteStyle()
                    Button("Control Center") { model.section = .controlCenter }.buttonStyle(.link(.accent))
                }
            } else {
                Text("Applies to agents using RouteHub. Direct connections stay separate.").noteStyle()
            }
        }
        .padding(.vertical, 8)
    }

    private var advanced: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button { withAnimation(Theme.easeOut) { showsAdvanced.toggle() } } label: {
                HStack(spacing: 10) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .bold))
                        .rotationEffect(.degrees(showsAdvanced ? 90 : 0))
                        .foregroundStyle(.ink2)
                    Text("Advanced").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(.ink0)
                    Text("Tools & cache").font(.system(size: 12.5)).foregroundStyle(.ink2)
                    Spacer()
                    if !mcp.tools.isEmpty {
                        Text("\(mcp.enabledTools.count) of \(mcp.tools.count) tools on")
                            .font(.system(size: 12)).foregroundStyle(.ink2)
                    }
                }
                .padding(14)
                .cardSurface(radius: Theme.Radius.medium)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(showsAdvanced ? "Expanded" : "Collapsed")
            if showsAdvanced {
                if !mcp.tools.isEmpty {
                    Text("Tool switches and cache settings apply to every agent with access.").noteStyle()
                }
                if hasCache { cache }
                tools
                if mcp.tools.isEmpty, mcp.state != .connected, mcp.definition.isEnabled {
                    Text("Tools appear when this MCP connects.").noteStyle()
                }
            }
        }
    }

    // MARK: Tools

    @ViewBuilder private var tools: some View {
        if mcp.tools.isEmpty {
            if mcp.state == .connected {
                Text("This MCP has no tools.").noteStyle()
            } else if !mcp.definition.isEnabled {
                Text("It is off for every agent. Turn it on to see its tools.").noteStyle()
            }
        } else {
            let found = mcp.tools.filter(matches)
            VStack(spacing: 6) {
                if mcp.tools.count > 6 {
                    HubTextField(label: "Filter tools", text: $filter, prompt: "Filter \(mcp.tools.count) tools…")
                        .padding(.bottom, 4)
                }
                // Two columns in a wide window.
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 480), spacing: 6)], spacing: 6) {
                    ForEach(found) { ToolRow(tool: $0, mcp: mcp) }
                }
                if found.isEmpty { Text("No tool matches “\(filter)”.").noteStyle() }
            }
        }
    }

    private func matches(_ tool: ToolSummary) -> Bool {
        filter.isEmpty
            || [tool.name, tool.title, tool.description].contains {
                $0?.localizedStandardContains(filter) == true
            }
    }

    // MARK: Cache

    /// Whether there is something to say. An MCP that is off has no tools, and no answers.
    private var hasCache: Bool {
        !mcp.cachedAnswers.isEmpty || mcp.enabledTools.contains { mcp.definition.cacheLimits[$0.name] != nil }
    }

    /// What the numbers do not explain: why there are fewer answers than expected, or what
    /// happens to them now.
    private var cacheNote: String? {
        guard mcp.state == .connected else {
            return mcp.cachedAnswers.isEmpty
                ? nil : "Agents still get these answers while it is not connected, until their time ends."
        }
        return switch mcp.cacheNotice {
        case .cleared(let tool):
            "A call to “\(tool)” cleared the answers, because it may have changed something. If it only reads, cache it too, and it won’t clear them."
        case .error(let tool): "The last answer of “\(tool)” was an error, so it was not kept."
        case .tooLarge(let tool):
            "The last answer of “\(tool)” was too large to keep. The limit is \(CacheNotice.maximumAnswerSize.formatted(.byteCount(style: .memory)))."
        case nil: nil
        }
    }

    private var cache: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Text(cacheSummary).font(.system(size: 12)).foregroundStyle(.ink3)
                Spacer(minLength: 0)
                if !mcp.cachedAnswers.isEmpty {
                    Button(showsCache ? "Hide answers" : "Show answers") { showsCache.toggle() }
                        .buttonStyle(.link())
                    Button("Clear") { model.clearCache(of: mcp) }
                        .buttonStyle(.link(.danger))
                        .help("The next calls ask the MCP again")
                }
            }
            .padding(.leading, 2)
            if let cacheNote { Text(cacheNote).noteStyle().padding(.leading, 2) }
            if showsCache, !mcp.cachedAnswers.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(mcp.cachedAnswers) { CachedAnswerRow(answer: $0) }
                    }
                    .padding(12)
                }
                .frame(maxHeight: 180)
                .fixedSize(horizontal: false, vertical: true)
                .cardSurface(.sunken, radius: Theme.Radius.medium)
            }
        }
    }

    private var cacheSummary: String {
        let answers = mcp.cachedAnswers
        let hits = mcp.cacheHitCount
        let size = answers.reduce(0) { $0 + $1.size }.formatted(.byteCount(style: .memory))
        let kept =
            switch answers.count {
            case 0: "No answers in the cache"
            case 1: "1 answer in the cache, \(size)"
            default: "\(answers.count) answers in the cache, \(size)"
            }
        guard hits > 0 else { return kept }
        return kept + " · \(hits.formatted()) \(hits == 1 ? "call" : "calls") answered from it"
    }

    // MARK: Output

    /// Open from the start when it may say why the MCP does not work.
    private var isOutputShown: Bool { showsOutput ?? (mcp.state == .failed) }

    private var output: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { showsOutput = !isOutputShown } label: {
                Text(isOutputShown ? "Hide process output" : "Show process output")
            }
            .buttonStyle(.link())
            .padding(.leading, -8)
            if isOutputShown {
                ScrollView {
                    Text(mcp.errorOutput.joined(separator: "\n"))
                        .font(.system(size: 11.5, design: .monospaced))
                        .lineSpacing(3)
                        .foregroundStyle(.ink2)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
                .defaultScrollAnchor(.bottom)
                .frame(maxHeight: 180)
                .fixedSize(horizontal: false, vertical: true)
                .cardSurface(.sunken, radius: Theme.Radius.medium)
            }
        }
    }
}

private struct AgentAccessCard: View {
    @Environment(AppModel.self) private var model
    let agent: AgentDefinition
    let mcp: MCPStatus
    @State private var isHovered = false

    private var allowed: Bool { !mcp.definition.disabledAgents.contains(agent.id) }

    var body: some View {
        Toggle(isOn: Binding { allowed } set: { model.setEnabled($0, agent, of: mcp) }) {
            HStack(spacing: 7) {
                AgentLogo(id: agent.id, size: 28)
                VStack(alignment: .leading, spacing: 4) {
                    Text(agent.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(.ink0)
                    Text(allowed ? "Allowed" : "No access")
                        .font(.system(size: 12))
                        .foregroundStyle(allowed ? .success : .ink2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(HubToggleStyle(size: .small, showsLabel: true))
        .accessibilityLabel("Allow \(agent.name) to use \(mcp.id)")
        .padding(.vertical, 16)
        .padding(.horizontal, 9)
        .cardSurface(isHovered ? .cardHover : .card, border: isHovered ? .borderStrong : .borderSubtle)
        .onHover { isHovered = $0 }
        .help("Change access to \(mcp.id) for \(agent.name) only")
    }
}

private struct CachedAnswerRow: View {
    let answer: CachedAnswer

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(answer.tool).foregroundStyle(.ink1).layoutPriority(1)
            Text(answer.arguments ?? "no arguments")
                .foregroundStyle(.ink3)
                .truncationMode(.tail)
                .help(answer.arguments ?? "")
            Spacer(minLength: 0)
            // Counts down by itself.
            Text("\(answer.size.formatted(.byteCount(style: .memory))) · \(answer.expiresAt, style: .relative) left")
                .monospacedDigit()
                .foregroundStyle(.ink3)
                .fixedSize()
        }
        .font(.system(size: 11.5, design: .monospaced))
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}

private struct ToolRow: View {
    @Environment(AppModel.self) private var model
    let tool: ToolSummary
    let mcp: MCPStatus
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            summary.opacity(isOn ? 1 : 0.5)
            // Still says what is set, which counts again when the tool is on.
            CacheMenu(tool: tool, mcp: mcp).disabled(!isOn)
            Toggle("Use \(tool.name)", isOn: Binding { isOn } set: { model.setEnabled($0, tool, of: mcp) })
                .toggleStyle(HubToggleStyle(size: .small))
                .help(isOn ? "Turn off for every agent" : "Turn on for every agent")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .cardSurface(.sunken, border: isHovered ? .borderMuted : .clear, radius: Theme.Radius.medium)
        .onHover { isHovered = $0 }
    }

    private var isOn: Bool { !mcp.definition.disabledTools.contains(tool.name) }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(mcp.id + "__" + tool.name)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.ink1)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if tool.isReadOnly { Badge("read-only", tone: .good) }
                if tool.isDestructive { Badge("destructive", tone: .warning) }
            }
            if let description = tool.description ?? tool.title {
                Text(description)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.ink3)
                    .lineLimit(1)
                    .help(description)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Turns the cache of a tool on, and says for how long, in one choice.
private struct CacheMenu: View {
    @Environment(AppModel.self) private var model
    let tool: ToolSummary
    let mcp: MCPStatus

    var body: some View {
        Menu {
            // The user decides: what the MCP says about a tool is only a hint.
            Section(
                tool.isReadOnly
                    ? "Answer a repeated call from memory for"
                    : "Not marked read-only: a repeated call won’t run again"
            ) {
                Picker(
                    "Answer a repeated call from memory for",
                    selection: Binding { limit } set: { model.setCacheLimit($0, for: tool, of: mcp) }
                ) {
                    Text("Don’t cache").tag(Duration?.none)
                    ForEach(options, id: \.self) { Text(name(of: $0)).tag(Duration?.some($0)) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
        } label: {
            Text(limit.map { "Cached \(name(of: $0))" } ?? "Cache")
        }
        .menuStyle(.button)
        .buttonStyle(.link(limit == nil ? .plain : .accent))
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Cache of \(tool.name)")
        .accessibilityValue(limit.map(name) ?? "Off")
    }

    private var limit: Duration? { mcp.definition.cacheLimits[tool.name] }

    /// With the current one, which can be another when the config was edited by hand.
    private var options: [Duration] {
        let common: Set<Duration> = [.seconds(60), .seconds(5 * 60), .seconds(60 * 60), .seconds(24 * 60 * 60)]
        return common.union(limit.map { [$0] } ?? []).sorted()
    }

    private func name(of limit: Duration) -> String {
        limit.formatted(.units(allowed: [.days, .hours, .minutes, .seconds], width: .wide))
    }
}
