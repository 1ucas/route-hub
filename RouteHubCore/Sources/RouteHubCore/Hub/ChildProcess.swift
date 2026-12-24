import Darwin
import Foundation
import Synchronization
import System

/// A child process with piped stdio, in a process group of its own.
final class ChildProcess: Sendable {
    private let process: Process
    private let inputPipe = Pipe()
    private let outputPipe = Pipe()
    private let exit = Mutex<Exit>(.running([]))

    private enum Exit {
        case running([CheckedContinuation<Void, Never>])
        case exited
    }

    /// What the process writes to stderr, until it closes it. For one reader.
    let errorOutput: AsyncStream<String>
    /// What the process writes to stdout, when captured. For one reader.
    let output: AsyncStream<String>

    /// Starts the process.
    ///
    /// - Parameter capturesOutput: Whether stdout goes to ``output``. When false, the caller
    ///   reads ``standardOutput``.
    init(
        executable: URL, arguments: [String], environment: [String: String],
        capturesOutput: Bool = false
    ) throws {
        process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.standardInput = inputPipe
        process.standardOutput = outputPipe
        let errorPipe = Pipe()
        process.standardError = errorPipe

        errorOutput = Self.text(from: errorPipe)
        output = capturesOutput ? Self.text(from: outputPipe) : AsyncStream { $0.finish() }
        process.terminationHandler = { [weak self] _ in self?.didExit() }
        do {
            try process.run()
        } catch {
            errorPipe.fileHandleForReading.readabilityHandler = nil
            outputPipe.fileHandleForReading.readabilityHandler = nil
            throw error
        }
    }

    /// Where to write what the process reads from stdin.
    var standardInput: FileDescriptor {
        FileDescriptor(rawValue: inputPipe.fileHandleForWriting.fileDescriptor)
    }

    /// Where to read what the process writes to stdout.
    var standardOutput: FileDescriptor {
        FileDescriptor(rawValue: outputPipe.fileHandleForReading.fileDescriptor)
    }

    var identifier: Int32 { process.processIdentifier }
    /// The exit status, once the process has ended.
    var exitStatus: Int32? { process.isRunning ? nil : process.terminationStatus }

    func waitUntilExit() async {
        await withCheckedContinuation { continuation in
            let hasExited = exit.withLock { state in
                guard case .running(let waiters) = state else { return true }
                state = .running(waiters + [continuation])
                return false
            }
            if hasExited { continuation.resume() }
        }
    }

    private func didExit() {
        let waiters = exit.withLock { state in
            guard case .running(let waiters) = state else {
                return [CheckedContinuation<Void, Never>]()
            }
            state = .exited
            return waiters
        }
        for waiter in waiters { waiter.resume() }
    }

    /// Ends the process as the MCP specification asks: closes stdin, then SIGTERM, then SIGKILL.
    ///
    /// Signals go to the whole group, because `npx` and `uvx` start the real server as a child.
    func terminate(grace: Duration = .seconds(1)) async {
        try? inputPipe.fileHandleForWriting.close()
        if await !exits(within: grace) {
            signalGroup(SIGTERM)
            _ = await exits(within: grace)
        }
        // Also when the process is gone: one that it started may live on in the group.
        signalGroup(SIGKILL)
    }

    /// Ends the process group at once.
    func kill() { signalGroup(SIGKILL) }

    private func exits(within duration: Duration) async -> Bool {
        let deadline = ContinuousClock.now + duration
        while process.isRunning {
            guard ContinuousClock.now < deadline else { return false }
            // Not a cancellable sleep: this runs during cleanup, in tasks already cancelled.
            await withCheckedContinuation { continuation in
                DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(20)) {
                    continuation.resume()
                }
            }
        }
        return true
    }

    private func signalGroup(_ signal: Int32) {
        // Foundation starts each process as the leader of a new group, whose id is its pid.
        killpg(process.processIdentifier, signal)
    }

    private static func text(from pipe: Pipe) -> AsyncStream<String> {
        let (stream, continuation) = AsyncStream<String>.makeStream()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                continuation.finish()
            } else {
                continuation.yield(String(decoding: data, as: UTF8.self))
            }
        }
        return stream
    }
}
