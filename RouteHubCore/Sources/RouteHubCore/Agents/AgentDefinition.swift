import Foundation

/// An agent that can use the hub, described by data: where its MCP config is and what an entry
/// looks like there. To support another agent with a JSON or TOML config, add it to ``all``.
public struct AgentDefinition: Identifiable, Sendable {
    public let id: String
    public let name: String
    /// Files or folders, relative to the home folder, that show the agent is installed.
    let markers: [String]
    /// Where the config can be, relative to the home folder. The first is created when none exists.
    let configFiles: [String]
    let format: ConfigFormat
    /// The keys that lead to the object with one entry per MCP.
    let section: [String]
    /// The entry that makes the agent start the connector at the given path.
    let entry: @Sendable (_ connector: String) -> ConfigValue

    /// The name of the hub in the configs. Other tools have entries of their own.
    static let entryName = "routehub"

    var entryPath: [String] { section + [Self.entryName] }

    public static let all = [
        AgentDefinition(
            id: "claude-code",
            name: "Claude Code",
            // User scope: `mcpServers` at the top level of ~/.claude.json, which also holds the
            // state of Claude Code. An entry has `type`, `command`, `args` and `env`.
            // https://code.claude.com/docs/en/mcp (verified 2026-12-22)
            markers: [".claude", ".claude.json"],
            configFiles: [".claude.json"],
            format: .json,
            section: ["mcpServers"],
            entry: { connector in
                .object([
                    .init("type", .string("stdio")),
                    .init("command", .string(connector)),
                    .init("args", .array([])),
                    .init("env", .object([])),
                ])
            }),
        AgentDefinition(
            id: "codex",
            name: "Codex",
            // `[mcp_servers.<name>]`, where only `command` is required. The CLI, the IDE extension
            // and the ChatGPT app share the file.
            // https://learn.chatgpt.com/docs/extend/mcp (verified 2026-12-22 with codex-cli 0.179.0)
            markers: [".codex"],
            configFiles: [".codex/config.toml"],
            format: .toml,
            section: ["mcp_servers"],
            entry: { connector in .object([.init("command", .string(connector))]) }),
        AgentDefinition(
            id: "opencode",
            name: "OpenCode",
            // `mcp.servers.<name>`, with the command and its arguments in one array. JSON or JSONC.
            // https://opencode.ai/docs/mcp-servers and /docs/config (verified 2026-12-22)
            markers: [".config/opencode"],
            configFiles: [".config/opencode/opencode.json", ".config/opencode/opencode.jsonc"],
            format: .jsonc,
            section: ["mcp", "servers"],
            entry: { connector in
                .object([
                    .init("type", .string("local")),
                    .init("command", .array([.string(connector)])),
                ])
            }),
    ]
}
