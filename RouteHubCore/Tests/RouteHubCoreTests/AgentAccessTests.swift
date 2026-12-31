import Foundation
import RouteHubIPC
import Testing

@testable import RouteHubCore

@Suite("MCP access by agent")
struct AgentAccessTests {
    @Test("Only the affected sessions lose discovery and calls, including cached calls",
        arguments: AgentDefinition.all)
    func routing(agent: AgentDefinition) async throws {
        let test = try await TestHub()
        try await test.hub.add(Fixture.definition("work"))
        try await test.hub.add(Fixture.definition("personal"))
        try await test.hub.setCacheLimit(.seconds(300), for: "calls", of: "work")
        try await test.wait(for: "work", toBe: .connected)
        try await test.wait(for: "personal", toBe: .connected)

        // Even misleading or identical clientInfo names cannot override the connector.
        let first = try await test.connectAgent("Codex", as: agent.agent)
        let second = try await test.connectAgent("OpenCode", as: agent.agent)
        var others: [Agent] = []
        for candidate in AgentDefinition.all where candidate.id != agent.id {
            others.append(try await test.connectAgent("Codex", as: candidate.agent))
        }
        let peers = others
        let all = try await first.toolNames()
        let pid = try await first.call("work__pid").text
        for other in peers { #expect(try await other.call("work__pid").text == pid) }
        let answer = try await first.call("work__calls").text
        let before = [first, second].map { $0.toolChanges.value }
        let peerCounts = peers.map { $0.toolChanges.value }

        try await test.hub.setEnabled(false, for: agent, of: "work")
        try await waitUntilTrue("both sessions see the change") {
            first.toolChanges.value > before[0] && second.toolChanges.value > before[1]
        }
        let later = try await test.connectAgent(as: agent.agent)
        for blocked in [first, second, later] {
            #expect(try await blocked.toolNames() == all.filter { $0.hasPrefix("personal__") })
            #expect(try await blocked.call("work__calls").isError)
            #expect(try await blocked.call("work__echo", "secret").isError)
            #expect(try await blocked.call("personal__echo", "ok").text == "ok")
        }
        #expect(try await test.status(of: "work").callCount == peers.count + 2)
        #expect(try await test.status(of: "work").cacheHitCount == 0)
        for allowed in peers {
            #expect(try await allowed.toolNames() == all)
            #expect(try await allowed.call("work__calls").text == answer)
        }
        #expect(peers.map { $0.toolChanges.value } == peerCounts)
        #expect(try await test.status(of: "work").cacheHitCount == peers.count)

        let changes = first.toolChanges.value
        try await test.hub.setEnabled(false, for: "echo", of: "work")
        try await waitUntilTrue("agents with access see the tool change") {
            zip(peers, peerCounts).allSatisfy { $0.toolChanges.value > $1 }
        }
        for other in peers { #expect(try await other.call("work__echo").isError) }
        #expect(first.toolChanges.value == changes)
        try await test.hub.setEnabled(true, for: agent, of: "work")
        try await waitUntilTrue("access is restored") { first.toolChanges.value > changes }
        #expect(try await first.toolNames() == all.filter { $0 != "work__echo" })
        #expect(try await first.call("work__echo").isError)
        #expect(try await first.call("work__calls").text == answer)
        #expect(try await first.call("work__pid").text == pid)
        await test.hub.stop()
    }

    @Test("Agent exclusions survive editing, the master switch and restarting")
    func persistence() async throws {
        let test = try await TestHub()
        try await test.hub.add(Fixture.definition("work"))
        for agent in AgentDefinition.all {
            try await test.hub.setEnabled(false, for: agent, of: "work")
        }
        try await test.hub.setEnabled(false, for: "echo", of: "work")
        try await test.hub.setCacheLimit(.seconds(60), for: "echo", of: "work")
        var definition = try await test.status(of: "work").definition
        definition.connection = Fixture.definition("work", "--paged").connection
        try await test.hub.update(definition)
        try await test.hub.setEnabled(false, for: "work")
        try await test.hub.setEnabled(true, for: "work")
        await test.hub.stop()

        let restarted = try await TestHub(home: test.home)
        let status = try await restarted.wait(for: "work", toBe: .connected)
        #expect(status.definition == definition)
        for name in ["codex-mcp-client", "Claude Code", "OpenCode", "codex_cli", "Hermes Agent", "hermes",
                     "Cursor", "cursor-ide", "cursor-agent", "cursor-mcp-client"] {
            let legacy = try await restarted.connectAgent(name)
            #expect(try await legacy.toolNames().isEmpty)
            #expect(try await legacy.call("work__pid").isError)
        }
        let manual = try await restarted.connectAgent("my-codex-helper")
        #expect(try await manual.toolNames().contains("work__pid"))
        #expect(try await manual.call("work__echo").isError)
        await restarted.hub.stop()
    }

    @Test("A hidden MCP cannot delay startup or calls for the excluded agent")
    func startup() async throws {
        let test = try await TestHub()
        let codex = try #require(AgentDefinition.all.first { $0.id == "codex" })
        try await test.hub.add(Fixture.definition("stuck", "--hang"))
        try await test.hub.setEnabled(false, for: codex, of: "stuck")
        let agent = try await test.connectAgent(as: .codex)
        let start = ContinuousClock.now
        #expect(try await agent.toolNames().isEmpty)
        #expect(try await agent.call("stuck__echo").isError)
        #expect(ContinuousClock.now - start < .seconds(2))
        #expect(try await test.status(of: "stuck").callCount == 0)
        await test.hub.stop()
    }

    @Test("Unknown or malformed connector IDs cannot silently become manual entries")
    func arguments() throws {
        #expect(try ConnectorAgent(arguments: []) == nil)
        for agent in AgentDefinition.all {
            #expect(try ConnectorAgent(arguments: ["--agent", agent.id]) == agent.agent)
        }
        for args in [["--agent"], ["--agent", "unknown"], ["--agent", "codex", "opencode"]] {
            #expect(throws: ConnectorError.invalidArguments) { try ConnectorAgent(arguments: args) }
        }
    }
}
