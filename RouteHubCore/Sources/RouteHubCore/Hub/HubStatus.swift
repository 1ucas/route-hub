import Foundation
import MCP

public enum MCPState: Hashable, Sendable {
    case off
    case connecting
    case connected
    case needsSignIn
    case failed
}

public struct ToolSummary: Hashable, Identifiable, Sendable {
    /// The name the MCP gave the tool, without the prefix the agents see.
    public let name: String
    public let title: String?
    public let description: String?
    /// What the MCP says about the tool. Nobody checks it.
    public let isReadOnly: Bool
    public let isDestructive: Bool
    public var id: String { name }

    init(_ tool: Tool) {
        name = tool.name
        title = tool.title
        description = tool.description
        isReadOnly = tool.annotations.readOnlyHint == true
        // The hint only means something for a tool that changes things.
        isDestructive = tool.annotations.destructiveHint == true && !isReadOnly
    }
}

/// An answer that is kept to repeat, without its content.
public struct CachedAnswer: Identifiable, Hashable, Sendable {
    static let maximumArgumentsLength = 300

    public let id: UUID
    /// The name the MCP gave the tool.
    public let tool: String
    /// The start of the arguments, as JSON. Nil when there are none.
    public let arguments: String?
    /// In bytes.
    public let size: Int
    public let expiresAt: Date
}

/// Why the cache of an MCP has less than the user may expect. Each case has the name of a tool.
public enum CacheNotice: Hashable, Sendable {
    /// A call to this tool may have changed something, so the answers were cleared.
    case cleared(by: String)
    /// The last answer of this tool was an error.
    case error(String)
    /// The last answer of this tool was over ``maximumAnswerSize``.
    case tooLarge(String)

    /// In bytes.
    public static let maximumAnswerSize = 8 << 20
}

/// Measurements belong to this running connection, never to the saved configuration.
public struct ConnectionHealth: Hashable, Sendable {
    public enum Issue: Hashable, Sendable {
        case network, credentials, configuration, discovery, other
    }

    public internal(set) var lastConnected: Date?
    public internal(set) var lastChecked: Date?
    /// Round trip for the complete tool list, excluding setup and browser sign-in.
    public internal(set) var latency: Duration?
    public internal(set) var issue: Issue?
    public internal(set) var isChecking = false
}

/// What the app shows about one MCP.
public struct MCPStatus: Identifiable, Hashable, Sendable {
    public internal(set) var definition: MCPDefinition
    public let state: MCPState
    public internal(set) var health = ConnectionHealth()
    /// The last error, until the MCP connects again.
    public let problem: String?
    /// True while the browser is open for a sign-in.
    public let isSigningIn: Bool
    /// Every tool of the MCP, also the ones that are off.
    public let tools: [ToolSummary]
    /// Tool calls since the app started, the ones answered from the cache included.
    public internal(set) var callCount: Int
    /// The calls answered without asking the MCP.
    public internal(set) var cacheHitCount = 0
    public internal(set) var cachedAnswers: [CachedAnswer] = []
    /// The last thing that kept an answer out of the cache. Nil once it no longer matters.
    public internal(set) var cacheNotice: CacheNotice?
    /// The last lines a local MCP wrote to stderr.
    public let errorOutput: [String]

    public var id: String { definition.id }

    /// The tools agents get: the ones that are on.
    public var enabledTools: [ToolSummary] {
        tools.filter { !definition.disabledTools.contains($0.name) }
    }
}

/// An agent connected to the hub now.
public struct AgentConnection: Identifiable, Hashable, Sendable {
    public let id: UUID
    /// What the agent calls itself. Nil until it says so.
    public internal(set) var name: String?
    public let connectedAt: Date
    public internal(set) var agentID: String?

    init(id: UUID, name: String?, connectedAt: Date, agentID: String? = nil) {
        self.id = id
        self.name = name
        self.connectedAt = connectedAt
        self.agentID = agentID ?? name.flatMap { AgentDefinition.matching($0)?.id }
    }
}

public struct HubStatus: Hashable, Sendable {
    public enum State: Hashable, Sendable {
        case stopped
        case running
        /// Agents cannot connect, for the given reason.
        case failed(String)
    }

    public var state: State = .stopped
    public var credentials: CredentialVault.Storage
    public var mcps: [MCPStatus] = []
    public var activity: [ToolActivity] = []
    public var activityProblem: String?
    public var agents: [AgentConnection] = []

    public var callCount: Int { mcps.reduce(0) { $0 + $1.callCount } }
}
