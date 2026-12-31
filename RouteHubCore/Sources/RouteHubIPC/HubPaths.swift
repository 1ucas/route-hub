import Foundation

/// Stable connector arguments. Each selects a local entry point on the same hub.
/// Keep the filenames within the length of hub.sock, even with a long home path.
public enum ConnectorAgent: String, CaseIterable, Sendable {
    case claudeCode = "claude-code"
    case codex
    case opencode
    case hermes
    case cursor

    public init?(arguments: [String]) throws {
        if arguments.isEmpty { return nil }
        guard arguments.count == 2, arguments[0] == "--agent",
            let agent = Self(rawValue: arguments[1])
        else { throw ConnectorError.invalidArguments }
        self = agent
    }

    fileprivate var socketName: String {
        switch self {
        case .claudeCode: "cc.sock"
        case .codex: "cx.sock"
        case .opencode: "oc.sock"
        case .hermes: "hm.sock"
        case .cursor: "cu.sock"
        }
    }
}

/// Where RouteHub keeps its files. The home folder is injectable, so tests and development
/// runs never touch the user's real data or agent configs.
public struct HubPaths: Hashable, Sendable {
    /// Replaces the home folder for the app and the connector. For development and tests.
    public static let homeOverrideVariable = "ROUTEHUB_HOME"

    public let home: URL
    /// True when the home folder is not the user's real one.
    public let isOverridden: Bool

    public init(home: URL, isOverridden: Bool = true) {
        self.home = home
        self.isOverridden = isOverridden
    }

    public static func current(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> HubPaths {
        if let override = environment[homeOverrideVariable], !override.isEmpty {
            return HubPaths(home: URL(filePath: override, directoryHint: .isDirectory))
        }
        return HubPaths(home: FileManager.default.homeDirectoryForCurrentUser, isOverridden: false)
    }

    public var data: URL {
        home.appending(path: ".routehub", directoryHint: .isDirectory)
    }
    public var activity: URL { data.appending(path: "activity.sqlite", directoryHint: .notDirectory) }
    public var config: URL { data.appending(path: "config.json", directoryHint: .notDirectory) }
    public var socket: URL { data.appending(path: "hub.sock", directoryHint: .notDirectory) }
    public func socket(for agent: ConnectorAgent?) -> URL {
        guard let agent else { return socket }
        return data.appending(path: agent.socketName, directoryHint: .notDirectory)
    }

    public var lock: URL { data.appending(path: "hub.lock", directoryHint: .notDirectory) }
    public var backups: URL { data.appending(path: "backups", directoryHint: .isDirectory) }

    /// Creates the data folder, readable by the user only.
    public func createDataDirectory() throws {
        try FileManager.default.createDirectory(
            at: data, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // The folder may predate us with looser permissions.
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700], ofItemAtPath: data.path(percentEncoded: false))
    }
}
