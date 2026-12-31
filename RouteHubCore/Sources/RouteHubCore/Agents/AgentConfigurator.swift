import Foundation

public enum AgentState: Hashable, Sendable {
    case notInstalled
    case off
    case on
    /// The entry starts something else, such as RouteHub at its previous path.
    case outdated
    /// The config cannot be read or edited, for the given reason.
    case unreadable(String)
}

public struct AgentStatus: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let state: AgentState
    public let configFile: URL
    public var direct: [DirectMCP] = []

    public func opened(_ connection: AgentConnection) -> Bool {
        connection.agentID == id
    }
}

/// An edit to an agent's config, to show before it is made.
public struct ConfigChange: Hashable, Sendable {
    public let file: URL
    /// Nil when the file does not exist yet.
    public let before: String?
    public let after: String
    public var diff: [DiffLine] { DiffLine.compare(before ?? "", after) }
}

public enum AgentConfigError: LocalizedError, Equatable {
    case invalid(file: String, line: Int)
    case unsupportedYAML(file: String, line: Int)
    case notText(file: String)
    case notAnObject(file: String, key: String)
    case keepsChanging(file: String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedYAML(let file, let line):
            "RouteHub can’t safely edit the YAML at line \(line) in \(file). Use a plain mapping for mcp_servers. Nothing was changed."
        case .invalid(let file, let line):
            "\(file) has a syntax error on line \(line). RouteHub did not change it. Fix it and try again."
        case .notText(let file): "\(file) is not a text file in UTF-8. RouteHub did not change it."
        case .notAnObject(let file, let key):
            "“\(key)” in \(file) does not have the expected format. RouteHub did not change it. Fix it and try again."
        case .keepsChanging(let file):
            "\(file) kept changing while RouteHub was editing it. Nothing was written. Try again."
        }
    }
}

/// Registers the connector in the configs of the agents, and touches nothing else in them.
public struct AgentConfigurator: Sendable {
    private let home: URL
    private let backups: URL
    /// The path that goes in the configs.
    let connector: String

    static let keptBackups = 10

    public init(home: URL, backups: URL, connector: URL) {
        self.home = home
        self.backups = backups
        self.connector = connector.path(percentEncoded: false)
    }

    // MARK: - Reading

    public func status(of agent: AgentDefinition) -> AgentStatus {
        let file = configFile(of: agent)
        guard agent.markers.contains(where: { exists(home.appending(path: $0)) }) else {
            return AgentStatus(id: agent.id, name: agent.name, state: .notInstalled, configFile: file)
        }
        do {
            return try inspect(agent, file: file)
        } catch {
            return AgentStatus(
                id: agent.id, name: agent.name, state: .unreadable(error.localizedDescription), configFile: file)
        }
    }

    private func inspect(_ agent: AgentDefinition, file: URL) throws -> AgentStatus {
        let document = try parse(try read(file) ?? "", agent, file)
        let entry = document.value(at: agent.entryPath)
        let state: AgentState = entry.map { isCurrent($0, for: agent) ? .on : .outdated } ?? .off
        var status = AgentStatus(id: agent.id, name: agent.name, state: state, configFile: file)
        if case .object(let fields) = document.value(at: agent.section) {
            status.direct = fields.filter { $0.key != AgentDefinition.entryName && !startsConnector($0.value) }.map {
                DirectMCP(id: $0.key, agentID: agent.id, agentName: agent.name, file: file, value: $0.value, connectorEntry: entry)
            }.sorted { $0.id < $1.id }
        }
        return status
    }

    /// Re-read after verification. Enable the connector and optionally remove the reviewed
    /// entry in one backed-up write, preserving unrelated edits made since review.
    public func finishMigration(_ item: DirectMCP, remove: Bool) throws {
        guard let agent = AgentDefinition.all.first(where: { $0.id == item.agentID }),
            configFile(of: agent) == item.file, let before = try read(item.file) else {
            throw DirectMCP.Problem("The agent config changed. Refresh and review it again.")
        }
        var document = try parse(before, agent, item.file)
        let path = agent.section + [item.id]
        let connectorEntry = document.value(at: agent.entryPath)
        guard document.value(at: path) == item.value, connectorEntry == item.connectorEntry else {
            throw DirectMCP.Problem("The agent entry changed. Refresh and review it again.")
        }
        if let connectorEntry {
            guard isCurrent(connectorEntry, for: agent) else {
                throw DirectMCP.Problem("Update the RouteHub connector in this agent first.")
            }
        } else {
            try turnOn(agent, over: nil, in: &document)
        }
        if remove {
            try document.remove(at: path)
            guard document.value(at: path) == nil else {
                throw DirectMCP.Problem("The config has repeated entries. Review it before migrating.")
            }
        }
        guard document.text != before else { return }
        try backUp(before, of: agent, item.file)
        guard try read(item.file) == before else {
            throw AgentConfigError.keepsChanging(file: item.file.lastPathComponent)
        }
        try write(ConfigChange(file: item.file, before: before, after: document.text))
    }

    /// Whether the entry starts this connector. Keys the user or the agent added do not matter,
    /// except one that turns the entry off.
    private func isCurrent(_ entry: ConfigValue, for agent: AgentDefinition) -> Bool {
        let expected = agent.entry(connector)
        return entry["command"] == expected["command"]
            && (expected["args"] == nil || entry["args"] == expected["args"])
            && !Self.offSwitches.contains { entry[$0.key] == $0.value }
    }

