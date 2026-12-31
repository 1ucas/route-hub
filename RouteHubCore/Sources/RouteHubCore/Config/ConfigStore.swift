import Foundation

/// Reads and writes `config.json`, the list of configured MCPs.
struct ConfigStore: Sendable {
    let url: URL

    private struct File: Codable {
        struct Entry: Codable {
            var enabled: Bool
            var connection: MCPDefinition.Connection
            /// Left out when no tool is cached.
            var cacheSeconds: [String: Double]?
            /// Left out when every tool is on.
            var disabledTools: [String]?
            var disabledAgents: [String]?
        }
        var version = 1
        var mcps: [String: Entry]
    }

    /// The configured MCPs by id. A missing file is an empty config. An invalid one throws,
    /// and stays as it is until the user fixes it.
    func load() throws -> [String: MCPDefinition] {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return [:]
        }
        do {
            let file = try JSONDecoder().decode(File.self, from: data)
            guard file.version == 1 else { throw ConfigError.unsupportedVersion(file.version) }
            var definitions: [String: MCPDefinition] = [:]
            for (id, entry) in file.mcps {
                let limits = entry.cacheSeconds ?? [:]
                let maximum = MCPDefinition.maximumCacheLimit.components.seconds
                for (tool, seconds) in limits
                where seconds != seconds.rounded() || !(1...Double(maximum)).contains(seconds) {
                    throw ConfigError.invalid(
                        reason: "mcps.\(id).cacheSeconds.\(tool) has to be a whole number from 1 to \(maximum)")
                }
                let definition = MCPDefinition(
                    id: id, isEnabled: entry.enabled, connection: entry.connection,
                    cacheLimits: limits.mapValues { .seconds(Int64($0)) },
                    disabledTools: Set(entry.disabledTools ?? []),
                    disabledAgents: Set(entry.disabledAgents ?? []))
                try definition.validate()
                definitions[id] = definition
            }
            return definitions
        } catch let error as ConfigError {
            throw error
        } catch {
            throw ConfigError.invalid(reason: Self.describe(error))
        }
    }

    func save(_ definitions: [String: MCPDefinition]) throws {
        let file = File(
            mcps: definitions.mapValues {
                File.Entry(
                    enabled: $0.isEnabled, connection: $0.connection,
                    cacheSeconds: $0.cacheLimits.isEmpty
                        ? nil : $0.cacheLimits.mapValues { Double($0.components.seconds) },
                    disabledTools: $0.disabledTools.isEmpty ? nil : $0.disabledTools.sorted(),
                    disabledAgents: $0.disabledAgents.isEmpty ? nil : $0.disabledAgents.sorted())
            })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            try AtomicFile.write(encoder.encode(file), to: url, permissions: 0o600)
        } catch let error as POSIXError {
            throw ConfigError.notSaved(reason: String(cString: strerror(error.code.rawValue)))
        }
    }

    private static func describe(_ error: any Error) -> String {
        switch error {
        case DecodingError.keyNotFound(let key, let context):
            "“\(key.stringValue)” is missing in \(path(context.codingPath))"
        case DecodingError.typeMismatch(_, let context), DecodingError.valueNotFound(_, let context):
            "\(path(context.codingPath)) has the wrong type"
        case DecodingError.dataCorrupted(let context):
            "\(path(context.codingPath)) is not valid"
        default:
            error.localizedDescription
        }
    }

    private static func path(_ keys: [any CodingKey]) -> String {
        keys.isEmpty ? "the top level" : keys.map(\.stringValue).joined(separator: ".")
    }
}

public enum ConfigError: LocalizedError, Equatable {
    case invalid(reason: String)
    case unsupportedVersion(Int)
    case notSaved(reason: String)

    public var errorDescription: String? {
        switch self {
        case .invalid(let reason): "config.json can’t be read: \(reason)"
        case .unsupportedVersion(let version):
            "config.json was written by a newer RouteHub (version \(version))."
        case .notSaved(let reason): "config.json can’t be saved: \(reason)"
        }
    }
}
