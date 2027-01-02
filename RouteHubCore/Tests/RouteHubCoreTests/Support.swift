import Darwin
import Foundation
import MCP
import Synchronization
import System
import Testing

@testable import RouteHubCore
@testable import RouteHubIPC

/// A folder that stands in for the home folder, removed when the test ends.
///
/// Short on purpose: the socket path has to fit in 103 bytes.
final class TemporaryHome: Sendable {
    let url: URL
    var paths: HubPaths { HubPaths(home: url) }

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appending(
                path: String(UInt32.random(in: .min ... .max), radix: 36), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }
}

enum Fixture {
    /// The fixture executable, built next to the test bundle.
    static let executable = Bundle(for: TemporaryHome.self).bundleURL.deletingLastPathComponent()
        .appending(path: "routehub-fixture").path(percentEncoded: false)

    static func definition(
        _ id: String, _ arguments: String..., environmentNames: [String] = []
    ) -> MCPDefinition {
        MCPDefinition(
            id: id,
            connection: .command(
                executable: executable, arguments: arguments, environmentNames: environmentNames))
    }

    /// The methods a fixture with `--log` has received, in all its runs.
    static func methods(in log: URL) throws -> [String] {
        guard FileManager.default.fileExists(atPath: log.path(percentEncoded: false)) else { return [] }
        return try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init)
    }
}

/// A hub in a temporary home, with memory instead of the Keychain and no browser.
struct TestHub {
    let home: TemporaryHome
    let hub: Hub
    var paths: HubPaths { home.paths }

    init(
        home: TemporaryHome? = nil, vault: CredentialVault = .memory(reason: "test"),
        measurementLimits: ActivityMeasurements.Limits = .init(),
        timing: HubTiming = .test, redirectURI: URL = Hub.redirectURI,
        openBrowser: @escaping @Sendable (URL) async -> Bool = { _ in
            Issue.record("The browser was opened")
            return false
        }
    ) async throws {
        self.home = try home ?? TemporaryHome()
        hub = Hub(
            paths: self.home.paths,
            environment: HubEnvironment(
                vault: vault, shellPath: ShellPath(shell: URL(filePath: "/bin/sh")), timing: timing,
                measurementLimits: measurementLimits, openBrowser: openBrowser, redirectURI: redirectURI,
                sessionConfiguration: { LoopbackHTTPS.sessionConfiguration }))
        await hub.start()
        try await #require(hub.status.state == .running)
    }

    func status(of id: String) async throws -> MCPStatus {
        try #require(await hub.status.mcps.first { $0.id == id })
    }

    /// Waits until the MCP is in `state`, or fails the test.
    @discardableResult
    func wait(
        for id: String, toBe state: MCPState, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> MCPStatus {
        do {
            return try await waitUntil("\(id) is \(state)", sourceLocation: sourceLocation) {
                await hub.status.mcps.first { $0.id == id && $0.state == state }
            }
        } catch {
            let status = try await status(of: id)
            Issue.record("\(status.state): \(status.problem ?? "-") \(status.errorOutput)")
            throw error
        }
    }

    /// Connects as an agent does: a client whose stdio is relayed by a connector.
    func connectAgent(_ name: String = "agent", as agent: ConnectorAgent? = nil) async throws -> Agent {
        try await Agent(name: name, paths: paths, agent: agent) {
            Issue.record("The connector tried to open the app")
        }
    }
}

extension HubTiming {
    static let test = HubTiming(
        remoteConnect: .seconds(5), localConnect: .seconds(5), listTools: .seconds(5),
        ping: .milliseconds(500), signIn: .seconds(10), firstRetry: .milliseconds(50),
        longestRetry: .milliseconds(200), networkSettle: .milliseconds(60), stable: .seconds(30), settle: .seconds(5))
}

/// An MCP client on the far side of a real connector, with pipes in place of its stdio.
final class Agent: Sendable {
    let client: Client
    let toolChanges = Counter()
    private let toConnector = Pipe()
    private let fromConnector = Pipe()

    init(name: String, paths: HubPaths, agent: ConnectorAgent? = nil, launchApp: @escaping @Sendable () throws -> Void) async throws {
        // As the connector's own process does.
        signal(SIGPIPE, SIG_IGN)
        let connector = Connector(socket: paths.socket(for: agent), timeout: .seconds(5), launchApp: launchApp)
        let (input, output) = (toConnector, fromConnector)
        // Never released: the client and the connector can still use the descriptors for a moment
        // after the test, and by then the numbers could belong to a socket of another test.
        _ = Unmanaged.passRetained(input)
        _ = Unmanaged.passRetained(output)
        Thread.detachNewThread {
            try? connector.run(
                input: input.fileHandleForReading.fileDescriptor,
                output: output.fileHandleForWriting.fileDescriptor)
            // As when the process ends.
            try? output.fileHandleForWriting.close()
        }
        client = Client(name: name, version: "1.0.0", configuration: [.connectTimeout(.seconds(10))])
        await client.addNotificationHandler(for: ToolListChangedNotification.self) { [toolChanges] _ in
            toolChanges.increment()
        }
        try await client.connect(
            transport: StdioTransport(
                input: FileDescriptor(rawValue: fromConnector.fileHandleForReading.fileDescriptor),
                output: FileDescriptor(rawValue: toConnector.fileHandleForWriting.fileDescriptor)))
    }

    func toolNames() async throws -> [String] { try await client.listTools().tools.map(\.name) }

    func call(_ tool: String, _ value: String = "") async throws -> (text: String, isError: Bool) {
        let result = try await client.callTool(name: tool, arguments: ["value": .string(value)])
        guard case .text(let text, _, _)? = result.content.first else { return ("", result.isError) }
        return (text, result.isError)
    }

    /// Closes stdin, as an agent does when it quits.
    func disconnect() async {
        await client.disconnect()
        try? toConnector.fileHandleForWriting.close()
    }
}

/// A port that stays free until the test uses it, also a second time.
///
/// Not one that macOS picks: it gives those out in order, so a connection of another test could
/// take the port in between.
func reservePort() throws -> UInt16 {
    while true {
        let port = UInt16(nextPort.add(1, ordering: .relaxed).newValue)
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        try #require(descriptor >= 0)
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let isFree = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
        if isFree { return port }
    }
}

/// Random, for test runs at the same time.
private let nextPort = Atomic(Int.random(in: 20_000..<40_000))

final class Counter: Sendable {
    private let storage = Atomic(0)
    var value: Int { storage.load(ordering: .relaxed) }
    func increment() { storage.add(1, ordering: .relaxed) }
}

/// Polls until `condition` returns a value. Fails the test after `timeout`.
@discardableResult
func waitUntil<T>(
    _ expectation: String, timeout: Duration = .seconds(10),
    sourceLocation: SourceLocation = #_sourceLocation, _ condition: () async throws -> T?
) async throws -> T {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if let value = try await condition() { return value }
        try await Task.sleep(for: .milliseconds(20))
    }
    Issue.record("Timed out waiting until \(expectation)", sourceLocation: sourceLocation)
    throw CancellationError()
}

func waitUntilTrue(
    _ expectation: String, timeout: Duration = .seconds(10),
    sourceLocation: SourceLocation = #_sourceLocation, _ condition: () async throws -> Bool
) async throws {
    try await waitUntil(expectation, timeout: timeout, sourceLocation: sourceLocation) {
        try await condition() ? true : nil
    }
}
