import Foundation
import MCP

/// The actor that owns the state of the hub, its MCPs and its agent connections. Waiting on
/// processes and the network happens outside it, so a slow MCP does not hold up another.
@globalActor
public actor HubActor {
    public static let shared = HubActor()
}

/// One configured MCP: keeps a connection open, and reports its state and tools.
@HubActor
final class Upstream {
    let definition: MCPDefinition
    private let environment: HubEnvironment
    private let onChange: @HubActor () -> Void
    private let onToolsChange: @HubActor () -> Void

    private(set) var state = MCPState.connecting
    private(set) var problem: String?
    private(set) var isSigningIn = false
    private(set) var callCount = 0
    private(set) var errorOutput = LineBuffer()
    /// The tools of the last successful listing. They stay while the MCP is down: a call then
    /// gets an error that says what to do, where a missing tool would say nothing.
    private(set) var tools: [Tool] = []
    /// Whether the first attempt to connect has ended, well or not.
    private(set) var hasSettled = false

    private var health = ConnectionHealth()
    private var isRemote: Bool {
        if case .command = definition.connection { return false }
        return true
    }

    private var client: Client?
    private var loop: Task<Void, Never>?
    private let gate = SignInGate()
    private var authorizer: OAuthAuthorizer?
    private var redactor = Redactor([])
    /// Some servers accept a connection from anyone, and ask for a sign-in on a tool call.
    private var callNeededSignIn = false
    /// Whether to start with `initialize`, and not with `server/discover`. Some local MCPs quit
    /// when the first message is another one, and Xcode's answers it with a failed tool call.
    /// Kept for the next connections as long as it works.
    private var usesHandshake = false
    /// Whether the current attempt got as far as a working connection.
    private var hasConnected = false
    private var refresh = Refresh.idle

    private enum Refresh { case idle, running, runningAndStale }

    init(
        definition: MCPDefinition, environment: HubEnvironment,
        onChange: @escaping @HubActor () -> Void, onToolsChange: @escaping @HubActor () -> Void
    ) {
        self.definition = definition
        self.environment = environment
        self.onChange = onChange
        self.onToolsChange = onToolsChange
    }

    var status: MCPStatus {
        MCPStatus(
            definition: definition, state: state, health: health, problem: problem, isSigningIn: isSigningIn,
            tools: tools.map(ToolSummary.init),
            callCount: callCount, errorOutput: errorOutput.lines)
    }

    // MARK: - Control

    /// Verify a session without running a tool or tearing down a working connection.
    func recheck(automatic: Bool) {
        guard !isSigningIn, !health.isChecking, !automatic || isRemote else { return }
        switch state {
        case .failed:
            if automatic && (health.issue == .configuration || health.issue == .credentials) { return }
            start()
        case .connected:
            guard let client else { return }
            health.isChecking = true
            onChange()
            if refresh == .idle { Task { await refreshTools(on: client) } }
        case .off, .connecting, .needsSignIn:
            break
        }
    }

    /// Connects, and keeps connecting. Replaces the current connection, if any.
    ///
    /// - Parameter signingIn: Whether this attempt may open the browser.
    func start(signingIn: Bool = false) {
        let previous = loop
        previous?.cancel()
        client = nil
        isSigningIn = signingIn
        update(.connecting)
        loop = Task {
            // The previous connection closes first: a local MCP must not run twice.
            await gate.close()
            await previous?.value
            await keepConnected(signingIn: signingIn)
        }
    }

    /// Disconnects and ends the process of a local MCP.
    func stop() async {
        loop?.cancel()
        client = nil
        await endSignIn()
        await loop?.value
    }

    // MARK: - Connection

    private func keepConnected(signingIn: Bool) async {
        var signingIn = signingIn
        var failures = 0
        while !Task.isCancelled {
            if state != .connecting { update(.connecting, problem: problem) }
            hasConnected = false
            let started = ContinuousClock.now
            let failure: UpstreamFailure
            do {
                try await connect(signingIn: signingIn)
                failure = .temporary("The connection was lost.")
            } catch {
                failure = UpstreamFailure(error, connection: definition.connection)
            }
            // Replaced by a newer attempt, whose sign-in must not end here.
            guard !Task.isCancelled else { return }
            await endSignIn()
            guard !Task.isCancelled else { return }
            hasSettled = true
            signingIn = false
            switch failure {
            case .needsSignIn(let detail):
                return update(.needsSignIn, problem: detail)
            case .permanent(let message, let issue):
                return update(.failed, problem: message, issue: issue)
            case .temporary(let message, let issue):
                update(.failed, problem: message, issue: issue)
            }
            let stable = hasConnected && ContinuousClock.now - started >= environment.timing.stable
            failures = stable ? 1 : failures + 1
            if isRemote && failures > environment.timing.remoteRetries { return }
            try? await Task.sleep(for: environment.timing.retryDelay(afterFailures: failures))
        }
    }

