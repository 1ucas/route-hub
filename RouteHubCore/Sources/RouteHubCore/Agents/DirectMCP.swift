import Foundation

/// One user-scoped agent entry, captured at review time. Values stay in memory.
public struct DirectMCP: Hashable, Identifiable, Sendable {
    public let id: String
    public let agentID: String
    public let agentName: String
    let file: URL
    let value: ConfigValue
    let connectorEntry: ConfigValue?

    public var enablesAgent: Bool { connectorEntry == nil }

    public struct Problem: LocalizedError {
        public let message: String
        public init(_ message: String) { self.message = message }
        public var errorDescription: String? { message }
    }

    /// Reject settings we cannot carry over, especially tool filters and environment references.
    public func settings() throws -> (connection: MCPDefinition.Connection, secrets: [String: String]) {
        let unsupported = Problem("This entry uses settings RouteHub cannot migrate automatically.")
        guard case .object(let fields) = value,
            Set(fields.map(\.key)).count == fields.count
        else { throw unsupported }
        func literal(_ value: ConfigValue?) throws -> String {
            guard case .string(let text) = value,
                !["${", "{env:", "{file:"].contains(where: text.contains)
            else { throw unsupported }
            return text
        }
        func words(_ value: ConfigValue?) throws -> [String] {
            guard case .array(let items) = value else { throw unsupported }
            return try items.map { try literal($0) }
        }
        func secrets(_ key: String) throws -> [String: String] {
            guard let field = value[key] else { return [:] }
            guard case .object(let members) = field else { throw unsupported }
            var values: [String: String] = [:]
            for member in members {
                guard values[member.key] == nil else { throw unsupported }
                values[member.key] = try literal(member.value)
            }
            return values
        }
        var allowed: Set<String> = ["type", "enabled", "disabled"]
        guard value["enabled"].map({ $0 == .literal("true") }) ?? true,
            value["disabled"].map({ $0 == .literal("false") }) ?? true
        else {
            throw Problem("This entry is disabled in the agent.")
        }
        let connection: MCPDefinition.Connection
        let values: [String: String]
        if let address = value["url"] {
            let urlText = try literal(address)
            guard let url = URL(string: urlText) else { throw DefinitionError.invalidURL }
            let header = agentID == "codex" ? "http_headers" : "headers"
            allowed.formUnion(["url", header])
            guard
                value["type"].map({
                    [.string("http"), .string("remote"), .string("streamable-http")].contains($0)
                }) ?? true
            else { throw unsupported }
            values = try secrets(header)
            connection =
                values.isEmpty
                ? .oauth(url: url, clientID: nil) : .headers(url: url, names: values.keys.sorted())
        } else {
            let env = agentID == "opencode" ? "environment" : "env"
            allowed.formUnion(["command", env])
            guard value["type"].map({ [.string("stdio"), .string("local")].contains($0) }) ?? true else {
                throw unsupported
            }
            let command: [String]
            if agentID == "opencode" {
                command = try words(value["command"])
            } else {
                allowed.insert("args")
                command =
                    try [literal(value["command"])] + (value["args"] == nil ? [] : words(value["args"]))
            }
            guard let executable = command.first else { throw DefinitionError.missingCommand }
            values = try secrets(env)
            connection = .command(
                executable: executable, arguments: Array(command.dropFirst()),
                environmentNames: values.keys.sorted())
        }
        guard fields.allSatisfy({ allowed.contains($0.key) }) else { throw unsupported }
        try MCPDefinition(id: "import", connection: connection).validate()
        return (connection, values)
    }
}

extension MCPDefinition.Connection {
    /// Candidate discovery only. Account, credentials and tool restrictions can still differ.
    public func sharesTarget(with other: Self) -> Bool {
        switch (self, other) {
        case (.command(let a, let args, _), .command(let b, let otherArgs, _)):
            a == b && args == otherArgs
        case (.headers(let a, _), .headers(let b, _)), (.oauth(let a, _), .oauth(let b, _)),
            (.headers(let a, _), .oauth(let b, _)), (.oauth(let a, _), .headers(let b, _)):
            a == b
        default: false
        }
    }
}
