import Darwin
import Foundation
import Synchronization
import Testing

@testable import RouteHubCore
@testable import RouteHubIPC

@Suite("Processes, socket and connector")
struct ProcessTests {
    // MARK: Connector

    @Test("With the app closed, the connector opens it and waits")
    func opensApp() async throws {
        let home = try TemporaryHome()
        let hub = Hub(
            paths: home.paths,
            environment: HubEnvironment(vault: .memory(reason: "test"), openBrowser: { _ in false }))
        let launches = Counter()
        let agent = try await Agent(name: "agent", paths: home.paths) {
            launches.increment()
            Task {
                try? await Task.sleep(for: .milliseconds(300))
                await hub.start()
            }
        }
        #expect(try await agent.toolNames().isEmpty)
        #expect(launches.value == 1)
        await hub.stop()
    }

    @Test("The connector gives up when the app does not start")
    func timeout() throws {
        let home = try TemporaryHome()
        let connector = Connector(socket: home.paths.socket, timeout: .milliseconds(300)) {}
        #expect(throws: ConnectorError.timedOut) { try connector.run() }
    }

    @Test("When the app quits, the connector says so")
    func hubQuits() async throws {
        let test = try await TestHub()
        let (input, output) = (Pipe(), Pipe())
        let connector = Connector(socket: test.paths.socket) {}
        async let result = Task.detached {
            Result {
                try connector.run(
                    input: input.fileHandleForReading.fileDescriptor,
                    output: output.fileHandleForWriting.fileDescriptor)
            }
        }.value
        try await waitUntilTrue("the connector is connected") { await test.hub.status.agents.count == 1 }
        await test.hub.stop()
        let outcome = await result
        #expect(throws: ConnectorError.hubClosed) { try outcome.get() }
        try input.fileHandleForWriting.close()
    }

    @Test("The app that contains the connector is found through links")
    func containingApp() throws {
        let home = try TemporaryHome()
        let app = home.url.appending(path: "My App.app")
        let executable = app.appending(path: "Contents/MacOS/routehub-connector")
        try FileManager.default.createDirectory(
            at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: executable)
        let link = home.url.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: executable)
        #expect(Connector.containingApp(of: link)?.lastPathComponent == "My App.app")
        #expect(Connector.containingApp(of: URL(filePath: "/usr/bin/true")) == nil)
    }

    // MARK: Socket

    @Test("A second copy of the app does not take the socket, and a crashed one does not keep it")
    func oneHub() async throws {
        let home = try TemporaryHome()
        try home.paths.createDataDirectory()
        // As a crash leaves it.
        try Data().write(to: home.paths.socket)

        let first = try await TestHub(home: home)
        let second = Hub(
            paths: home.paths,
            environment: HubEnvironment(vault: .memory(reason: "test"), openBrowser: { _ in false }))
        await second.start()
        #expect(await second.status.state == .failed(UnixSocketError.alreadyRunning.localizedDescription))
        await second.stop()

        let agent = try await first.connectAgent()
        #expect(try await agent.toolNames().isEmpty)
        let attributes = try FileManager.default.attributesOfItem(
            atPath: home.paths.socket.path(percentEncoded: false))
        #expect(attributes[.posixPermissions] as? Int == 0o600)
        await first.hub.stop()
    }

    @Test("A path that does not fit in a socket address is an error")
    func longPath() {
        let url = URL(filePath: "/tmp/" + String(repeating: "x", count: 100))
        #expect(UnixSocket.maximumPathLength == 103)
        #expect(throws: UnixSocketError.pathTooLong(path: url.path(), limit: 103)) {
            try UnixSocket.connect(to: url)
        }
    }

    // MARK: Child processes

    @Test("Ending a process also ends the ones it started, also when they ignore SIGTERM")
    func processGroup() async throws {
        let process = try ChildProcess(
            executable: URL(filePath: "/bin/sh"),
            arguments: ["-c", "trap '' TERM; (trap '' TERM; sleep 60) & echo $!; sleep 60"],
            environment: [:], capturesOutput: true)
        let output = await process.output.first { _ in true }
        let child = try #require(output.flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) })
        #expect(kill(child, 0) == 0)
        await process.terminate(grace: .milliseconds(100))
        try await waitUntilTrue("both have ended") {
            kill(child, 0) != 0 && kill(process.identifier, 0) != 0
        }
    }

    @Test("The PATH comes from the startup files of the shell, whatever else they print")
    func shellPath() async throws {
        let home = try TemporaryHome()
        // Stands in for the user's shell: startup files that print, then the command.
        let shell = home.url.appending(path: "shell")
        try Data(
            """
            #!/bin/sh
            echo "Welcome! PATH=/not/this"
            export PATH="/custom/bin:/usr/bin"
            while [ "$1" != "-c" ]; do shift; done
            exec /bin/sh -c "$2"
            """.utf8
        ).write(to: shell)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: shell.path(percentEncoded: false))
        #expect(await ShellPath(shell: shell).value() == "/custom/bin:/usr/bin")
    }

    @Test("A shell that hangs or does not exist leaves a usable PATH")
    func shellPathFallback() async throws {
        let home = try TemporaryHome()
        let shell = home.url.appending(path: "shell")
        try Data("#!/bin/sh\nsleep 60\n".utf8).write(to: shell)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: shell.path(percentEncoded: false))
        #expect(await ShellPath(shell: shell, timeout: .milliseconds(200)).value() == ShellPath.fallback)
        #expect(await ShellPath(shell: URL(filePath: "/no/shell")).value() == ShellPath.fallback)
    }

    @Test("Commands are found by name, by path, and not when they cannot run")
    func locate() throws {
        #expect(ShellPath.locate("sh", in: "/nope:/bin")?.path() == "/bin/sh")
        #expect(ShellPath.locate("/bin/sh", in: "")?.path() == "/bin/sh")
        #expect(ShellPath.locate("sh", in: "/nope") == nil)
        #expect(ShellPath.locate("/etc/hosts", in: "") == nil)
        #expect(ShellPath.locate("/bin", in: "") == nil)
    }
}