    /// Connects once, and returns when the connection ends.
    private func connect(signingIn: Bool) async throws {
        switch definition.connection {
        case .oauth(let url, let clientID):
            let authorizer = makeAuthorizer(url: url, clientID: clientID)
            // Once for both attempts: the second must not ask for another sign-in.
            if signingIn { gate.open() }
            try await fallingBackToHandshake {
                try await run(
                    HTTPClientTransport(
                        endpoint: url, configuration: sessionConfiguration,
                        maximumMessageLength: AgentSession.maximumMessageLength, authorizer: authorizer),
                    timeout: environment.timing.remoteConnect
                ) {
                    if signingIn, self.callNeededSignIn, !self.gate.didPresent {
                        // The connection worked without a sign-in, but a call did not.
                        _ = try await authorizer.handleChallenge(
                            HTTPAuthorizationChallenge(statusCode: 401, headers: [:], endpoint: url),
                            session: URLSession(configuration: self.sessionConfiguration))
                    }
                    if signingIn { self.callNeededSignIn = false }
                }
            }
        case .headers(let url, _):
            let headers = try await secrets()
            for (name, value) in headers { RedirectGuard.protect(header: name, value: value, for: url) }
            try await fallingBackToHandshake {
                let transport = HTTPClientTransport(
                    endpoint: url, configuration: sessionConfiguration,
                    maximumMessageLength: AgentSession.maximumMessageLength
                ) { request in
                    for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
                }
                try await run(transport, timeout: environment.timing.remoteConnect)
            }
        case .command(let command, let arguments, _):
            try await fallingBackToHandshake { try await runProcess(command, arguments: arguments) }
        }
    }

    /// Runs `attempt`, and once more with `initialize` if the answer to `server/discover` is not
    /// one. The SDK does this itself only when the answer is an error.
    private func fallingBackToHandshake(_ attempt: () async throws -> Void) async throws {
        defer { if !hasConnected { usesHandshake = false } }
        do {
            try await attempt()
        } catch let error as ResultDecodingError
            where error.expectedTypeName == String(reflecting: DiscoverServer.Result.self)
            && !Task.isCancelled
        {
            usesHandshake = true
            try await attempt()
        }
    }

    /// The values the definition names, all of them present.
    private func secrets() async throws -> [String: String] {
        let secrets: [String: String]
        do {
            secrets = try await environment.vault.secrets(for: definition.id)
        } catch {
            throw UpstreamFailure.temporary("The Keychain is not available: \(error.localizedDescription)")
        }
        let missing = definition.secretNames.filter { secrets[$0] == nil }
        guard missing.isEmpty else {
            throw UpstreamFailure.permanent(
                "Edit this MCP and enter the value of \(missing.formatted(.list(type: .and))).")
        }
        redactor = Redactor(secrets.values)
        return secrets.filter { definition.secretNames.contains($0.key) }
    }

    private func runProcess(_ command: String, arguments: [String]) async throws {
        var values = ProcessInfo.processInfo.environment
        values.merge(try await secrets()) { _, new in new }
        let path = await environment.shellPath.value()
        // A PATH the user set for this MCP wins.
        if !definition.secretNames.contains("PATH") { values["PATH"] = path }
        guard let executable = ShellPath.locate(command, in: values["PATH"] ?? path) else {
            await environment.shellPath.invalidate()
            throw UpstreamFailure.permanent(
                "“\(command)” was not found. Install it, or enter its full path, and try again.")
        }
        errorOutput = LineBuffer()
        let process = try ChildProcess(
            executable: executable, arguments: arguments, environment: values)
        Task { [weak self] in
            for await text in process.errorOutput { self?.append(errorOutput: text) }
        }
        let transport = StdioTransport(
            input: process.standardOutput, output: process.standardInput,
            maximumMessageLength: AgentSession.maximumMessageLength)
        do {
            try await run(transport, process: process, timeout: environment.timing.localConnect)
            await process.terminate()
        } catch {
            let status = process.exitStatus
            await process.terminate()
            guard let status, !Task.isCancelled else { throw error }
            if !usesHandshake, !hasConnected {
                usesHandshake = true
                return try await runProcess(command, arguments: arguments)
            }
            throw UpstreamFailure.temporary("“\(command)” quit with status \(status).")
        }
    }

