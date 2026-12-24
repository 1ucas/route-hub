import RouteHubCore
import SwiftUI

/// The form that adds or edits an MCP.
struct MCPForm: View {
    @Environment(AppModel.self) private var model
    @Binding var draft: MCPDraft
    let canCancel: Bool
    let onCancel: () -> Void

    private enum Field { case name, url, command }
    @FocusState private var focus: Field?
    @State private var problem: String?
    @State private var isSaving = false
    @State private var showsClientID = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(draft.editing.map { "Edit \($0.id)" } ?? "Add an MCP")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.ink0)
                .accessibilityAddTraits(.isHeader)
            HStack(alignment: .top, spacing: 16) {
                if draft.editing == nil {
                    LabeledField("Name") {
                        HubTextField(label: "Name", text: $draft.id, prompt: "linear")
                            .focused($focus, equals: .name)
                    }
                }
                LabeledField("Connects with") {
                    SegmentedPicker(
                        label: "Connects with",
                        options: [(.oauth, "Sign-in"), (.headers, "API key"), (.command, "Local command")],
                        selection: $draft.kind)
                }
            }
            switch draft.kind {
            case .oauth: signIn
            case .headers: apiKey
            case .command: localCommand
            }
            buttons
        }
        .onSubmit(save)
        .onAppear { showsClientID = !draft.clientID.isEmpty }
        .task {
            // Only when the user opened the form: without MCPs, it is always there.
            guard canCancel else { return }
            // The page can be as new as the form, and its fields take no focus before it is shown.
            try? await Task.sleep(for: .milliseconds(50))
            focus = draft.editing == nil ? .name : draft.kind == .command ? .command : .url
        }
        // Without MCPs the form is already open when the user asks to add one.
        .onChange(of: model.isAddingMCP) { _, isAdding in
            if isAdding, draft.editing == nil { focus = .name }
        }
        .task {
            guard let editing = draft.editing else { return }
            draft.keepStored(await model.storedSecretNames(of: editing.id))
        }
    }

    // MARK: Fields

    private var url: some View {
        LabeledField("URL") {
            HubTextField(label: "URL", text: $draft.url, prompt: "https://mcp.example.com/mcp")
                .focused($focus, equals: .url)
        }
    }

    @ViewBuilder private var signIn: some View {
        url
        note("After you add it, click Connect to sign in with the browser. This also works for servers that need no sign-in.")
        if showsClientID {
            HStack(alignment: .top, spacing: 16) {
                LabeledField("Client ID (optional)") {
                    HubTextField(label: "Client ID", text: $draft.clientID)
                }
                LabeledField("Redirect URL") {
                    let redirect = Hub.redirectURI.absoluteString
                    CodeLine(text: redirect) { CopyButton(text: redirect, name: "redirect URL") }
                }
            }
            note("Register the redirect URL with the service to get a client ID.")
        } else {
            Button("The server asks for a client ID") { showsClientID = true }
                .buttonStyle(.link())
                .padding(.leading, -8)
                .help("Only for servers that don’t register apps by themselves")
        }
    }

    @ViewBuilder private var apiKey: some View {
        url
        secrets(
            $draft.headers, title: "Headers", name: "Header", add: "Add header",
            text: "For Authorization, include the scheme, as in “Bearer abc123”.")
    }

    @ViewBuilder private var localCommand: some View {
        LabeledField("Command") {
            HubTextField(
                label: "Command", text: $draft.command, prompt: "npx -y @example/mcp-server",
                isMonospaced: true, isMultiline: true
            )
            .focused($focus, equals: .command)
        }
        note("Runs on this Mac with your permissions, and with the PATH of your shell.")
        secrets(
            $draft.environment, title: "Environment variables", name: "Name", add: "Add variable",
            text: "Put tokens here, not in the command.")
    }

    private func secrets(
        _ secrets: Binding<[MCPDraft.Secret]>, title: String, name: String, add: String, text: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).fieldLabelStyle()
            ForEach(secrets) { $secret in
                HStack(spacing: 8) {
                    HubTextField(label: name, text: $secret.name, prompt: name, isMonospaced: true)
                        // Another name is another secret: its value has to be entered.
                        .onChange(of: secret.name) { secret.isStored = false }
                    HubTextField(
                        label: "Value of \(secret.name)", text: $secret.value,
                        prompt: secret.isStored ? "Unchanged" : "Value", isSecure: true)
                    Button { secrets.wrappedValue.removeAll { $0.id == secret.id } } label: {
                        Icon(.Icons.close, size: 14)
                    }
                    .buttonStyle(TileButtonStyle())
                    .help("Remove")
                    .accessibilityLabel("Remove \(secret.name)")
                }
            }
            Button(add) { secrets.wrappedValue.append(MCPDraft.Secret()) }
                .buttonStyle(.link())
                .padding(.leading, -8)
            note(model.secretStorageNote + " " + text)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).noteStyle()
    }

    // MARK: Saving

    private var buttons: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let problem {
                Text(problem)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                Button(draft.editing == nil ? "Add MCP" : "Save", action: save)
                    .buttonStyle(.hubPrimary)
                    .disabled(isSaving || model.status?.state != .running)
                if canCancel {
                    Button("Cancel", action: onCancel)
                        .buttonStyle(.hubSecondary)
                        // Esc, wherever the focus is.
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
    }

    private func save() {
        guard !isSaving else { return }
        problem = nil
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                try await model.save(draft)
            } catch {
                problem = error.localizedDescription
                AccessibilityNotification.Announcement(error.localizedDescription).post()
            }
        }
    }
}
