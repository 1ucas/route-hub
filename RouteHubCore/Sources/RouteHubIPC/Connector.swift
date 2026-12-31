import Darwin
import Foundation
import Synchronization

/// The process an agent spawns: it copies bytes between its stdio and the hub's socket.
///
/// It does not interpret MCP. The MCP server for this agent lives in the app, on the other end
/// of the socket. Only bytes from the hub may reach stdout; messages for people go to stderr.
public struct Connector: Sendable {
    private let socket: URL
    private let timeout: Duration
    private let launchApp: @Sendable () throws -> Void

    public init(
        socket: URL, timeout: Duration = .seconds(20),
        launchApp: @escaping @Sendable () throws -> Void
    ) {
        self.socket = socket
        self.timeout = timeout
        self.launchApp = launchApp
    }

    /// Relays until either side closes. Blocks the calling thread.
    public func run(input: Int32 = STDIN_FILENO, output: Int32 = STDOUT_FILENO) throws {
        let hub = try connect()
        let inputEnded = Flag()

        // Not joined: when the hub closes first, this thread is still blocked reading stdin,
        // and ends with the process.
        Thread.detachNewThread {
            Self.copy(from: input, to: hub)
            inputEnded.set()
            // Half-close: the hub sees the end of the requests and can still answer.
            shutdown(hub, SHUT_WR)
        }
        Self.copy(from: hub, to: output)
        guard inputEnded.isSet else { throw ConnectorError.hubClosed }
    }

    /// Connects to the hub, opening the app when it is not running.
    private func connect() throws -> Int32 {
        do {
            return try UnixSocket.connect(to: socket)
        } catch let error as UnixSocketError {
            guard Self.meansNotRunning(error) else { throw error }
        }
        try launchApp()
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
            usleep(100_000)
            do {
                return try UnixSocket.connect(to: socket)
            } catch let error as UnixSocketError {
                guard Self.meansNotRunning(error) else { throw error }
            }
        }
        throw ConnectorError.timedOut
    }

    private static func meansNotRunning(_ error: UnixSocketError) -> Bool {
        guard case .system(_, let code) = error else { return false }
        return code == ENOENT || code == ECONNREFUSED
    }

    private static func copy(from source: Int32, to destination: Int32) {
        withUnsafeTemporaryAllocation(byteCount: 64 * 1024, alignment: 1) { buffer in
            while true {
                let count = read(source, buffer.baseAddress, buffer.count)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return }
                var written = 0
                while written < count {
                    let result = write(destination, buffer.baseAddress! + written, count - written)
                    if result < 0, errno == EINTR { continue }
                    guard result > 0 else { return }
                    written += result
                }
            }
        }
    }
}

/// A flag shared between the two relay threads.
private final class Flag: Sendable {
    private let value = Atomic(false)
    var isSet: Bool { value.load(ordering: .acquiring) }
    func set() { value.store(true, ordering: .releasing) }
}

public enum ConnectorError: LocalizedError, Equatable {
    case invalidArguments
    case notInsideApp
    case launchFailed(status: Int32)
    case timedOut
    case hubClosed

    public var errorDescription: String? {
        switch self {
        case .invalidArguments:
            "Expected no arguments or --agent followed by claude-code, codex, opencode, hermes or cursor."
        case .notInsideApp:
            "The connector must run from inside RouteHub.app. Reconnect this agent in RouteHub."
        case .launchFailed(let status):
            "Could not open RouteHub.app (open exited with status \(status))."
        case .timedOut:
            "RouteHub.app did not start in time. Open it and try again."
        case .hubClosed:
            "RouteHub closed the connection. Open the app and reconnect."
        }
    }
}

extension Connector {
    /// The argument that tells the app it was opened for an agent, not by a person.
    public static let backgroundArgument = "--background"

    /// Opens the app that contains `executable`, without showing it or taking the focus.
    public static func openContainingApp(of executable: URL, paths: HubPaths) throws {
        guard let app = containingApp(of: executable) else { throw ConnectorError.notInsideApp }
        var arguments = ["-g", "-j"]
        if paths.isOverridden {
            // A development run: open does not pass the environment, and the installed app
            // may be running with the real home.
            let home = paths.home.path(percentEncoded: false)
            arguments += ["-n", "--env", "\(HubPaths.homeOverrideVariable)=\(home)"]
        }
        arguments += [app.path(percentEncoded: false), "--args", backgroundArgument]

        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/open")
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        // Stdout belongs to MCP.
        process.standardOutput = FileHandle.standardError
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw ConnectorError.launchFailed(status: process.terminationStatus)
        }
    }

    static func containingApp(of executable: URL) -> URL? {
        var url = executable.resolvingSymlinksInPath()
        while url.path(percentEncoded: false) != "/" {
            if url.pathExtension == "app" { return url }
            url.deleteLastPathComponent()
        }
        return nil
    }
}
