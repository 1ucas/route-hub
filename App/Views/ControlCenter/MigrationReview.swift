import RouteHubCore
import SwiftUI

struct MigrationReview: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let item: DirectMCP

    @State private var remove = true
    @State private var existing: String?
    @State private var name = ""
    @State private var ready = false
    @State private var busy = false
    @State private var problem: String?
    @State private var unsupported: String?

    private var candidates: [MCPDefinition] {
        guard let settings = try? item.settings() else { return [] }
        return model.mcps.map(\.definition).filter {
            $0.connection.sharesTarget(with: settings.connection)
        }
    }

    private var otherAgents: [String] {
        guard let connection = try? item.settings().connection else { return [] }
        return model.agents.filter { agent in
            agent.id != item.agentID
                && agent.direct.contains { direct in
                    (try? direct.settings().connection.sharesTarget(with: connection)) == true
                }
        }.map(\.name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Migrate “\(item.id)” from \(item.agentName)")
                .font(.title3.bold())
            if let unsupported {
                Text(unsupported)
            } else {
                if !candidates.isEmpty {
                    Picker("Hub connection", selection: $existing) {
                        Text("Create a separate connection").tag(String?.none)
                        ForEach(candidates) { entry in
                            Text("Use existing “\(entry.id)”").tag(Optional(entry.id))
                        }
                    }
                    Text(
                        "The same target can use different accounts or settings. Choose the connection whose account and enabled tools you want to share."
                    )
                    .foregroundStyle(.ink2)
                }
                if existing == nil {
                    TextField("Hub name", text: $name)
                    Text("Agents using RouteHub will have access to this connection.")
                } else {
                    Text("This agent will use the account and tools of “\(existing ?? "")” on the hub.")
                }
                if item.enablesAgent {
                    Text(
                        "This also turns on RouteHub in \(item.agentName), giving it access to the tools allowed for this agent."
                    )
                }
                if !otherAgents.isEmpty {
                    Text(
                        "Also configured directly in \(otherAgents.formatted()). This migration applies only to \(item.agentName)."
                    )
                    .font(.callout).foregroundStyle(.ink2)
                }
                Divider()
                Toggle("Remove the direct “\(item.id)” entry from \(item.agentName)", isOn: $remove)
                    .toggleStyle(.checkbox)
                Text(
                    remove
                        ? "After the hub connects and lists tools, RouteHub backs up the agent config and removes this entry. Restart open agent sessions to use the change."
                        : "Keeping the direct connection can give this agent duplicate tools."
                )
                .font(.callout).foregroundStyle(.ink2)
            }
            if let problem { Text(problem).foregroundStyle(.warning) }
            HStack {
                if busy {
                    ProgressView().controlSize(.small)
                    Text("Verifying connection…")
                }
                Spacer()
                Button(unsupported == nil ? "Cancel" : "Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                if unsupported == nil {
                    Button(remove ? "Migrate to hub" : "Add to hub") { migrate() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!ready || model.status?.state != .running)
                }
            }
        }
        .padding(24).frame(width: 540)
        .background(.dialog).preferredColorScheme(.dark)
        .disabled(busy).interactiveDismissDisabled(busy)
        .task {
            do { _ = try item.settings() } catch {
                unsupported = error.localizedDescription
                return
            }
            let slug = item.id.lowercased().split { !$0.isASCII || !($0.isLetter || $0.isNumber) }.joined(
                separator: "-")
            let base = String((slug.isEmpty ? "mcp" : slug).prefix(26)).trimmingCharacters(
                in: CharacterSet(charactersIn: "-"))
            name = base
            var suffix = 2
            while model.mcp(name) != nil {
                name = "\(base)-\(suffix)"
                suffix += 1
            }
            var matches: [String] = []
            for candidate in candidates where await model.matches(item, definition: candidate) {
                matches.append(candidate.id)
            }
            if matches.count == 1 { existing = matches[0] }
            ready = true
        }
    }

    private func migrate() {
        let id = existing ?? name
        let target = candidates.first { $0.id == existing }
        guard existing == nil || target != nil else {
            problem = "The selected connection changed."
            return
        }
        busy = true
        problem = nil
        Task {
            defer { busy = false }
            do {
                try await model.migrate(item, id: id, existing: target, remove: remove)
                dismiss()
            } catch {
                problem = error.localizedDescription
                if let entry = model.mcp(id), await model.matches(item, definition: entry.definition) {
                    existing = id
                }
            }
        }
    }
}
