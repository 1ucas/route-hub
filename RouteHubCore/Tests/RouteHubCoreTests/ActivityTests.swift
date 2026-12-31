import Foundation
import MCP
import Testing

@testable import RouteHubCore

@Suite("Usage and activity")
struct ActivityTests {
    @Test func outcomesAndClear() async throws {
        let test = try await TestHub()
        try await test.hub.add(Fixture.definition("local"))
        try await test.hub.setCacheLimit(.seconds(60), for: "calls", of: "local")
        let agent = try await test.connectAgent(as: .codex)
        _ = try await agent.call("local__calls", "private")
        _ = try await agent.call("local__calls", "private")
        _ = try await agent.call("local__calls", "fail")
        try await test.hub.setEnabled(false, for: "calls", of: "local")
        _ = try await agent.call("local__calls", "private")
        let events = await test.hub.status.activity
        #expect(events.map(\.outcome) == [.success, .cacheHit, .error, .blocked])
        #expect(events.map(\.cacheHit) == [false, true, false, false])
        #expect(events.allSatisfy { $0.agent == "Codex" && $0.mcp == "local" && $0.tool == "calls" })
        #expect(!String(describing: events).contains("private"))
        let summary = UsageSummary(events)
        #expect(summary.calls == 4 && summary.errors == 1 && summary.cacheHits == 1)
        #expect(summary.average > .zero && summary.agentTokens == nil && summary.mcpTokens == nil)
        await test.hub.clearActivity()
        #expect(await test.hub.status.activity.isEmpty)
        await test.hub.stop()
    }

    @Test func cachedReports() async throws {
        let test = try await TestHub()
        try await test.hub.add(Fixture.definition("local"))
        try await test.hub.setCacheLimit(.seconds(60), for: "calls", of: "local")
        let agent = try await test.connectAgent()
        for total in [10, 20] {
            _ = try await agent.client.callTool(
                name: "local__calls", arguments: ["value": "report-usage"],
                meta: ["usage": ["total_tokens": .int(total)]])
        }
        let summary = UsageSummary(await test.hub.status.activity)
        #expect(summary.cacheHits == 1)
        #expect(summary.agentTokens == 30 && summary.agentReports == 2)
        #expect(summary.mcpTokens == 35 && summary.mcpReports == 1)
        await test.hub.stop()
    }

    @Test func tokenReports() {
        #expect(ToolActivity.tokens(["usage": ["total_tokens": 42, "input_tokens": 20]]) == 42)
        #expect(ToolActivity.tokens(["usage": ["inputTokens": 12, "outputTokens": 5]]) == 17)
        #expect(ToolActivity.tokens(["usage": ["total_tokens": 0]]) == 0)
        #expect(ToolActivity.tokens(["usage": ["input_tokens": 12]]) == nil)
        #expect(ToolActivity.tokens(["usage": ["total_tokens": -1]]) == nil)
        #expect(ToolActivity.tokens(["usage": ["total_tokens": .int(Int.max)]]) == nil)
    }
}
