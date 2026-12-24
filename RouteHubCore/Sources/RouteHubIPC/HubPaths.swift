import Foundation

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
    public var config: URL { data.appending(path: "config.json", directoryHint: .notDirectory) }
    public var socket: URL { data.appending(path: "hub.sock", directoryHint: .notDirectory) }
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
