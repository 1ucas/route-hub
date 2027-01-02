import Darwin
import Foundation
import MCP
import Testing

@testable import RouteHubCore
@testable import RouteHubIPC

@Suite("Hub with local MCPs")
struct HubTests {
    @Test("A tool call goes through the connector, the socket and the hub to the MCP and back")
    func endToEnd() async throws {
        let test = try await TestHub()
        try await test.hub.add(Fixture.definition("local"))
        let agent = try await test.connectAgent("Claude Code")

        #expect(try await agent.toolNames().first == "local__echo")
        let answer = try await agent.call("local__echo", "olá 👋")
        #expect(answer.text == "olá 👋")
        #expect(!answer.isError)

        let status = await test.hub.status
        #expect(status.agents.map(\.name) == ["Claude Code"])
        #expect(status.callCount == 1)

        await agent.disconnect()
        try await waitUntilTrue("the agent is gone") { await test.hub.status.agents.isEmpty }
        await test.hub.stop()
    }

    @Test("Two agents share one process of each MCP")
    func sharing() async throws {
        let test = try await TestHub()
        try await test.hub.add(Fixture.definition("one"))
        try await test.hub.add(Fixture.definition("two"))
        let first = try await test.connectAgent("first")
        let second = try await test.connectAgent("second")

        let pids = try await [
            first.call("one__pid").text, second.call("one__pid").text,
            first.call("two__pid").text, second.call("two__pid").text,
        ]
        #expect(pids[0] == pids[1])
        #expect(pids[2] == pids[3])
        #expect(pids[0] != pids[2])
        #expect(await test.hub.status.agents.count == 2)

        // Calls of both agents at the same time, each answered with its own value.
        try await withThrowingTaskGroup { group in
            for index in 0..<40 {
                group.addTask {
                    let agent = index.isMultiple(of: 2) ? first : second
                    let answer = try await agent.call("one__echo", "\(index)")
                    #expect(answer.text == "\(index)")
                }
            }
            try await group.waitForAll()
        }
        await test.hub.stop()
    }

    @Test("An MCP that fails or hangs neither hides nor delays the others")
    func isolation() async throws {
        var timing = HubTiming.test
        timing.localConnect = .seconds(60)
        timing.settle = .milliseconds(500)
        let test = try await TestHub(timing: timing)
        try await test.hub.add(Fixture.definition("broken", "--exit", "7"))
        try await test.hub.add(Fixture.definition("stuck", "--hang"))
        try await test.hub.add(Fixture.definition("good"))
        try await test.wait(for: "good", toBe: .connected)

        let agent = try await test.connectAgent()
        let started = ContinuousClock.now
        let names = try await agent.toolNames()
        #expect(names.allSatisfy { $0.hasPrefix("good__") })
        #expect(try await agent.call("good__echo", "hi").text == "hi")
        #expect(ContinuousClock.now - started < .seconds(2))

        // stderr arrives independently. During a retry the previous problem is still visible.
        let broken = try await waitUntil("broken has failed and reported its error") {
            await test.hub.status.mcps.first {
                $0.id == "broken" && $0.state == .failed && !$0.errorOutput.isEmpty
            }
        }
        #expect(broken.problem?.contains("status 7") == true)
        #expect(broken.errorOutput.contains("fixture: cannot start"))
        #expect(try await test.status(of: "stuck").state == .connecting)
        await test.hub.stop()
    }

    @Test("A new tool reaches connected agents")
    func listChanged() async throws {
        let test = try await TestHub()
        try await test.hub.add(Fixture.definition("local"))
        let agent = try await test.connectAgent()
        #expect(try await agent.toolNames().contains("local__extra") == false)

        let before = agent.toolChanges.value
        _ = try await agent.call("local__add_tool", "extra")
        try await waitUntilTrue("the agent is notified") { agent.toolChanges.value > before }
        #expect(try await agent.toolNames().contains("local__extra"))

        // Turning an MCP off is a change too.
        let beforeOff = agent.toolChanges.value
        try await test.hub.setEnabled(false, for: "local")
        try await waitUntilTrue("the agent is notified") { agent.toolChanges.value > beforeOff }
        #expect(try await agent.toolNames().isEmpty)
        await test.hub.stop()
    }