    /// Connects a client over `transport`, publishes its tools, and waits for the end.
    private func run(
        _ transport: any Transport, process: ChildProcess? = nil, timeout: Duration,
        afterConnecting: @HubActor () async throws -> Void = {}
    ) async throws {
        hasConnected = false
        let client = Client(
            info: Hub.implementation,
            configuration: [usesHandshake ? .handshake : .automatic, .connectTimeout(timeout)])
        await client.addNotificationHandler(for: ToolListChangedNotification.self) { [weak self, weak client] _ in
            guard let client else { return }
            // Not awaited: a slow listing must not delay the next notification.
            Task { await self?.refreshTools(on: client) }
        }
        // A process can end while one it started keeps the pipe open.
        let exitWatch = process.map { process in
            Task {
                await process.waitUntilExit()
                await client.disconnect()
            }
        }
        defer { exitWatch?.cancel() }
        try await withTaskCancellationHandler {
            do {
                try await client.connect(transport: transport)
                try await afterConnecting()
                // From here on, a change that arrives is not lost: it causes another listing.
                refresh = .running
                let listing = try await listTools(of: client)
                try Task.checkCancellation()
                await endSignIn()
                try Task.checkCancellation()
                self.client = client
                tools = listing.tools
                health.lastConnected = .now
                health.lastChecked = .now
                health.latency = listing.latency
                hasConnected = true
                hasSettled = true
                update(.connected)
                onToolsChange()
                let isStale = refresh == .runningAndStale
                refresh = .idle
                if isStale { await refreshTools(on: client) }
                try await client.waitUntilDisconnected()
            } catch {
                refresh = .idle
                self.client = nil
                await client.disconnect()
                throw error
            }
            refresh = .idle
            self.client = nil
            if process != nil { throw MCPError.connectionClosed }
        } onCancel: {
            Task { await client.disconnect() }
        }
    }

    private var sessionConfiguration: URLSessionConfiguration {
        let configuration = environment.sessionConfiguration()
        configuration.protocolClasses = [RedirectGuard.self] + (configuration.protocolClasses ?? [])
        return configuration
    }

    // MARK: - Sign-in

    private func makeAuthorizer(url: URL, clientID: String?) -> OAuthAuthorizer {
        // One for the life of this MCP: it holds the registration, and joins concurrent refreshes.
        if let authorizer { return authorizer }
        let gate = gate
        var configuration = OAuthConfiguration.authorizationCode(
            authentication: clientID.map { .publicClient(clientID: $0) } ?? .dynamicRegistration,
            redirectURI: environment.redirectURI,
            delegate: BrowserSignIn(
                gate: gate, timeout: environment.timing.signIn, openBrowser: environment.openBrowser))
        configuration.clientName = Hub.implementation.name
        configuration.applicationType = .native
        // The SDK asks this after it tried to refresh the token, and before it registers a client
        // and opens the browser. Status 0 is a refresh ahead of time, which is always fine.
        configuration.accessTokenProvider = { context, _ in
            guard context.statusCode == 0 || gate.isOpen else { throw SignInRequired() }
            return nil
        }
        let authorizer = OAuthAuthorizer(
            configuration: configuration,
            tokenStorage: environment.vault.tokenStorage(for: definition.id))
        self.authorizer = authorizer
        return authorizer
    }

    private func endSignIn() async {
        await gate.close()
        if isSigningIn {
            isSigningIn = false
            onChange()
        }
    }

    // MARK: - Tools

    private func listTools(of client: Client) async throws -> (tools: [Tool], latency: Duration?) {
        var timeout = environment.timing.listTools
        // Some servers ask for the sign-in here, and the user takes longer than a server.
        if isSigningIn { timeout += environment.timing.signIn }
        let started = ContinuousClock.now
        let alreadyPresented = gate.didPresent
        let result: [Tool]
        do {
            result = try await Client.withTimeout(timeout) {
                var tools: [Tool] = []
                var cursor: String?
                var seen: Set<String> = []
                repeat {
                    let page = try await client.listTools(cursor: cursor)
                    tools += page.tools
                    cursor = page.nextCursor
                    // A server that repeats a cursor would keep this going for ever.
                    if let cursor, !seen.insert(cursor).inserted { break }
                } while cursor != nil
                return tools
            }
        } catch {
            let failure = UpstreamFailure(error, connection: definition.connection)
            if case .temporary(let message, .other) = failure {
                throw UpstreamFailure.temporary("Couldn’t list tools. " + message, .discovery)
            }
            throw failure
        }
        return (result, gate.didPresent && !alreadyPresented ? nil : ContinuousClock.now - started)
    }

