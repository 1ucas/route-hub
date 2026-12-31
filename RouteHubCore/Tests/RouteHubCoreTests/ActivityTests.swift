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
                outcome: .success, requestTokens: index, responseTokens: nil)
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
        #expect(summary.average > .zero)
        #expect(summary.measuredRequests == 4 && summary.measuredResponses == 4)
        #expect(events.allSatisfy { ($0.requestTokens ?? 0) > 0 && ($0.responseTokens ?? 0) > 0 })
        try await test.hub.clearActivity()
        #expect(await test.hub.status.activity.isEmpty)
        await test.hub.stop()
    }

    @Test func countCacheHitsAndIgnoreReportedUsage() async throws {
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
        #expect(summary.requestTokens == 30 && summary.measuredRequests == 2)
        #expect(summary.responseTokens == 24 && summary.measuredResponses == 2)
        await test.hub.stop()
    }

    @Test func previousHistoryHasNoLocalMeasurements() throws {
        let event = ToolActivity(
            agent: "Codex", mcp: "local", tool: "echo", duration: .milliseconds(4),
            outcome: .success, requestTokens: 7, responseTokens: 9)
        let json = String(decoding: try JSONEncoder().encode(event), as: UTF8.self)
            .replacingOccurrences(of: "requestTokens", with: "agentTokens")
            .replacingOccurrences(of: "responseTokens", with: "mcpTokens")
        let old = try JSONDecoder().decode(ToolActivity.self, from: Data(json.utf8))
        #expect(old.id == event.id && old.completedAt == event.completedAt)
        #expect(old.requestTokens == nil && old.responseTokens == nil)
        let summary = UsageSummary([old, event])
        #expect(summary.calls == 2 && summary.requestTokens == 7 && summary.responseTokens == 9)
        #expect(summary.measuredRequests == 1 && summary.measuredResponses == 1)
    }

    @Test func localPayloads() async {
        let counts = await TrafficTokens.measure(
            name: "local__echo", arguments: ["value": "olá 👋"], result: .text("olá 👋"), error: nil)
        #expect(counts.request == 16 && counts.response == 15)
        let structured = await TrafficTokens.measure(
            name: "local__echo", arguments: nil, result: .init(structuredContent: ["x": 42]), error: nil)
        #expect(structured.response == 11)
        let failure = await TrafficTokens.measure(
            name: "local__echo", arguments: nil, result: .failure("failed"), error: nil)
        #expect(failure.response == 17)
        let cancelled = await TrafficTokens.measure(name: "local__echo", arguments: nil, result: nil, error: nil)
        #expect(cancelled.request != nil && cancelled.response == nil)
    }

    // Expected counts from tiktoken's cl100k_base encode_ordinary.
    @Test func tokenizerReferenceCases() throws {
        let tokenizer = try #require(CL100K.shared)
        for (text, expected) in [
            ("", 0), ("hello world", 2), ("hello, world!", 4),
            ("I’m here! we're I'll they've CAN'T", 12),
            ("你好，世界！ 👋🏽 café 🦊 e\u{301}", 18), ("お誕生日おめでとう", 9),
            ("antidisestablishmentarianism", 6), ("2 + 2 = 4", 7), ("<|endoftext|>", 7),
            ("  \n\t\r\n  1234567890\n", 9), (String(repeating: "🌍", count: 150), 450),
            (String(repeating: "a", count: 10_000), 1_250),
            (String(repeating: "abcde", count: 2_000), 4_000),
        ] {
            #expect(tokenizer.count(text) == expected)
        }
    }
}
