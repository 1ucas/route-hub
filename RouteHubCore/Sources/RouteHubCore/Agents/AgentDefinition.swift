import Foundation
import RouteHubIPC

/// An agent that can use the hub, described by data: where its MCP config is and what an entry
/// looks like there. Each supported connector ID has one entry in ``all``.
public struct AgentDefinition: Identifiable, Sendable {
    let agent: ConnectorAgent
    public var id: String { agent.rawValue }
    public let name: String
    /// Files or folders, relative to the home folder, that show the agent is installed.
    let markers: [String]
    /// Where the config can be, relative to the home folder. The first is created when none exists.
    let configFiles: [String]
    let format: ConfigFormat
    /// The keys that lead to the object with one entry per MCP.
    let section: [String]
    /// The entry that makes the agent start the connector at the given path.
    let makeEntry: @Sendable (_ connector: String, _ arguments: [ConfigValue]) -> ConfigValue

    func entry(_ connector: String) -> ConfigValue {
        makeEntry(connector, [.string("--agent"), .string(id)])
    }

    /// For old and hand-written entries only. Prefer the protocol name over the display title.
    static func matching(_ name: String) -> AgentDefinition? {
        let key = String(name.lowercased().filter { $0.isLetter || $0.isNumber })
        switch key {
        case "codexcli", "codexmcpclient", "codexdesktop", "codexappserver":
            return all.first { $0.agent == .codex }
        case "claudecodecli", "claudecodemcpclient":
            return all.first { $0.agent == .claudeCode }
        case "opencodecli", "opencodemcpclient":
            return all.first { $0.agent == .opencode }
        case "hermesagent", "hermescli", "hermesmcpclient":
            return all.first { $0.agent == .hermes }
        case "cursoride", "cursoragent", "cursormcpclient":
            return all.first { $0.agent == .cursor }
        default:
            return all.first { $0.id.replacing("-", with: "") == key }
        }
    }

    /// The name of the hub in the configs. Other tools have entries of their own.
    static let entryName = "routehub"

    var entryPath: [String] { section + [Self.entryName] }

    public static let all = [
        AgentDefinition(
            agent: .claudeCode,
            name: "Claude Code",
            // User scope: `mcpServers` at the top level of ~/.claude.json, which also holds the
            // state of Claude Code. An entry has `type`, `command`, `args` and `env`.
            // https://code.claude.com/docs/en/mcp (verified 2026-12-22)
            markers: [".claude", ".claude.json"],
            configFiles: [".claude.json"],
            format: .json,
            section: ["mcpServers"],
            makeEntry: { connector, arguments in
                .object([
                    .init("type", .string("stdio")),
                    .init("command", .string(connector)),
                    .init("args", .array(arguments)),
                    .init("env", .object([])),
                ])
            }),
        AgentDefinition(
            agent: .codex,
            name: "Codex",
            // `[mcp_servers.<name>]`, where only `command` is required. The CLI, the IDE extension
            // and the ChatGPT app share the file.
            // https://learn.chatgpt.com/docs/extend/mcp (verified 2026-12-22 with codex-cli 0.179.0)
            markers: [".codex"],
            configFiles: [".codex/config.toml"],
            format: .toml,
            section: ["mcp_servers"],
            makeEntry: { connector, arguments in
                .object([.init("command", .string(connector)), .init("args", .array(arguments))])
            }),
        AgentDefinition(
            agent: .opencode,
            name: "OpenCode",
            // `mcp.servers.<name>`, with the command and its arguments in one array. JSON or JSONC.
            // https://opencode.ai/docs/mcp-servers and /docs/config (verified 2026-12-22)
            markers: [".config/opencode"],
            configFiles: [".config/opencode/opencode.json", ".config/opencode/opencode.jsonc"],
            format: .jsonc,
            section: ["mcp", "servers"],
            makeEntry: { connector, arguments in
                .object([
                    .init("type", .string("local")),
                    .init("command", .array([.string(connector)] + arguments)),
                ])
            }),
        AgentDefinition(
            agent: .hermes,
            name: "Hermes",
            // Default profile. https://hermesagent.com/docs/user-guide/features/mcp
            markers: [".hermes"],
            configFiles: [".hermes/config.yaml"],
            format: .yaml,
            section: ["mcp_servers"],
            makeEntry: { connector, arguments in
                .object([.init("command", .string(connector)), .init("args", .array(arguments))])
            }),
        AgentDefinition(
            agent: .cursor,
            name: "Cursor",
            // Global settings only. https://cursor.com/docs/context/mcp
            markers: [".cursor"],
            configFiles: [".cursor/mcp.json"],
            format: .json,
            section: ["mcpServers"],
            makeEntry: { connector, arguments in
                .object([.init("command", .string(connector)), .init("args", .array(arguments))])
            }),
    ]
}