    @Test("A tool that appears during the first listing is not missed")
    func earlyChange() async throws {
        let test = try await TestHub()
        try await test.hub.add(Fixture.definition("local", "--changes-early"))
        try await waitUntilTrue("the tool is listed") {
            try await test.status(of: "local").tools.contains { $0.name == "early" }
        }
        await test.hub.stop()
    }

    @Test("Turned off and on quickly, an MCP ends as it was last set", arguments: [true, false])
    func quickToggle(last: Bool) async throws {
        let test = try await TestHub()
        try await test.hub.add(Fixture.definition("local"))
        try await test.wait(for: "local", toBe: .connected)
        try await withThrowingTaskGroup { group in
            for index in 0..<7 {
                let isOn = index.isMultiple(of: 2) == last
                group.addTask { try await test.hub.setEnabled(isOn, for: "local") }
                try await Task.sleep(for: .milliseconds(5))
            }
            try await group.waitForAll()
        }
        try await test.wait(for: "local", toBe: last ? .connected : .off)
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await test.status(of: "local").state == (last ? .connected : .off))
        await test.hub.stop()
    }

    @Test("Every page of tools is listed")
    func pages() async throws {
        let test = try await TestHub()
        try await test.hub.add(Fixture.definition("local", "--paged"))
        let status = try await test.wait(for: "local", toBe: .connected)
        #expect(status.tools.map(\.name) == ["echo", "environment", "slow", "pid", "add_tool", "quit", "calls"])
        await test.hub.stop()
    }

    @Test("The app knows which tools only read, and which can destroy")
    func hints() async throws {
        let test = try await TestHub()
        try await test.hub.add(Fixture.definition("local"))
        let tools = try await test.wait(for: "local", toBe: .connected).tools
        #expect(tools.filter(\.isReadOnly).map(\.name) == ["echo", "calls"])
        #expect(tools.filter(\.isDestructive).map(\.name) == ["quit"])
        await test.hub.stop()
    }

    @Test("An MCP that quits is started again, and the lost call is not repeated")
    func reconnect() async throws {
        let test = try await TestHub()
        try await test.hub.add(Fixture.definition("local"))
        let agent = try await test.connectAgent()
        let pid = try await agent.call("local__pid").text

        let lost = try await agent.call("local__quit")
        #expect(lost.isError)
        #expect(lost.text.contains("not repeated"))

        try await waitUntilTrue("a new process answers") {
            let answer = try await agent.call("local__pid")
            return !answer.isError && answer.text != pid
        }
        await test.hub.stop()
    }

    @Test("An MCP that insists on initialize as the first message works")
    func initializeFirst() async throws {
        let test = try await TestHub()
        try await test.hub.add(Fixture.definition("old", "--initialize-first"))
        let status = try await test.wait(for: "old", toBe: .connected)
        #expect(status.tools.map(\.name) == ["old_tool"])
        await test.hub.stop()
    }

    @Test("An MCP that answers discovery with a failed tool call works, and is not asked again")
    func misreadDiscovery() async throws {
        let test = try await TestHub()
        let log = test.home.url.appending(path: "log")
        try await test.hub.add(
            Fixture.definition("old", "--misreads-discovery", "--log", log.path(percentEncoded: false)))
        let status = try await test.wait(for: "old", toBe: .connected)
        #expect(status.tools.map(\.name) == ["old_tool"])
        let connecting = ["initialize", "notifications/initialized", "tools/list"]
        #expect(try Fixture.methods(in: log) == ["server/discover"] + connecting)

        // The tool quits, so the hub starts the MCP again.
        let agent = try await test.connectAgent()
        #expect(try await agent.call("old__old_tool").isError)
        try await waitUntilTrue("the MCP is connected again") {
            try Fixture.methods(in: log).filter { $0 == "tools/list" }.count == 2
        }
        try await test.wait(for: "old", toBe: .connected)
        #expect(
            try Fixture.methods(in: log).filter { $0 != "tools/call" && $0 != "ping" }
                == ["server/discover"] + connecting + connecting)
        await test.hub.stop()
    }

    @Test(
        "Only discovery is a reason for the older handshake, and it is not kept when it fails",
        arguments: ["--refuses-discovery", "--misreads-discovery"])
    func unreadableTools(discovery: String) async throws {
        let test = try await TestHub()
        let log = test.home.url.appending(path: "log")
        try await test.hub.add(
            Fixture.definition(
                "old", discovery, "--unreadable-tools", "--log", log.path(percentEncoded: false)))
        let negotiation = try await waitUntil("the MCP was tried twice") {
            let methods = try Fixture.methods(in: log)
                .filter { ["server/discover", "initialize"].contains($0) }
            return methods.count >= 4 ? methods : nil
        }
        #expect(
            negotiation.prefix(4) == ["server/discover", "initialize", "server/discover", "initialize"])
        try await waitUntilTrue("the problem is shown") {
            try await test.status(of: "old").problem?.contains("ListTools") == true
        }
        await test.hub.stop()
    }

    @Test("Secret environment values reach the process, and neither the config nor the status")
    func environment() async throws {
        let test = try await TestHub()
        try await test.hub.add(
            Fixture.definition("local", environmentNames: ["API_TOKEN"]),
            secrets: ["API_TOKEN": "s3cret-value"])
        let agent = try await test.connectAgent()
        #expect(try await agent.call("local__environment", "API_TOKEN").text == "s3cret-value")
        #expect(try await agent.call("local__environment", "PATH").text.contains("/usr/bin"))

        let config = try String(contentsOf: test.paths.config, encoding: .utf8)
        #expect(config.contains("API_TOKEN"))
        #expect(!config.contains("s3cret-value"))
        #expect(!String(describing: await test.hub.status).contains("s3cret-value"))
        await test.hub.stop()
    }

    @Test("A command that does not exist says so")
    func missingCommand() async throws {
        let test = try await TestHub()
        try await test.hub.add(
            MCPDefinition(
                id: "missing",
                connection: .command(executable: "no-such-command", arguments: [], environmentNames: [])))
        let status = try await test.wait(for: "missing", toBe: .failed)
        #expect(status.problem?.contains("no-such-command") == true)
        await test.hub.stop()
    }

    @Test("Removing an MCP and stopping the hub end the processes")
    func processesEnd() async throws {
        let test = try await TestHub()
        try await test.hub.add(Fixture.definition("one"))
        try await test.hub.add(Fixture.definition("two"))
        let agent = try await test.connectAgent()
        let one = try #require(pid_t(try await agent.call("one__pid").text))
        let two = try #require(pid_t(try await agent.call("two__pid").text))

        try await test.hub.remove("one")
        #expect(kill(one, 0) != 0)
        #expect(kill(two, 0) == 0)
        await test.hub.stop()
        #expect(kill(two, 0) != 0)
    }

    @Test("The config survives a restart")
    func restart() async throws {
        let home = try TemporaryHome()
        let first = try await TestHub(home: home)
        try await first.hub.add(Fixture.definition("on"))
        try await first.hub.add(Fixture.definition("off"))
        try await first.hub.setEnabled(false, for: "off")
        await first.hub.stop()

        let second = try await TestHub(home: home)
        try await second.wait(for: "on", toBe: .connected)
        #expect(try await second.status(of: "off").state == .off)
        await second.hub.stop()
    }

    @Test("A call to an unknown tool is refused")
    func unknownTool() async throws {
        let test = try await TestHub()
        let agent = try await test.connectAgent()
        await #expect(throws: MCPError.self) { try await agent.call("nothing__here") }
        await #expect(throws: MCPError.self) { try await agent.call("noprefix") }
        await test.hub.stop()
    }

    @Test("Cancelling a call leaves the connection working")
    func cancellation() async throws {
        let test = try await TestHub()
        try await test.hub.add(Fixture.definition("local"))
        let agent = try await test.connectAgent()
        let call = Task { try await agent.call("local__slow", "30") }
        try await waitUntilTrue("the call has started") { await test.hub.status.callCount == 1 }
        call.cancel()
        await #expect(throws: CancellationError.self) { try await call.value }
        #expect(try await agent.call("local__echo", "still here").text == "still here")
        #expect(try await test.status(of: "local").state == .connected)
        await test.hub.stop()
    }
}
