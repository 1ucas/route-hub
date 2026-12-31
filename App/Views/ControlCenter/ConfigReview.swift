import RouteHubCore
import SwiftUI

/// A change to the config of an agent, to look at before it is made.
struct ConfigReview: Identifiable {
    let id = UUID()
    let agent: AgentStatus
    let isOn: Bool
    /// Only to look at.
    let isPreview: Bool
    let change: ConfigChange
}

struct ConfigReviewDialog: View {
    @Environment(AppModel.self) private var model
    let review: ConfigReview

    var body: some View {
        Dialog(
            icon: .Icons.eye, title: title,
            hint: review.isPreview
                ? "Nothing changes from here. Use the switch to apply it."
                : "A backup is kept. Open sessions see the change after a restart.",
            actionTitle: review.isPreview ? nil : "Apply change",
            action: { try model.apply(review.agent, isOn: review.isOn) }
        ) {
            VStack(spacing: 0) {
                if review.isOn {
                    Text(review.agent.state == .outdated
                        ? "Update the connector so RouteHub can identify \(review.agent.name) and apply its MCP switches."
                        : "This adds RouteHub to \(review.agent.name). Your existing MCPs will still connect directly.")
                        .font(.system(size: 13))
                        .foregroundStyle(.ink1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                }
                Text(model.shortPath(review.change.file))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.ink3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .background(.card)
                    .overlay(alignment: .bottom) { Rectangle().fill(.borderSubtle).frame(height: 1) }
                file.padding(.horizontal, 20).padding(.vertical, 12)
            }
        }
        .frame(width: 760)
    }

    private var title: String {
        let action =
            switch (review.isOn, review.agent.state) {
            case (true, .outdated): "Update RouteHub"
            case (true, _): "Turn on RouteHub"
            case (false, _): "Turn off RouteHub"
            }
        return "\(review.isPreview ? "Preview: " : "")\(action) in \(review.agent.name)"
    }

    private var file: some View {
        VStack(spacing: 0) {
            HStack {
                Text(review.change.file.lastPathComponent)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.ink1)
                Spacer()
                Badge(
                    review.change.before == nil ? "New file" : "Modified",
                    tone: review.change.before == nil ? .good : .warning)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.card)
            .overlay(alignment: .bottom) { Rectangle().fill(.borderSubtle).frame(height: 1) }
            DiffView(lines: review.change.diff)
        }
        .cardSurface(.sunken, radius: Theme.Radius.small)
        .clipShape(.rect(cornerRadius: Theme.Radius.small))
    }
}

private struct DiffView: View {
    let lines: [DiffLine]

    init(lines: [DiffLine]) {
        // What follows the last line break is not a line.
        self.lines = lines.last.map { !$0.isOmission && $0.text.isEmpty } == true ? lines.dropLast() : lines
    }

    var body: some View {
        ScrollView([.vertical, .horizontal]) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    HStack(spacing: 0) {
                        Text(line.sign).foregroundStyle(.ink4).frame(width: 14, alignment: .leading)
                        // A config can be one very long line.
                        Text(line.shownText).italic(line.isOmission)
                    }
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(line.ink)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(line.fill)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(line.spokenText)
                }
            }
            .padding(.vertical, 8)
            .frame(minWidth: 718, alignment: .leading)
        }
        .frame(maxHeight: 340)
        .fixedSize(horizontal: false, vertical: true)
    }
}

extension DiffLine {
    fileprivate var isOmission: Bool { if case .omitted = kind { true } else { false } }

    fileprivate var shownText: String {
        if case .omitted(let count) = kind { return "… \(count) unchanged \(count == 1 ? "line" : "lines")" }
        return String(text.prefix(500))
    }

    fileprivate var sign: String {
        switch kind {
        case .same, .omitted: " "
        case .added: "+"
        case .removed: "-"
        }
    }

    fileprivate var spokenText: String {
        switch kind {
        case .same: "Same: \(shownText)"
        case .added: "Added: \(shownText)"
        case .removed: "Removed: \(shownText)"
        case .omitted: shownText
        }
    }

    fileprivate var ink: Color {
        switch kind {
        case .same, .omitted: .ink3
        case .added: .success
        case .removed: .danger
        }
    }

    fileprivate var fill: Color {
        switch kind {
        case .same, .omitted: .clear
        case .added: .success.opacity(0.1)
        case .removed: .danger.opacity(0.12)
        }
    }
}

// MARK: - Dialog

/// A question over the page, with a title, its content, and what to answer.
struct Dialog<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    let icon: ImageResource
    let title: String
    var hint: String?
    /// Nil when there is nothing to do but close it.
    let actionTitle: String?
    var isDestructive = false
    /// Closes the dialog, unless it throws: then the dialog says why.
    let action: () throws -> Void
    @ViewBuilder let content: Content
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Icon(icon, size: 18).foregroundStyle(.ink2)
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.ink0)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button { dismiss() } label: { Icon(.Icons.close) }
                    .buttonStyle(IconButtonStyle())
                    .accessibilityLabel("Close")
            }
            .padding(.leading, 20)
            .padding(.trailing, 14)
            .padding(.vertical, 12)
            divider
            content
            divider
            HStack(spacing: 10) {
                if let text = problem ?? hint {
                    Text(text)
                        .font(.system(size: 11.5))
                        .foregroundStyle(problem == nil ? .ink3 : .danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Button(actionTitle == nil ? "Close" : "Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(DialogButtonStyle(fill: nil))
                if let actionTitle {
                    Button(actionTitle, action: act)
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(DialogButtonStyle(fill: isDestructive ? .danger : .confirm))
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .background(.dialog)
        .preferredColorScheme(.dark)
    }

    private var divider: some View { Rectangle().fill(.borderSubtle).frame(height: 1) }

    private func act() {
        do {
            try action()
            dismiss()
        } catch {
            problem = error.localizedDescription
        }
    }
}

private struct DialogButtonStyle: ButtonStyle {
    /// Nil for a button that changes nothing.
    let fill: Color?

    func makeBody(configuration: Configuration) -> some View {
        Face(fill: fill, configuration: configuration)
    }

    private struct Face: View {
        let fill: Color?
        let configuration: Configuration
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .font(.system(size: 13, weight: fill == nil ? .medium : .semibold))
                .foregroundStyle(fill == nil ? .ink1 : .inkOnBrand)
                .frame(width: 128, height: 36)
                .cardSurface(
                    fill ?? (isHovered ? .controlHover : .control), border: fill == nil ? .borderSubtle : .clear,
                    radius: Theme.Radius.small)
                .brightness(isHovered && fill != nil ? 0.06 : 0)
                .contentShape(.rect)
                .onHover { isHovered = $0 }
        }
    }
}
