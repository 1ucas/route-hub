import RouteHubCore
import SwiftUI

/// The MCPs on the left, and the selected one, or a form, on the right.
struct MCPsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 0) {
            ScrollView { list.padding(20) }
                .frame(width: 284)
            Rectangle().fill(.borderSubtle).frame(width: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    notices
                    content
                }
                .frame(maxWidth: 1400, alignment: .topLeading)
                .padding(.horizontal, 28)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity)
            }
            // From the top again for each one.
            .id(model.isAddingMCP ? nil : model.selectedMCP?.id)
        }
    }

    @ViewBuilder private var notices: some View {
        HubFailure()
        if let warning = model.credentialWarning, !model.mcps.isEmpty {
            Notice(
                title: "Sign-ins and API keys are lost when you quit",
                detail: warning + " They are kept in memory, never in a file.", tone: .warning)
        }
        if model.needsAgent {
            Notice(title: "No agent uses RouteHub yet", detail: "Turn one on to use these tools in it.", tone: .info) {
                Button("Choose an agent") { model.section = .controlCenter }.buttonStyle(.link(.accent))
            }
        }
    }

    @ViewBuilder private var content: some View {
        @Bindable var model = model
        if isFormOpen {
            MCPForm(draft: $model.newMCP, canCancel: !model.mcps.isEmpty) { model.stopAdding() }
                .id("new")
        } else if let edited = model.editedMCP {
            // Not a binding that unwraps: SwiftUI reads it once more after the form closes.
            let draft = Binding { model.editedMCP ?? edited } set: { draft in
                if model.editedMCP != nil { model.editedMCP = draft }
            }
            MCPForm(draft: draft, canCancel: true) { model.editedMCP = nil }
                .id("edit " + edited.id)
        } else if let mcp = model.selectedMCP {
            MCPDetail(mcp: mcp).id(mcp.id)
        } else {
            Text("Starting…").noteStyle()
        }
    }

    /// Without MCPs, the form is all there is to show.
    private var isFormOpen: Bool { model.isAddingMCP || (model.mcps.isEmpty && model.hasLoaded) }

    private var list: some View {
        VStack(spacing: 4) {
            if !model.mcps.isEmpty {
                Button("Recheck connections") { model.recheckConnections() }
                    .buttonStyle(.link(.accent))
                    .padding(.bottom, 8)
            }
            ForEach(model.mcps) { mcp in
                MCPRow(mcp: mcp, isSelected: !isFormOpen && mcp.id == model.selectedMCP?.id) {
                    model.select(mcp.id)
                }
            }
            Button { model.startAdding() } label: {
                HStack(spacing: 10) {
                    Icon(.Icons.plus, size: 16)
                    Text("Add MCP").font(.system(size: 13.5, weight: .medium))
                }
                .foregroundStyle(.ink2)
                .frame(maxWidth: .infinity)
                .frame(height: 41)
            }
            .buttonStyle(RowButtonStyle(isSelected: isFormOpen, isDashed: true))
            .disabled(model.status?.state != .running)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("MCPs")
    }
}

private struct MCPRow: View {
    let mcp: MCPStatus
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                StatusDot(tone: mcp.shortStatus.tone)
                VStack(alignment: .leading, spacing: 2) {
                    Text(mcp.id)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.ink0)
                    Text(detail)
                        .font(.system(size: 11.5))
                        .foregroundStyle(mcp.shortStatus.tone.isProblem ? mcp.shortStatus.tone.color : .ink3)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(height: 55)
        }
        .buttonStyle(RowButtonStyle(isSelected: isSelected))
        .opacity(mcp.state == .off && !isSelected ? 0.7 : 1)
        .accessibilityLabel("\(mcp.id), \(detail)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var detail: String {
        let status = mcp.shortStatus.text
        guard mcp.callCount > 0 else { return status }
        return "\(status) · \(mcp.callCount.formatted()) \(mcp.callCount == 1 ? "call" : "calls")"
    }
}

private struct RowButtonStyle: ButtonStyle {
    let isSelected: Bool
    var isDashed = false

    func makeBody(configuration: Configuration) -> some View {
        Face(style: self, label: configuration.label)
    }

    private struct Face: View {
        let style: RowButtonStyle
        let label: Configuration.Label
        @State private var isHovered = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: Theme.Radius.medium)
            label
                .background(style.isSelected || isHovered ? .cardHover : .card, in: shape)
                .overlay {
                    shape.strokeBorder(
                        style.isSelected ? .violet : isHovered || style.isDashed ? .borderMuted : .borderSubtle,
                        style: StrokeStyle(lineWidth: 1, dash: style.isDashed ? [4, 3] : []))
                }
                .contentShape(shape)
                .onHover { isHovered = $0 }
        }
    }
}
