import AppKit
import Network
import Observation
import RouteHubCore
import RouteHubIPC
import ServiceManagement

/// What the views show, and the actions they start.
@Observable
final class AppModel {
    enum Section: Hashable {
        case controlCenter, mcps, usage, settings
    }

    var section = Section.controlCenter
    /// The MCP the user picked. See ``selectedMCP``.
    private(set) var selection: MCPStatus.ID?
    /// Whether the form for a new MCP is open. What was typed stays until it is added.
    private(set) var isAddingMCP = false
    var newMCP = MCPDraft()
    /// The changes to the selected MCP, while its form is open.
    var editedMCP: MCPDraft?
    /// An action that failed, to show until the user dismisses it.
    var failure: Failure?

    private(set) var status: HubStatus?
    private(set) var agents: [AgentStatus] = []
    private(set) var opensAtLogin = SMAppService.mainApp.status == .enabled
    /// Nil until macOS has said it.
    private(set) var notificationPermission: NotificationPermission?

    /// Called after each new status.
    @ObservationIgnored var onStatusChange: () -> Void = {}
    /// Called when the user has allowed notifications.
    @ObservationIgnored var onNotificationsAllowed: () -> Void = {}
    /// Opens the window. Set by a view, because only a view can open one.
    @ObservationIgnored var openWindow: () -> Void = {}

    let paths = HubPaths.current()
    private var hub: Hub?
    private let pathMonitor = NWPathMonitor()
    private var receivedInitialPath = false
    private var wakeObserver: NSObjectProtocol?
    private let configurator: AgentConfigurator

    struct Failure {
        let title: String
        let message: String
    }

    init() {
        configurator = AgentConfigurator(
            home: paths.home, backups: paths.backups,
            connector: Bundle.main.bundleURL.appending(path: "Contents/MacOS/routehub-connector"))
    }

    // MARK: - Lifecycle

    func start() async {
        // A development run with another home stays out of the user's Keychain too.
        let vault =
            paths.isOverridden
            ? .memory(reason: "This is a development run with a home folder of its own.")
            : await CredentialVault.keychain(service: Bundle.main.bundleIdentifier ?? "RouteHub")
        let hub = Hub(paths: paths, vault: vault) { url in
            await MainActor.run { NSWorkspace.shared.open(url) }
        }
        self.hub = hub
        Task {
            for await status in hub.updates {
                self.status = status
                onStatusChange()
            }
        }
        refreshAgents()
        await hub.start()
        watchNetwork(hub)
    }

    func stop() async {
        pathMonitor.cancel()
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        await hub?.stop()
    }