    /// How agents turn an entry off without removing it.
    private static let offSwitches: [ConfigValue.Member] = [
        .init("disabled", .literal("true")), .init("enabled", .literal("false")),
    ]

    /// Whether the entry starts a copy of the connector, here or at another path.
    private func startsConnector(_ entry: ConfigValue) -> Bool {
        let executable: ConfigValue? =
            if case .array(let words) = entry["command"] { words.first } else { entry["command"] }
        guard case .string(let path) = executable else { return false }
        return URL(filePath: path).lastPathComponent == URL(filePath: connector).lastPathComponent
    }

    /// The file with our entry, else the first that exists, else the one to create.
    private func configFile(of agent: AgentDefinition) -> URL {
        let files = agent.configFiles.map { home.appending(path: $0) }
        let existing = files.filter(exists)
        let ours = existing.first { file in
            guard let text = try? read(file), let document = try? parse(text, agent, file) else { return false }
            return document.value(at: agent.entryPath) != nil
        }
        return ours ?? existing.first ?? files[0]
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    private func read(_ file: URL) throws -> String? {
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw AgentConfigError.notText(file: file.lastPathComponent)
        }
        return text
    }

    private func parse(
        _ text: String, _ agent: AgentDefinition, _ file: URL
    ) throws -> any ConfigDocument {
        do {
            return try agent.format.document(text)
        } catch {
            throw Self.describe(error, file)
        }
    }

    private static func describe(_ error: ConfigDocumentError, _ file: URL) -> AgentConfigError {
        switch error {
        case .unsupportedYAML(let line): .unsupportedYAML(file: file.lastPathComponent, line: line)
        case .syntax(let line): .invalid(file: file.lastPathComponent, line: line)
        case .notAnObject(let path):
            .notAnObject(
                file: file.lastPathComponent, key: path.isEmpty ? "The top level" : path.joined(separator: "."))
        }
    }

    // MARK: - Changing

    /// What turning the agent on or off would change. Nil when there is nothing to do.
    public func change(_ agent: AgentDefinition, isOn: Bool) throws -> ConfigChange? {
        let file = configFile(of: agent)
        let before = try read(file)
        var document = try parse(before ?? "", agent, file)
        let entry = document.value(at: agent.entryPath)
        if isOn, let entry, isCurrent(entry, for: agent) { return nil }
        if !isOn, entry == nil { return nil }
        do {
            if isOn {
                try turnOn(agent, over: entry, in: &document)
            } else {
                while document.value(at: agent.entryPath) != nil { try document.remove(at: agent.entryPath) }
            }
        } catch {
            throw Self.describe(error, file)
        }
        return ConfigChange(file: file, before: before, after: document.text)
    }

    private func turnOn(
        _ agent: AgentDefinition, over entry: ConfigValue?, in document: inout any ConfigDocument
    ) throws(ConfigDocumentError) {
        let new = agent.entry(connector)
        guard let entry, let command = new["command"], startsConnector(entry) else {
            return try document.set(new, at: agent.entryPath)
        }
        // Update the executable and agent ID together. The rest stays: agents keep there what
        // the user allowed, such as the tools that run without asking.
        if entry["command"] != command {
            try document.replace(command, at: agent.entryPath + ["command"])
        }
        if let args = new["args"], entry["args"] != args {
            try document.set(args, at: agent.entryPath + ["args"])
        }
        for off in Self.offSwitches where entry[off.key] == off.value {
            try document.remove(at: agent.entryPath + [off.key])
        }
    }

    /// Turns the agent on or off.
    ///
    /// Reads the file again, instead of writing what the user saw in the diff: Claude Code
    /// rewrites its config all the time, and only our entry may differ from what is there now.
    public func apply(_ agent: AgentDefinition, isOn: Bool) throws {
        for _ in 0..<5 {
            guard let change = try change(agent, isOn: isOn) else { return }
            if let before = change.before { try backUp(before, of: agent, change.file) }
            // Right before the write. What is left is the time of one rename.
            guard try read(change.file) == change.before else { continue }
            try write(change)
            return
        }
        throw AgentConfigError.keepsChanging(file: configFile(of: agent).lastPathComponent)
    }

    private func write(_ change: ConfigChange) throws {
        // Dotfile managers link configs. Renaming over the link would cut it off.
        let target = change.file.resolvingSymlinksInPath()
        let attributes = try? FileManager.default.attributesOfItem(atPath: target.path(percentEncoded: false))
        let permissions = (attributes?[.posixPermissions] as? NSNumber)?.uint16Value ?? 0o600
        try AtomicFile.write(Data(change.after.utf8), to: target, permissions: permissions)
    }

    /// Keeps the last versions of the file. They can hold secrets of other tools, so only the
    /// user can read them.
    private func backUp(_ text: String, of agent: AgentDefinition, _ file: URL) throws {
        let folder = backups.appending(path: agent.id, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Sorts by time, also for two backups in the same second.
        let time = Date.now.formatted(
            .iso8601.year().month().day().dateSeparator(.omitted).time(includingFractionalSeconds: true)
                .timeSeparator(.omitted))
        try AtomicFile.write(
            Data(text.utf8), to: folder.appending(path: "\(time)-\(file.lastPathComponent)"),
            permissions: 0o600)

        let all = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        for old in all.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).dropLast(Self.keptBackups) {
            try? FileManager.default.removeItem(at: old)
        }
    }
}

extension String {
    fileprivate var isBlank: Bool { allSatisfy(\.isWhitespace) }
}
