import Foundation

/// One MCP the user configured. Holds no secret: header values and environment values live in
/// the ``CredentialVault``, and only their names are here.
public struct MCPDefinition: Hashable, Identifiable, Sendable {
    public enum Connection: Hashable, Sendable {
        /// A remote MCP the user signs in to in the browser. `clientID` is for servers that
        /// do not accept dynamic registration.
        case oauth(url: URL, clientID: String?)
        /// A remote MCP that takes an API key or other fixed headers.
        case headers(url: URL, names: [String])
        /// A local MCP, started as a child process and spoken to over stdio.
        case command(executable: String, arguments: [String], environmentNames: [String])
    }

    public let id: String
    public var isEnabled: Bool
    public var connection: Connection
    /// For how long the answers of a tool are kept, by the name the MCP gave it. The others are
    /// not cached.
    public var cacheLimits: [String: Duration]
    /// Stable agent IDs excluded from this connection. A missing list keeps previous behavior.
    public var disabledAgents: Set<String>
    /// Tool exclusions apply to all agents, independent of access to the MCP.
    public var disabledTools: Set<String>

    /// Unrecognized manual clients keep the global settings.
    public func isEnabled(for agentID: String?) -> Bool {
        guard let agentID else { return isEnabled }
        return isEnabled && !disabledAgents.contains(agentID)
    }

    public init(
        id: String, isEnabled: Bool = true, connection: Connection, cacheLimits: [String: Duration] = [:],
        disabledTools: Set<String> = [], disabledAgents: Set<String> = []
    ) {
        self.id = id
        self.isEnabled = isEnabled
        self.connection = connection
        self.cacheLimits = cacheLimits
        self.disabledTools = disabledTools
        self.disabledAgents = disabledAgents
    }

    /// The names of the values this definition needs from the vault.
    public var secretNames: [String] {
        switch connection {
        case .oauth: []
        case .headers(_, let names): names
        case .command(_, _, let names): names
        }
    }

    /// Checks everything the hub relies on, also for a config edited by hand.
    public func validate() throws {
        try Self.validate(id: id)
        for (tool, limit) in cacheLimits where limit < .seconds(1) || limit > Self.maximumCacheLimit {
            throw DefinitionError.invalidCacheLimit(tool)
        }
        switch connection {
        case .oauth(let url, _):
            try Self.validate(url: url)
        case .headers(let url, let names):
            try Self.validate(url: url)
            for name in names where !Self.isHeaderName(name) {
                throw DefinitionError.invalidHeaderName(name)
            }
            if let name = Self.firstDuplicate(in: names.map { $0.lowercased() }) {
                throw DefinitionError.duplicateName(name)
            }
        case .command(let executable, _, let names):
            if executable.trimmingCharacters(in: .whitespaces).isEmpty {
                throw DefinitionError.missingCommand
            }
            for name in names where !Self.isEnvironmentName(name) {
                throw DefinitionError.invalidEnvironmentName(name)
            }
            if let name = Self.firstDuplicate(in: names) { throw DefinitionError.duplicateName(name) }
        }
    }

    /// Longer than this, an answer says little about now.
    public static let maximumCacheLimit = Duration.seconds(24 * 60 * 60)

    /// The id prefixes every tool name, and agents limit the length of the whole name.
    public static let maximumIDLength = 32

    /// Lowercase letters, digits and single hyphens. So an id never contains `__`, the
    /// separator between it and the tool name.
    public static func validate(id: String) throws {
        guard !id.isEmpty, id.count <= maximumIDLength,
            id.wholeMatch(of: /[a-z0-9]+(-[a-z0-9]+)*/) != nil
        else { throw DefinitionError.invalidID(id) }
    }

    /// Credentials go to this URL, so clear text is accepted on this Mac only.
    public static func validate(url: URL) throws {
        let host = url.host(percentEncoded: false)?.lowercased() ?? ""
        let isLoopback = ["localhost", "127.0.0.1", "::1"].contains(host)
        switch url.scheme?.lowercased() {
        case "https" where !host.isEmpty: break
        case "http" where isLoopback: break
        default: throw DefinitionError.invalidURL
        }
        guard url.user() == nil, url.password() == nil else {
            throw DefinitionError.credentialsInURL
        }
    }

    private static func isHeaderName(_ name: String) -> Bool {
        name.wholeMatch(of: /[A-Za-z0-9!#$%&'*+.^_`|~\-]+/) != nil
    }

    private static func isEnvironmentName(_ name: String) -> Bool {
        name.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*/) != nil
    }

    private static func firstDuplicate(in names: [String]) -> String? {
        var seen: Set<String> = []
        return names.first { !seen.insert($0).inserted }
    }
}

public enum DefinitionError: LocalizedError, Equatable {
    case invalidID(String)
    case duplicateID(String)
    case invalidURL
    case credentialsInURL
    case invalidHeaderName(String)
    case invalidEnvironmentName(String)
    case duplicateName(String)
    case missingCommand
    case invalidCacheLimit(String)

    public var errorDescription: String? {
        switch self {
        case .invalidID:
            "Use lowercase letters, numbers and single hyphens for the name, up to \(MCPDefinition.maximumIDLength) characters."
        case .duplicateID(let id): "There is already an MCP named “\(id)”."
        case .invalidURL: "Enter an https URL. Plain http works only for localhost."
        case .credentialsInURL: "Remove the user name and password from the URL. Use a header instead."
        case .invalidHeaderName(let name): "“\(name)” is not a valid header name."
        case .invalidEnvironmentName(let name): "“\(name)” is not a valid environment variable name."
        case .duplicateName(let name): "“\(name)” appears more than once."
        case .missingCommand: "Enter the command that starts this MCP."
        case .invalidCacheLimit(let tool):
            "The answers of “\(tool)” can be cached for 1 second to 1 day."
        }
    }
}

// MARK: - JSON

extension MCPDefinition.Connection: Codable {
    private enum CodingKeys: String, CodingKey {
        case type, url, clientID = "clientId", headerNames, command, args, environmentNames
    }

    private enum Kind: String, Codable {
        case oauth, headers, command
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .type) {
        case .oauth:
            self = .oauth(
                url: try container.decode(URL.self, forKey: .url),
                clientID: try container.decodeIfPresent(String.self, forKey: .clientID))
        case .headers:
            self = .headers(
                url: try container.decode(URL.self, forKey: .url),
                names: try container.decodeIfPresent([String].self, forKey: .headerNames) ?? [])
        case .command:
            self = .command(
                executable: try container.decode(String.self, forKey: .command),
                arguments: try container.decodeIfPresent([String].self, forKey: .args) ?? [],
                environmentNames: try container.decodeIfPresent([String].self, forKey: .environmentNames)
                    ?? [])
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .oauth(let url, let clientID):
            try container.encode(Kind.oauth, forKey: .type)
            try container.encode(url, forKey: .url)
            try container.encodeIfPresent(clientID, forKey: .clientID)
        case .headers(let url, let names):
            try container.encode(Kind.headers, forKey: .type)
            try container.encode(url, forKey: .url)
            try container.encode(names, forKey: .headerNames)
        case .command(let executable, let arguments, let names):
            try container.encode(Kind.command, forKey: .type)
            try container.encode(executable, forKey: .command)
            try container.encode(arguments, forKey: .args)
            try container.encode(names, forKey: .environmentNames)
        }
    }
}
