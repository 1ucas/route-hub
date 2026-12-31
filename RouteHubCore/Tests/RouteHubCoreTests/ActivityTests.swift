import Foundation
import MCP
import Testing

@testable import RouteHubCore

@Suite("Usage and activity")
struct ActivityTests {
    @Test func independentLimitsSurviveReload() throws {
        let home = try TemporaryHome()
        try home.paths.createDataDirectory()
        let url = home.paths.activity
        var history = ActivityHistory(url: url)
        let names = ["one", "two", "three", "four"]
        func event(_ mcp: String, _ index: Int) -> ToolActivity {
            ToolActivity(
                agent: "Codex", mcp: mcp, tool: "lookup", duration: .milliseconds(index),
                outcome: .success, agentTokens: index, mcpTokens: nil)
        }
        for index in 0..<1_000 {
            for name in names { history.append(event(name, index)) }
        }
        #expect(history.events.count == 4_000)
        let extra = event("three", 1_000)
        var expected = history.events
        expected.remove(at: 2)
        expected.append(extra)
        history.append(extra)
        #expect(history.problem == nil)
        #expect(history.events == expected)
        history = ActivityHistory(url: url)
        #expect(history.problem == nil)
        #expect(history.events == expected)
        try history.clear()
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(ActivityHistory(url: url).events.isEmpty)
    }

    @Test func persistenceAndClearAcrossHubStarts() async throws {
        let test = try await TestHub()
        try await test.hub.add(Fixture.definition("local"))
        let agent = try await test.connectAgent(as: .codex)
        _ = try await agent.call("local__echo", "private-payload")
        let events = await test.hub.status.activity
        #expect(events.count == 1)
        await test.hub.stop()
        let file = test.paths.activity
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
        #expect(try Data(contentsOf: file).range(of: Data("private-payload".utf8)) == nil)

        let restarted = try await TestHub(home: test.home)
        #expect(await restarted.hub.status.activity == events)
        try await restarted.hub.clearActivity()
        #expect(await restarted.hub.status.activity.isEmpty)
        await restarted.hub.stop()

        let cleared = try await TestHub(home: test.home)
        #expect(await cleared.hub.status.activity.isEmpty)
        let next = try await cleared.connectAgent()
        _ = try await next.call("local__calls")
        await cleared.hub.stop()
        #expect(ActivityHistory(url: file).events.map(\.tool) == ["calls"])
    }

    @Test func damagedHistoryDoesNotBlockCalls() async throws {
        let home = try TemporaryHome()
        try home.paths.createDataDirectory()
        let original = Data("invalid database".utf8)
        try original.write(to: home.paths.activity)
        let test = try await TestHub(home: home)
        #expect(await test.hub.status.activityProblem != nil)
        try await test.hub.add(Fixture.definition("local"))
        let agent = try await test.connectAgent()
        #expect(try await agent.call("local__calls").text == "1")
        #expect(try Data(contentsOf: home.paths.activity) == original)
        try await test.hub.clearActivity()
        #expect(await test.hub.status.activityProblem == nil)
        #expect(try await agent.call("local__calls").text == "2")
        await test.hub.stop()
        #expect(ActivityHistory(url: home.paths.activity).events.count == 1)
    }

    @Test func compactTokenCounts() {
        #expect(UsageSummary.compactTokens(nil) == "—")
        #expect(UsageSummary.compactTokens(0) == "0")
        #expect(UsageSummary.compactTokens(800) == "800")
        #expect(UsageSummary.compactTokens(999) == "999")
        #expect(UsageSummary.compactTokens(1_000) == "1.0K")
        #expect(UsageSummary.compactTokens(20_002) == "20.0K")
        #expect(UsageSummary.compactTokens(999_950) == "1.0M")
        #expect(UsageSummary.compactTokens(1_200_333) == "1.2M")
        #expect(UsageSummary.compactTokens(4_210_999_000) == "4.2B")
    }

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
        try await test.hub.clearActivity()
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
