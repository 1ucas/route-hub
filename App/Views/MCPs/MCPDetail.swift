import RouteHubCore
import SwiftUI

/// Everything about one MCP: its state, what to do about it, and its tools.
struct MCPDetail: View {
    @Environment(AppModel.self) private var model
    let mcp: MCPStatus

    @State private var filter = ""
    @State private var showsOutput: Bool?
    @State private var isRemoving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            connection
            problem
            tools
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
            .help(mcp.definition.isEnabled ? "Turn off for every agent" : "Turn on for every agent")
        }
        .fixedSize()
    }

    private var badge: String { mcp.state == .connected ? "Connected" : mcp.shortStatus.text }

    @ViewBuilder private var nextStep: some View {
        if mcp.isSigningIn {
            Button("Cancel sign-in") { model.reconnect(mcp) }.buttonStyle(.link(.warning))
        } else if mcp.state == .needsSignIn {
            Button("Connect") { model.signIn(mcp) }
                .buttonStyle(.link(.accent))
                .help("Opens the browser to sign in")
        } else if mcp.state == .failed {
            Button("Try again") { model.reconnect(mcp) }.buttonStyle(.link(.accent))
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
            Text("Connect to sign in once, in the browser. Every agent then shares the connection.").noteStyle()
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
                    ForEach(found) { ToolRow(tool: $0, prefix: mcp.id) }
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

private struct ToolRow: View {
    let tool: ToolSummary
    let prefix: String
    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(prefix + "__" + tool.name)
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
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(.sunken, border: isHovered ? .borderMuted : .clear, radius: Theme.Radius.medium)
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
    }
}

