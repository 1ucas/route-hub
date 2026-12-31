import Darwin
import Foundation
import MCP
import System

/// One agent connected to the hub: an MCP server of its own, on the socket its connector opened.
@HubActor
final class AgentSession {
    /// Larger than the SDK's 16 MiB, for screenshots and files in tool results.
    nonisolated static let maximumMessageLength = 64 << 20

    private(set) var connection: AgentConnection
    private let descriptor: Int32
    private let server: Server

    init(descriptor: Int32, hub: Hub, agent: AgentDefinition?) async {
        let connection = AgentConnection(id: UUID(), name: agent?.name, connectedAt: .now, agentID: agent?.id)
        self.connection = connection
        self.descriptor = descriptor
        // Weak: the hub owns its sessions.
        let identify: @Sendable (Implementation?) async -> Void = { [weak hub] client in
            guard let client else { return }
            await hub?.identify(connection.id, as: client)
        }
        server = Server(
            info: Hub.implementation,
            capabilities: [.tools(listChanged: true)],
            admissionCheck: { context in await identify(context.clientInfo) })
        await server.setHandler(for: ListTools.self) { [weak hub] _, _ in
            ListTools.Result(tools: await hub?.listTools(session: connection.id) ?? [])
        }
        await server.setHandler(for: CallTool.self) { [weak hub] parameters, _ in
            guard let hub else { throw MCPError.internalError("RouteHub is quitting.") }
            return try await hub.callTool(
                parameters.name, arguments: parameters.arguments, session: connection.id,
                agentTokens: ToolActivity.tokens(parameters.meta))
        }
    }

    /// Serves the agent until it disconnects.
    func run() async {
        let socket = FileDescriptor(rawValue: descriptor)
        do {
            try await server.start(
                transport: StdioTransport(
                    input: socket, output: socket, maximumMessageLength: Self.maximumMessageLength))
            try await server.waitUntilFinished()
        } catch {
            // The agent went away. There is nobody to tell.
        }
        await server.stop()
        close(descriptor)
    }

    func stop() async { await server.stop() }

    /// A configured connector takes precedence. On the legacy socket bind once, even for
    /// stateless clients that send implementation metadata with every request.
    func identify(as client: Implementation) {
        let agent = AgentDefinition.matching(client.name) ?? client.title.flatMap(AgentDefinition.matching)
        connection.agentID = agent?.id
        connection.name = agent?.name ?? client.title ?? client.name
    }

    nonisolated func notifyToolsChanged() {
        // Not awaited: an agent that stopped reading must not hold up the others.
        Task { try? await server.notify(ToolListChangedNotification.message()) }
    }
}
