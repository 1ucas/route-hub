import RouteHubCore
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                header
                section("General") {
                    card {
                        HStack(spacing: 16) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Open at login")
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(.ink0)
                                Text("Without this, the app opens by itself when an agent needs it.").noteStyle()
                            }
                            .accessibilityHidden(true)
                            Toggle(
                                "Open at login",
                                isOn: Binding { model.opensAtLogin } set: { model.setOpensAtLogin($0) }
                            )
                            .toggleStyle(HubToggleStyle())
                            .accessibilityHint("Without this, the app opens by itself when an agent needs it.")
                        }
                    }
                    card { notifications }
                }
                section("Storage") {
                    if let warning = model.credentialWarning {
                        Notice(
                            title: "Sign-ins and API keys are lost when you quit",
                            detail: warning + " They are kept in memory, never in a file.", tone: .warning)
                    }
                    card {
                        LabeledField("Data folder") {
                            CodeLine(text: model.shortPath(model.paths.data)) {
                                // Opens the folder: Finder does not show it in the home folder.
                                Button("Open in Finder") { NSWorkspace.shared.open(model.paths.data) }
                                .buttonStyle(.link())
                            }
                        }
                        Text("Has your list of MCPs, and backups of the agents’ configs.").noteStyle()
                    }
                    card {
                        LabeledField("Sign-ins and secrets") {
                            Text(storage)
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(.ink0)
                        }
                    }
                }
                section("About") {
                    card {
                        LabeledField("Version") {
                            Text(version)
                                .font(.system(size: 13.5, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(.ink0)
                                .textSelection(.enabled)
                        }
                        Text("RouteHub is free. It has no accounts and no telemetry, and connects only to your MCPs and their sign-in servers.")
                            .noteStyle()
                    }
                }
            }
            .frame(maxWidth: 760)
            .padding(.horizontal, 32)
            .padding(.top, 28)
            .padding(.bottom, 40)
            .frame(maxWidth: .infinity)
        }
    }

    private var header: some View {
        HStack(spacing: 16) {
            Icon(.Icons.gear, size: 24)
                .foregroundStyle(.ink2)
                .frame(width: 52, height: 52)
                .cardSurface(.control, radius: Theme.Radius.large)
            VStack(alignment: .leading, spacing: 4) {
                Text("Settings")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(.ink0)
                    .accessibilityAddTraits(.isHeader)
                Text("How the app opens and notifies you, and where it keeps your data.")
                    .font(.system(size: 13.5))
                    .foregroundStyle(.ink2)
            }
        }
    }

    private var notifications: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Notifications")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.ink0)
                Text("Tell you when an MCP needs a sign-in, also when the window is closed.").noteStyle()
                if model.notificationPermission == .denied {
                    Text("The permission was denied. You can allow notifications in System Settings.").noteStyle()
                }
            }
            .accessibilityElement(children: .combine)
            switch model.notificationPermission {
            case .notAsked:
                Button("Allow") { model.requestNotificationPermission() }
                    .buttonStyle(.link(.accent))
                    .accessibilityLabel("Allow notifications")
            case .denied:
                Badge("Denied", tone: .warning)
                Button("Open System Settings") { NotificationPermission.openSystemSettings() }
                    .buttonStyle(.link(.accent))
                    .fixedSize()
            case .allowed:
                Badge("Allowed", tone: .good)
            case nil:
                EmptyView()
            }
        }
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title)
            content()
        }
    }

    private func card(@ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) { content() }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardSurface()
    }

    private var storage: String {
        switch model.status?.credentials {
        case .keychain: "In the Keychain"
        case .memory: "In memory, until you quit"
        case nil: "…"
        }
    }

    private var version: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        return "\(version) (\(info?["CFBundleVersion"] as? String ?? "?"))"
    }
}