    /// Lists the tools again. Notifications that arrive meanwhile cause one more listing.
    private func refreshTools(on client: Client) async {
        guard refresh == .idle else {
            refresh = .runningAndStale
            return
        }
        guard client === self.client, state == .connected else { return }
        defer {
            if client === self.client { refresh = .idle }
        }
        repeat {
            refresh = .running
            do {
                let listing = try await listTools(of: client)
                guard client === self.client, state == .connected else { return }
                health.lastChecked = .now
                health.latency = listing.latency
                health.isChecking = false
                if listing.tools != tools {
                    tools = listing.tools
                    onToolsChange()
                }
                onChange()
            } catch {
                guard client === self.client, state == .connected, health.isChecking else { return }
                switch UpstreamFailure(error, connection: definition.connection) {
                case .needsSignIn(let detail):
                    loop?.cancel()
                    self.client = nil
                    update(.needsSignIn, problem: detail)
                case .permanent(let message, let issue):
                    loop?.cancel()
                    self.client = nil
                    update(.failed, problem: message, issue: issue)
                case .temporary:
                    // A forgotten session needs a new handshake. Never replay a tool call.
                    start()
                }
                return
            }
        } while refresh == .runningAndStale
    }

    /// Whether the MCP says that a tool changes nothing.
    func isReadOnly(_ tool: String) -> Bool {
        tools.first { $0.name == tool }?.annotations.readOnlyHint == true
    }

    /// Calls a tool. A call that fails is never sent again: it may have had an effect.
    func call(_ tool: String, arguments: [String: Value]?) async throws -> CallTool.Result {
        guard let client else { return .failure(unavailableMessage) }
        callCount += 1
        onChange()
        do {
            return try await client.callTool(name: tool, arguments: arguments)
        } catch {
            if Task.isCancelled { throw CancellationError() }
            guard UpstreamFailure.isTransportFailure(error) else { throw error }
            return .failure(handleFailedCall(error, client: client))
        }
    }

    /// Finds out what a failed call says about the connection, and returns what to tell the agent.
    private func handleFailedCall(_ error: any Error, client: Client) -> String {
        let isCurrent = client === self.client
        switch UpstreamFailure(error, connection: definition.connection) {
        case .needsSignIn(let detail):
            if isCurrent {
                callNeededSignIn = true
                loop?.cancel()
                self.client = nil
                update(.needsSignIn, problem: detail)
            }
            return signInMessage
        case .permanent(let message, _), .temporary(let message, _):
            if isCurrent { checkConnection(after: error, client: client) }
            return "The MCP “\(definition.id)” did not answer: \(redactor.redact(message)) "
                + "The call was not repeated, because it may have taken effect."
        }
    }

    private func checkConnection(after error: any Error, client: Client) {
        if (UpstreamFailure.cause(of: error) as? HTTPStatusError)?.isSessionExpired == true {
            return start()
        }
        Task {
            let answers = try? await Client.withTimeout(environment.timing.ping) {
                do {
                    try await client.ping()
                } catch let error where !UpstreamFailure.isTransportFailure(error) {
                    // An error from the MCP is an answer too.
                }
                return true
            }
            if answers != true, client === self.client { start() }
        }
    }

    private var signInMessage: String {
        "The MCP “\(definition.id)” needs a sign-in. "
            + "Ask the user to open RouteHub and click Connect on “\(definition.id)”. Other MCPs keep working."
    }

    private var unavailableMessage: String {
        switch state {
        case .needsSignIn: signInMessage
        default:
            "The MCP “\(definition.id)” is not connected"
                + (problem.map { ": \($0)" } ?? ".") + " Ask the user to look at it in RouteHub."
        }
    }

    // MARK: - State

    private func update(_ state: MCPState, problem: String? = nil, issue: ConnectionHealth.Issue? = nil) {
        health.issue = issue
        health.isChecking = false
        self.state = state
        self.problem = problem.map(redactor.redact)
        onChange()
    }

    private func append(errorOutput text: String) {
        errorOutput.append(redactor.redact(text))
        onChange()
    }
}

extension CallTool.Result {
    /// A failure the model can read. A protocol error may only reach the agent's log.
    static func failure(_ message: String) -> Self {
        Self(content: [.text(message)], isError: true)
    }
}

/// The last lines of a text that arrives in pieces.
struct LineBuffer: Sendable {
    static let maximumLines = 200
    static let maximumLineLength = 2000

    private(set) var lines: [String] = []
    private var endsWithNewline = true

    mutating func append(_ text: String) {
        var pieces = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if !endsWithNewline, !lines.isEmpty { pieces[0] = lines.removeLast() + pieces[0] }
        endsWithNewline = pieces.last == ""
        if endsWithNewline { pieces.removeLast() }
        lines = (lines + pieces.map { String($0.prefix(Self.maximumLineLength)) })
            .suffix(Self.maximumLines)
    }
}
