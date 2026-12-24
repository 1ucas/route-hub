import Foundation
import Testing

@testable import RouteHubCore

/// The fixture's `calls` answers with the number of calls that reached it, so it shows whether a
/// refused call did.
@Suite("Tool switches")
struct ToolSwitchTests {
    private static let minute = Duration.seconds(60)

    private func hub() async throws -> TestHub {
        let test = try await TestHub()
        try await test.hub.add(Fixture.definition("local"))
        try await test.wait(for: "local", toBe: .connected)
        return test
    }

    @Test("A tool that is off is not listed, open sessions are told, and the MCP stays connected")
    func listing() async throws {
        let test = try await hub()
        try await test.hub.add(Fixture.definition("other"))
        try await test.wait(for: "other", toBe: .connected)
        let agent = try await test.connectAgent()
        let all = try await agent.toolNames()
        #expect(all.contains("local__echo"))
        let pid = try await agent.call("local__pid").text

        let beforeOff = agent.toolChanges.value
        try await test.hub.setEnabled(false, for: "echo", of: "local")
        try await waitUntilTrue("the agent is notified") { agent.toolChanges.value > beforeOff }
        // The tool of the same name in the other MCP stays.
        #expect(try await agent.toolNames() == all.filter { $0 != "local__echo" })
        #expect(try await test.connectAgent("later").toolNames() == all.filter { $0 != "local__echo" })
        // The app still shows it, and counts what agents get.
        let status = try await test.status(of: "local")
        #expect(status.tools.contains { $0.name == "echo" })
        #expect(status.enabledTools.map(\.name) == status.tools.map(\.name).filter { $0 != "echo" })

        let beforeOn = agent.toolChanges.value
        try await test.hub.setEnabled(true, for: "echo", of: "local")
        try await waitUntilTrue("the agent is notified") { agent.toolChanges.value > beforeOn }
        #expect(try await agent.toolNames() == all)
        #expect(try await agent.call("local__echo", "hi").text == "hi")
        #expect(try await agent.call("local__pid").text == pid)
        await test.hub.stop()
    }

    @Test("A call to a tool that is off is refused, and does not reach the MCP")
    func refusal() async throws {
        let test = try await hub()
        let agent = try await test.connectAgent()
        try await test.hub.setEnabled(false, for: "echo", of: "local")
        let refused = try await agent.call("local__echo", "hi")
        #expect(refused.isError)
        #expect(refused.text.contains("The user turned off the tool “echo”"))
        #expect(try await agent.call("local__calls").text == "1")
        #expect(try await test.status(of: "local").callCount == 1)
        await test.hub.stop()
    }

    @Test("Turning a tool off forgets its answers and keeps its time limit, and a refused call clears nothing")
    func cache() async throws {
        let test = try await hub()
        for tool in ["calls", "echo"] { try await test.hub.setCacheLimit(Self.minute, for: tool, of: "local") }
        let agent = try await test.connectAgent()
        #expect(try await agent.call("local__calls").text == "1")
        #expect(try await agent.call("local__echo", "a").text == "a")

        // Not marked read-only, so a call that reached the MCP would clear the answers.
        try await test.hub.setEnabled(false, for: "pid", of: "local")
        #expect(try await agent.call("local__pid").isError)
        #expect(try await test.status(of: "local").cachedAnswers.map(\.tool) == ["calls", "echo"])

        try await test.hub.setEnabled(false, for: "calls", of: "local")
        var status = try await test.status(of: "local")
        #expect(status.cachedAnswers.map(\.tool) == ["echo"])
        #expect(status.definition.cacheLimits == ["calls": Self.minute, "echo": Self.minute])
        let hits = status.cacheHitCount
        #expect(try await agent.call("local__calls").isError)
        status = try await test.status(of: "local")
        #expect(status.cacheHitCount == hits)
        #expect(status.cachedAnswers.map(\.tool) == ["echo"])

        // The two calls from before and this one.
        try await test.hub.setEnabled(true, for: "calls", of: "local")
        #expect(try await agent.call("local__calls").text == "3")
        #expect(try await agent.call("local__calls").text == "3")
        await test.hub.stop()
    }

    @Test("A tool that the MCP adds later is on")
    func addedLater() async throws {
        let test = try await hub()
        let agent = try await test.connectAgent()
        for tool in try await test.status(of: "local").tools where tool.name != "add_tool" {
            try await test.hub.setEnabled(false, for: tool.name, of: "local")
        }
        #expect(try await agent.toolNames() == ["local__add_tool"])
        _ = try await agent.call("local__add_tool", "extra")
        try await waitUntilTrue("the new tool is listed") {
            try await agent.toolNames() == ["local__add_tool", "local__extra"]
        }
        await test.hub.stop()
    }

    @Test("The choice survives an edit of the MCP, turning the MCP off and on, and a restart")
    func persistence() async throws {
        let home = try TemporaryHome()
        let first = try await TestHub(home: home)
        try await first.hub.add(Fixture.definition("local"))
        try await first.hub.setEnabled(false, for: "echo", of: "local")

        var definition = try await first.status(of: "local").definition
        definition.connection = Fixture.definition("local", "--paged").connection
        try await first.hub.update(definition)
        try await first.wait(for: "local", toBe: .connected)
        #expect(try await first.status(of: "local").definition.disabledTools == ["echo"])

        let agent = try await first.connectAgent()
        try await first.hub.setEnabled(false, for: "local")
        #expect(try await agent.toolNames().isEmpty)
        try await first.hub.setEnabled(true, for: "local")
        try await first.wait(for: "local", toBe: .connected)
        #expect(try await agent.toolNames().first == "local__environment")
        await first.hub.stop()

        let second = try await TestHub(home: home)
        try await second.wait(for: "local", toBe: .connected)
        #expect(try await second.connectAgent().toolNames().first == "local__environment")
        #expect(try await second.status(of: "local").definition.disabledTools == ["echo"])
        await second.hub.stop()
    }
}
