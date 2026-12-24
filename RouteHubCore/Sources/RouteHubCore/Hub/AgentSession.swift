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

    init(descriptor: Int32, hub: Hub) async {
        let connection = AgentConnection(id: UUID(), name: nil, connectedAt: .now)
        self.connection = connection
        self.descriptor = descriptor
        // Weak: the hub owns its sessions.
        let identify: @Sendable (Implementation?) async -> Void = { [weak hub] client in
            guard let client else { return }
            await hub?.identify(connection.id, as: client.title ?? client.name)
        }
        server = Server(
            info: Hub.implementation,
            capabilities: [.tools(listChanged: true)],
            admissionCheck: { context in await identify(context.clientInfo) })
        await server.setHandler(for: ListTools.self) { [weak hub] _, _ in
            ListTools.Result(tools: await hub?.listTools() ?? [])
        }
        await server.setHandler(for: CallTool.self) { [weak hub] parameters, _ in
            guard let hub else { throw MCPError.internalError("RouteHub is quitting.") }
            return try await hub.callTool(parameters.name, arguments: parameters.arguments)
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

    func identify(as name: String) { connection.name = name }

    nonisolated func notifyToolsChanged() {
        // Not awaited: an agent that stopped reading must not hold up the others.
        Task { try? await server.notify(ToolListChangedNotification.message()) }
    }
}