    // A path change can happen before the VPN has finished connecting.
    private func watchNetwork(_ hub: Hub) {
        pathMonitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                // Startup already checks every MCP.
                if self.receivedInitialPath { await hub.networkDidChange() }
                self.receivedInitialPath = true
            }
        }
        pathMonitor.start(queue: .main)
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { _ in
            Task { await hub.networkDidChange() }
        }
    }

    func clearActivity() {
        perform("Couldn’t clear history") { try await $0.clearActivity() }
    }

    func restart() {
        Task { await hub?.start() }
    }

    // MARK: - MCPs

    var mcps: [MCPStatus] { status?.mcps ?? [] }
    /// Whether the list is known. Until then, an empty one does not mean that there are no MCPs.
    var hasLoaded: Bool { status.map { $0.state != .stopped } ?? false }
    var mcpsNeedingAttention: [MCPStatus] { mcps.filter(\.needsAttention) }

    func mcp(_ id: MCPStatus.ID) -> MCPStatus? { mcps.first { $0.id == id } }

    /// The MCP the user picked, or else the first one.
    var selectedMCP: MCPStatus? { selection.flatMap(mcp) ?? mcps.first }

    /// Adds or replaces an MCP, and shows it. Throws, for the form to show what to correct.
    func save(_ draft: MCPDraft) async throws {
        let (definition, secrets) = try draft.result()
        guard let hub else { return }
        if draft.editing == nil {
            try await hub.add(definition, secrets: secrets)
            newMCP = MCPDraft()
        } else {
            try await hub.update(definition, secrets: secrets)
        }
        select(definition.id)
    }

    func storedSecretNames(of id: MCPStatus.ID) async -> Set<String> {
        await hub?.storedSecretNames(of: id) ?? []
    }

    /// Why sign-ins and secrets are lost when the app quits. Nil when they are not.
    var credentialWarning: String? {
        guard case .memory(let reason) = status?.credentials else { return nil }
        return reason
    }

    /// Where secrets go, as a sentence for the forms.
    var secretStorageNote: String {
        switch status?.credentials {
        case .memory: "Kept in memory until you quit: this copy of the app can’t use the Keychain."
        case .keychain, nil: "Stored in the Keychain."
        }
    }

    func remove(_ mcp: MCPStatus) {
        perform("“\(mcp.id)” could not be removed") { try await $0.remove(mcp.id) }
    }

    func setEnabled(_ isEnabled: Bool, _ mcp: MCPStatus) {
        perform("“\(mcp.id)” could not be changed") { try await $0.setEnabled(isEnabled, for: mcp.id) }
    }

    func setEnabled(_ isEnabled: Bool, _ agent: AgentDefinition, of mcp: MCPStatus) {
        perform("Access to “\(mcp.id)” for \(agent.name) could not be changed") {
            try await $0.setEnabled(isEnabled, for: agent, of: mcp.id)
        }
    }

    func setEnabled(_ isEnabled: Bool, _ tool: ToolSummary, of mcp: MCPStatus) {
        perform("“\(tool.name)” could not be turned \(isEnabled ? "on" : "off")") {
            try await $0.setEnabled(isEnabled, for: tool.name, of: mcp.id)
        }
    }

    /// Caches the answers of a tool for some time, or stops with nil.
    func setCacheLimit(_ limit: Duration?, for tool: ToolSummary, of mcp: MCPStatus) {
        perform("The cache of “\(tool.name)” could not be changed") {
            try await $0.setCacheLimit(limit, for: tool.name, of: mcp.id)
        }
    }

    func clearCache(of mcp: MCPStatus) { perform("") { await $0.clearCache(of: mcp.id) } }

    func signIn(_ mcp: MCPStatus) { perform("") { await $0.signIn(mcp.id) } }
    /// Tries again now. Also cancels a sign-in.
    func reconnect(_ mcp: MCPStatus) { perform("") { await $0.reconnect(mcp.id) } }

    /// Opens the details of an MCP, and closes the forms.
    func select(_ id: MCPStatus.ID) {
        selection = id
        isAddingMCP = false
        editedMCP = nil
    }

    /// Goes to the page of the MCPs, with this one open.
    func show(_ mcp: MCPStatus) {
        select(mcp.id)
        section = .mcps
    }

    func startAdding() {
        isAddingMCP = true
        editedMCP = nil
        section = .mcps
    }

    func stopAdding() {
        isAddingMCP = false
        newMCP = MCPDraft()
    }

    private func perform(_ title: String, _ action: @escaping (Hub) async throws -> Void) {
        guard let hub else { return }
        Task {
            do {
                try await action(hub)
            } catch {
                failure = Failure(title: title, message: error.localizedDescription)
            }
        }
    }

    // MARK: - Agents

    /// Whether an MCP works, and no agent is there to use it.
    var needsAgent: Bool {
        mcps.contains { $0.state == .connected } && status?.agents.isEmpty == true
            && !agents.isEmpty && !agents.contains { $0.state == .on || $0.state == .outdated }
    }

    /// Reads the configs again.
    func refreshAgents() {
        Task {
            let configurator = configurator
            // Off the main thread: the config of Claude Code can be large.
            agents = await Task.detached {
                AgentDefinition.all.map(configurator.status)
            }.value
        }
    }

    func change(_ agent: AgentStatus, isOn: Bool) throws -> ConfigChange? {
        guard let definition = AgentDefinition.all.first(where: { $0.id == agent.id }) else { return nil }
        return try configurator.change(definition, isOn: isOn)
    }

    func apply(_ agent: AgentStatus, isOn: Bool) throws {
        guard let definition = AgentDefinition.all.first(where: { $0.id == agent.id }) else { return }
        defer { refreshAgents() }
        try configurator.apply(definition, isOn: isOn)
    }

    func matches(_ item: DirectMCP, definition: MCPDefinition) async -> Bool {
        await hub?.matchesDirectEntry(item, definition: definition) ?? false
    }

    func migrate(_ item: DirectMCP, id: String, existing: MCPDefinition?, remove: Bool) async throws {
        guard let hub, let agent = AgentDefinition.all.first(where: { $0.id == item.agentID }) else {
            throw DirectMCP.Problem("The hub is unavailable.")
        }
        defer { refreshAgents() }
        let current = configurator.status(of: agent)
        guard current.state != .outdated, current.direct.contains(item) else {
            throw DirectMCP.Problem("The agent config changed or needs a connector update. Refresh and review it again.")
        }
        let settings = try item.settings()
        if remove, !settings.secrets.isEmpty, credentialWarning != nil {
            throw DirectMCP.Problem("This build stores credentials only until quit. Keep the direct entry or use a Keychain-enabled build.")
        }
        let target = existing ?? MCPDefinition(id: id, connection: settings.connection)
        guard target.isEnabled(for: item.agentID) else {
            throw DirectMCP.Problem("Turn on “\(id)” for \(item.agentName) in MCPs before migrating.")
        }
        if existing == nil {
            try await hub.add(target, secrets: settings.secrets)
        }
        var startedSignIn = false
        let deadline = ContinuousClock.now + .seconds(150)
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            guard let status = await hub.status.mcps.first(where: { $0.id == id }),
                status.definition == target else {
                throw DirectMCP.Problem("The hub entry changed. Review the connection again.")
            }
            switch status.state {
            case .connected:
                try configurator.finishMigration(item, remove: remove)
                return
            case .needsSignIn where !startedSignIn:
                startedSignIn = true
                await hub.signIn(id)
            case .connecting: break
            case .needsSignIn where status.isSigningIn: break
            default:
                throw DirectMCP.Problem("The direct entry was kept. Check “\(id)” in MCPs and retry after it connects.")
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw DirectMCP.Problem("Verification timed out. The direct entry was kept.")
    }

    /// The path of a file, with `~` for the home folder.
    func shortPath(_ file: URL) -> String {
        let path = file.path(percentEncoded: false)
        let home = paths.home.path(percentEncoded: false)
        return path.hasPrefix(home) ? "~/" + path.dropFirst(home.count).drop { $0 == "/" } : path
    }

    // MARK: - App

    func recheck(_ mcp: MCPStatus) {
        perform("") { await $0.recheck(mcp.id) }
    }

    func recheckConnections() {
        perform("") { await $0.recheckConnections() }
    }

    /// Refresh agent configs and verify even apparently healthy sessions.
    func refresh() {
        refreshAgents()
        recheckConnections()
    }

    /// Agents store the path of the app, so a copy that moves later stops working.
    var isInApplications: Bool {
        Bundle.main.bundleURL.path(percentEncoded: false).hasPrefix("/Applications/")
    }

    func setOpensAtLogin(_ opens: Bool) {
        do {
            if opens { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            failure = Failure(
                title: "The login setting could not be changed", message: error.localizedDescription)
        }
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }

    /// Reads the permission again. macOS does not tell when the user changes it.
    @discardableResult
    func refreshNotificationPermission() async -> NotificationPermission {
        let permission = await NotificationPermission.current()
        if permission != notificationPermission {
            notificationPermission = permission
            if permission == .allowed { onNotificationsAllowed() }
        }
        return permission
    }

    /// Asks the user, unless they have answered before.
    func requestNotificationPermission() {
        Task {
            await NotificationPermission.request()
            await refreshNotificationPermission()
        }
    }
}

extension AgentConnection {
    var displayName: String { name ?? "Unknown agent" }
}

extension MCPStatus {
    var needsAttention: Bool { state == .needsSignIn || state == .failed }
}
