import Darwin
import Foundation
import MCP
import RouteHubIPC

/// The core of the app: one connection to each MCP, shared by every agent.
@HubActor
public final class Hub {
    /// Where the browser returns after a sign-in. Shown to the user, who registers it when a
    /// server needs a client ID.
    public nonisolated static let redirectURI = URL(string: "http://127.0.0.1:47823/callback")!

    nonisolated static let implementation = Implementation(
        name: "RouteHub",
        version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0")

    private let paths: HubPaths
    private let environment: HubEnvironment
    private let store: ConfigStore

    private var state = HubStatus.State.stopped
    private var definitions: [String: MCPDefinition] = [:]
    private var upstreams: [String: Upstream] = [:]
    private var sessions: [UUID: AgentSession] = [:]
    private var history: ActivityHistory?

    private var pendingCheck: Task<Void, Never>?
    private var listener: UnixSocketListener?
    private lazy var cache = ResponseCache { [weak self] in self?.publish() }

    /// The state of the hub, now and after every change. For one reader.
    public nonisolated let updates: AsyncStream<HubStatus>
    private let continuation: AsyncStream<HubStatus>.Continuation
    private var isPublishing = false

    public convenience nonisolated init(
        paths: HubPaths, vault: CredentialVault, openBrowser: @escaping @Sendable (URL) async -> Bool
    ) {
        self.init(paths: paths, environment: HubEnvironment(vault: vault, openBrowser: openBrowser))
    }

    nonisolated init(paths: HubPaths, environment: HubEnvironment) {
        self.paths = paths
        self.environment = environment
        store = ConfigStore(url: paths.config)
        (updates, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    public var status: HubStatus {
        HubStatus(
            state: state,
            credentials: environment.vault.storage,
            mcps: definitions.values.sorted { $0.id < $1.id }.map { definition in
                var status =
                    upstreams[definition.id]?.status
                    ?? MCPStatus(
                        definition: definition, state: .off, problem: nil, isSigningIn: false,
                        tools: [], callCount: 0, errorOutput: [])
                // Access, tool switches and cache limits change without a new connection.
                status.definition = definition
                status.cacheHitCount = cache.hitCount(of: definition.id)
                status.callCount += status.cacheHitCount
                status.cachedAnswers = cache.answers(of: definition.id)
                status.cacheNotice = cache.notice(about: definition.id)
                return status
            },
            activity: history?.events ?? [], activityProblem: history?.problem,
            agents: sessions.values.map(\.connection).sorted { $0.connectedAt < $1.connectedAt })
    }

    // MARK: - Lifecycle

    /// Loads the config, connects the MCPs and starts to accept agents. A failure is in the
    /// status, not thrown: the app stays open to show it.
    public func start() {
        guard state != .running, listener == nil else { return }
        do {
            try paths.createDataDirectory()
            definitions = try store.load()
            // Fails when another copy of the app is running, before anything is connected.
            listener = try UnixSocketListener(paths: paths) { [weak self] descriptor, agent in
                guard let self else {
                    close(descriptor)
                    return
                }
                Task { await self.accept(descriptor, agent: agent) }
            }
            history = ActivityHistory(url: paths.activity, limits: environment.measurementLimits) { [weak self] in
                self?.publish()
            }
            Task.detached(priority: .utility) { _ = CL100K.shared }
            state = .running
            for definition in definitions.values where definition.isEnabled { connect(definition) }
        } catch {
            state = .failed(error.localizedDescription)
        }
        publish()
    }

    /// Disconnects the agents and ends every local MCP.
    public func stop() async {
        guard state != .stopped else { return }
        pendingCheck?.cancel()
        pendingCheck = nil
        state = .stopped
        let finishing = history
        history = nil
        // Keep the listener lock until the last batch is safely on disk.
        await finishing?.finish()
        listener?.stop()
        listener = nil
        let sessions = sessions.values
        let upstreams = upstreams.values
        self.upstreams = [:]
        await withTaskGroup { group in
            for session in sessions { group.addTask { await session.stop() } }
            for upstream in upstreams { group.addTask { await upstream.stop() } }
        }
        definitions.keys.forEach(cache.forget)
        publish()
    }

    public func clearActivity() throws {
        try requireRunning()
        try history?.clear()
        publish()
    }

    // MARK: - MCPs

    /// Adds an MCP and connects to it.
    ///
    /// - Parameter secrets: The value of each of the definition's `secretNames`.
    public func add(_ definition: MCPDefinition, secrets: [String: String] = [:]) async throws {
        try requireRunning()
        try definition.validate()
        guard definitions[definition.id] == nil else {
            throw DefinitionError.duplicateID(definition.id)
        }
        // Left by an MCP of the same name whose removal did not finish.
        try await environment.vault.clearTokens(for: definition.id)
        try await environment.vault.setSecrets(
            secrets.filter { definition.secretNames.contains($0.key) }, for: definition.id)
        try save { $0[definition.id] = definition }
        if definition.isEnabled { connect(definition) }
        publish()
    }

    /// Replaces the definition of an MCP and reconnects.
    ///
    /// - Parameter secrets: The values that changed. The others stay as they are.
    public func update(_ definition: MCPDefinition, secrets: [String: String] = [:]) async throws {
        try requireRunning()
        try definition.validate()
        guard let current = definitions[definition.id] else { return }
        let merged = try await environment.vault.secrets(for: definition.id)
            .merging(secrets) { _, new in new }
            .filter { definition.secretNames.contains($0.key) }
        try await environment.vault.setSecrets(merged, for: definition.id)
        if current.connection != definition.connection {
            // A token is for one server and one client.
            try await environment.vault.clearTokens(for: definition.id)
        }
        try save { $0[definition.id] = definition }
        await replaceConnection(of: definition.id)
    }

    /// Removes an MCP, with its tokens and other secrets.
    public func remove(_ id: String) async throws {
        try requireRunning()
        try save { $0[id] = nil }
        await replaceConnection(of: id)
        try await environment.vault.clearTokens(for: id)
        try await environment.vault.setSecrets([:], for: id)
    }

    public func setEnabled(_ isEnabled: Bool, for id: String) async throws {
        try requireRunning()
        guard var definition = definitions[id], definition.isEnabled != isEnabled else { return }
        definition.isEnabled = isEnabled
        try save { $0[id] = definition }
        await replaceConnection(of: id)
    }

    /// The names of the header or environment values that are stored. Never the values.
    public func storedSecretNames(of id: String) async -> Set<String> {
        Set((try? await environment.vault.secrets(for: id).keys) ?? [:].keys)
    }

    /// OAuth account identity is unavailable from an agent config. Require an explicit choice.
    public func matchesDirectEntry(_ item: DirectMCP, definition: MCPDefinition) async -> Bool {
        guard let settings = try? item.settings(), definition.disabledTools.isEmpty,
            definition.isEnabled(for: item.agentID) else { return false }
        switch (settings.connection, definition.connection) {
        case (.command(let exe, let args, _), .command(let other, let otherArgs, _)):
            guard exe == other, args == otherArgs else { return false }
        case (.headers(let url, _), .headers(let other, _)):
            guard url == other else { return false }
        default: return false
        }
        return (try? await environment.vault.secrets(for: definition.id)) == settings.secrets
    }

    /// A wake and several path changes often arrive together. Let DNS and routes settle.
    public func networkDidChange() {
        guard state == .running else { return }
        pendingCheck?.cancel()
        pendingCheck = Task { [weak self, delay = environment.timing.networkSettle] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            for upstream in upstreams.values { upstream.recheck(automatic: true) }
        }
    }

    /// Verify live sessions too. A sleeping Mac can miss a session expiring.
    public func recheckConnections() {
        guard state == .running else { return }
        pendingCheck?.cancel()
        for upstream in upstreams.values { upstream.recheck(automatic: false) }
    }

    public func recheck(_ id: String) {
        upstreams[id]?.recheck(automatic: false)
    }

    /// Connects again now, without opening the browser. Also cancels a sign-in.
    public func reconnect(_ id: String) { upstreams[id]?.start() }

    /// Connects, and opens the browser if the server asks for a sign-in.
    public func signIn(_ id: String) async {
        // The user may sign in to another account.
        cache.clear(id)
        // One at a time: they share the address the browser returns to.
        for upstream in upstreams.values where upstream.isSigningIn {
            await upstream.stop()
            if upstream.definition.id != id { upstream.start() }
        }
        upstreams[id]?.start(signingIn: true)
    }

    /// Change routing only. Other agents keep their process, sign-in and cached answers.
    public func setEnabled(_ isEnabled: Bool, for agent: AgentDefinition, of id: String) throws {
        try requireRunning()
        guard var definition = definitions[id], definition.disabledAgents.contains(agent.id) == isEnabled
        else { return }
        if isEnabled {
            definition.disabledAgents.remove(agent.id)
        } else {
            definition.disabledAgents.insert(agent.id)
        }
        try save { $0[id] = definition }
        publish()
        for session in sessions.values where session.connection.agentID == agent.id {
            session.notifyToolsChanged()
        }
    }

    /// Turns a tool on or off, for every agent. Its time limit in the cache stays for when it is
    /// on again.
    public func setEnabled(_ isEnabled: Bool, for tool: String, of id: String) throws {
        try requireRunning()
        guard var definition = definitions[id], definition.disabledTools.contains(tool) == isEnabled
        else { return }
        if isEnabled {
            definition.disabledTools.remove(tool)
        } else {
            definition.disabledTools.insert(tool)
        }
        try save { $0[id] = definition }
        // Nobody can ask for its answers now, and they would be old later.
        if !isEnabled { cache.clear(id, tool: tool) }
        publish()
        toolsDidChange(in: id)
    }

    /// Sets for how long the answers of a tool are kept. Nil turns the cache off for the tool.
    public func setCacheLimit(_ limit: Duration?, for tool: String, of id: String) throws {
        try requireRunning()
        guard var definition = definitions[id], definition.cacheLimits[tool] != limit else { return }
        definition.cacheLimits[tool] = limit
        try definition.validate()
        try save { $0[id] = definition }
        // What is there was kept for the time set before.
        cache.clear(id, tool: tool)
        publish()
        // The description says it.
        toolsDidChange(in: id)
    }

    /// Forgets the answers kept for an MCP.
    public func clearCache(of id: String) { cache.clear(id) }

    private func requireRunning() throws {
        // Without the config in memory, saving would replace the file with an empty one.
        if case .failed(let reason) = state { throw HubError.notRunning(reason) }
        guard state == .running else { throw HubError.notRunning("RouteHub is not running.") }
    }

    private func save(_ change: (inout [String: MCPDefinition]) -> Void) throws {
        var changed = definitions
        change(&changed)
        try store.save(changed)
        definitions = changed
    }

    private func connect(_ definition: MCPDefinition) {
        let upstream = Upstream(
            definition: definition, environment: environment,
            onChange: { [weak self] in self?.publish() },
            onToolsChange: { [weak self] in self?.toolsDidChange(in: definition.id) })
        upstreams[definition.id] = upstream
        upstream.start()
    }

    /// Closes the connection of an MCP, and opens one if it is on.
    private func replaceConnection(of id: String) async {
        await upstreams.removeValue(forKey: id)?.stop()
        cache.forget(id)
        // The definition as it is now: it can have changed while the connection was closing.
        if state == .running, upstreams[id] == nil, let definition = definitions[id], definition.isEnabled {
            connect(definition)
        }
        publish()
        toolsDidChange()
    }

    // MARK: - Agents

    private func accept(_ descriptor: Int32, agent: ConnectorAgent?) async {
        let definition = AgentDefinition.all.first { $0.agent == agent }
        let session = await AgentSession(descriptor: descriptor, hub: self, agent: definition)
        guard state == .running else { close(descriptor); return }
        sessions[session.connection.id] = session
        publish()
        await session.run()
        sessions[session.connection.id] = nil
        publish()
    }

    func identify(_ session: UUID, as client: Implementation) {
        guard let session = sessions[session], session.connection.name == nil else { return }
        session.identify(as: client)
        publish()
    }

    /// The tools that are on, of every MCP that is on, prefixed.
    func listTools(session: UUID) async -> [Tool] {
        guard let connection = sessions[session]?.connection else { return [] }
        await settle { definitions[$0.definition.id]?.isEnabled(for: connection.agentID) == true }
        return upstreams.values.sorted { $0.definition.id < $1.definition.id }.flatMap { upstream -> [Tool] in
            guard let definition = definitions[upstream.definition.id],
                definition.isEnabled(for: connection.agentID) else { return [] }
            return upstream.tools.filter { !definition.disabledTools.contains($0.name) }.map { tool in
                var tool = tool
                if let limit = definition.cacheLimits[tool.name] {
                    tool.description = Self.description(tool.description, cachedFor: limit)
                }
                tool.name = ToolName.qualified(tool.name, in: upstream.definition.id)
                // Tasks are not relayed, so do not offer them.
                tool.execution = nil
                return tool
            }
        }
    }

    /// Tells the model that an answer may be old, and that a repeated call does not run again. It
    /// has no other way to know.
    private static func description(_ description: String?, cachedFor limit: Duration) -> String {
        let time = limit.formatted(
            .units(allowed: [.days, .hours, .minutes, .seconds], width: .wide)
                .locale(Locale(identifier: "en_US")))
        let note = "Cached by RouteHub: the same arguments get the same answer for up to \(time)."
        return [description, note].compactMap { $0 }.joined(separator: "\n\n")
    }

    /// Waits, for a limited time, for MCPs that have not tried to connect yet. The app may have
    /// just been opened by the agent that asks.
    private func settle(_ isAwaited: (Upstream) -> Bool) async {
        let deadline = ContinuousClock.now + environment.timing.settle
        while upstreams.values.contains(where: { !$0.hasSettled && isAwaited($0) }),
            ContinuousClock.now < deadline, !Task.isCancelled
        {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    func callTool(
        _ name: String, arguments: [String: Value]?, session: UUID
    ) async throws -> CallTool.Result {
        guard let (id, tool) = ToolName.split(name), let upstream = upstreams[id] else {
            throw MCPError.invalidParams("Unknown tool “\(name)”. No MCP in RouteHub matches its prefix.")
        }
        guard let connection = sessions[session]?.connection else {
            return .failure("The RouteHub session has ended.")
        }
        let start = ContinuousClock.now
        var ticket: TokenTicket?
        func record(_ outcome: ToolActivity.Outcome, result: CallTool.Result? = nil, error: MCPError? = nil) {
            guard let history else { return }
            let event = ToolActivity(
                agent: String((connection.name ?? "Unknown").prefix(100)), mcp: id,
                tool: String(tool.prefix(256)), duration: start.duration(to: .now),
                outcome: outcome, requestTokens: ticket?.counts?.request, responseTokens: ticket?.counts?.response)
            history.append(event)
            if ticket?.counts == nil {
                history.measurements.submit(event.id, ticket: ticket ?? TokenTicket()) {
                    TrafficTokens(name: name, arguments: arguments, result: result, error: error)
                }
            }
            publish()
        }
        // Settings can change while waiting for initial discovery. Check again before cache
        // lookup or dispatch, and never call a replaced upstream.
        await settle { $0 === upstream && definitions[id]?.isEnabled(for: connection.agentID) == true }
        guard upstreams[id] === upstream, let definition = definitions[id],
            definition.isEnabled(for: connection.agentID) else {
            let denied = CallTool.Result.failure("The MCP “\(id)” is unavailable to this agent in RouteHub. The tool was not called.")
            record(.blocked, result: denied)
            return denied
        }
        // An agent can still have the list from before. The call reaches neither the cache nor the
        // MCP, so it clears no answers.
        guard !definition.disabledTools.contains(tool) else {
            let denied = CallTool.Result.failure(
                "The user turned off the tool “\(tool)” of the MCP “\(id)” in RouteHub, so it was not called. "
                    + "If you need it, ask the user to turn it on in RouteHub.")
            record(.blocked, result: denied)
            return denied
        }
        do {
            var hit = false
            let result: CallTool.Result
            if let limit = definition.cacheLimits[tool] {
                let key = ResponseCache.Key(mcp: id, tool: tool, arguments: arguments)
                result = try await cache.answer(
                    to: key, keptFor: limit, onHit: { hit = true },
                    onAnswer: { ticket = arguments == nil ? $0.omitted : $0.present }
                ) {
                    try await upstream.call(tool, arguments: arguments)
                }
            } else {
                // Writes may invalidate answers even when they fail.
                defer { if !upstream.isReadOnly(tool) { cache.clear(id, because: tool) } }
                result = try await upstream.call(tool, arguments: arguments)
            }
            // A cache hit still delivers a complete response to the agent.
            record(result.isError ? .error : (hit ? .cacheHit : .success), result: result)
            return result
        } catch {
            record(error is CancellationError ? .cancelled : .error, error: error as? MCPError)
            throw error
        }
    }

    /// A connection replacement or removal can affect previously visible tools, so broadcast
    /// those changes. For a live MCP, only notify sessions that can see its tools.
    private func toolsDidChange(in id: String? = nil) {
        for session in sessions.values {
            if let id, definitions[id]?.isEnabled(for: session.connection.agentID) != true { continue }
            session.notifyToolsChanged()
        }
    }

    // MARK: - Status

    /// Publishes the status soon. Joins changes that come together, such as lines of output.
    private func publish() {
        guard !isPublishing else { return }
        isPublishing = true
        Task {
            try? await Task.sleep(for: .milliseconds(30))
            isPublishing = false
            continuation.yield(status)
        }
    }
}

public enum HubError: LocalizedError {
    case notRunning(String)

    public var errorDescription: String? {
        switch self {
        case .notRunning(let reason): reason
        }
    }
}
