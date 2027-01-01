import Foundation
import MCP
import SQLite3
import Testing

@testable import RouteHubCore

@Suite("Usage and activity")
struct ActivityTests {
    @Test @HubActor func activityReaderDoesNotDisablePersistence() async throws {
        let home = try TemporaryHome()
        try home.paths.createDataDirectory()
        let url = home.paths.activity
        let event = ToolActivity(agent: "Codex", mcp: "local", tool: "echo", duration: .milliseconds(1),
                                 outcome: .success, requestTokens: 2, responseTokens: 3)
        let first = ActivityHistory(url: url)
        first.append(event)
        await first.finish()

        let history = ActivityHistory(url: url)
        var reader: OpaquePointer?
        try #require(sqlite3_open_v2(url.path, &reader, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        defer { sqlite3_close(reader) }
        try #require(sqlite3_exec(reader, "BEGIN; SELECT * FROM calls;", nil, nil, nil) == SQLITE_OK)
        let next = ToolActivity(agent: "Codex", mcp: "local", tool: "next", duration: .milliseconds(1),
                                outcome: .success, requestTokens: 4, responseTokens: 5)
        history.append(next)
        try await Task.sleep(for: .milliseconds(200))
        try #require(sqlite3_exec(reader, "COMMIT", nil, nil, nil) == SQLITE_OK)
        await history.finish()
        #expect(history.problem == nil)
        #expect(ActivityHistory(url: url).events == [event, next])
    }

    @Test @HubActor func admissionIsBoundedAndCacheFollowersShareWork() async throws {
        let payload = TrafficTokens(name: "one__echo", arguments: nil, result: .text("ok"), error: nil)
        var completed: [UUID] = []
        let queue = ActivityMeasurements(
            limits: .init(workers: 1, calls: 3, bytes: payload.size * 2)
        ) { ids, _ in completed += ids }
        let first = TokenTicket()
        let second = TokenTicket()
        let ids = (0..<5).map { _ in UUID() }
        // The actor cannot run a completion until we yield. One job is running,
        // another is queued, and the first limit reached here is the byte budget.
        queue.submit(ids[0], ticket: first) { payload }
        queue.submit(ids[1], ticket: second) { payload }
        queue.submit(ids[2], ticket: TokenTicket()) { payload }
        #expect(queue.pending == 2 && queue.bytes == 2 * payload.size)
        queue.submit(ids[3], ticket: first) { Issue.record("duplicate payload"); return payload }
        queue.submit(ids[4], ticket: first) { Issue.record("over capacity"); return payload }
        #expect(queue.pending == 3 && queue.bytes == 2 * payload.size)
        let deadline = ContinuousClock.now + .seconds(5)
        while queue.pending > 0 && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(completed == [ids[0], ids[3], ids[1]])
        #expect(queue.pending == 0 && queue.bytes == 0)
        #expect(first.counts?.response == second.counts?.response)
        #expect(first.counts?.response != nil)
    }

    @Test @HubActor func releaseWaitingCapacityAndKeepSharedResults() {
        let data = TrafficTokens(name: "one__echo", arguments: nil, result: .text("ok"), error: nil)
        let second = TokenTicket()
        let queue = ActivityMeasurements(limits: .init(workers: 1, calls: 3)) { _, _ in }
        queue.submit(UUID(), ticket: TokenTicket()) { data }
        let firstID = UUID(), secondID = UUID()
        queue.submit(firstID, ticket: second) { data }
        queue.submit(secondID, ticket: second) { data }
        queue.forget(firstID)
        #expect(second.pending == [secondID])
        #expect(queue.pending == 2 && queue.bytes == 2 * data.size)
        queue.forget(secondID)
        #expect(queue.pending == 1 && queue.bytes == data.size && queue.uncompressedBytes == data.size)
        queue.submit(UUID(), ticket: second) { data }
        #expect(queue.pending == 2)
    }

    @Test @HubActor func compressionPreservesCountsAndBoundsRawWork() {
        let payload = TrafficTokens(name: "one__echo", arguments: nil,
                                    result: .text(String(repeating: "hello world ", count: 6_000)), error: nil)
        var compressed = payload
        compressed.compressResponse()
        #expect(compressed.size < payload.size)
        #expect(compressed.uncompressedSize == payload.size)
        #expect(compressed.measure().response == payload.measure().response)
        let limits = ActivityMeasurements.Limits(workers: 1, bytes: payload.size * 2, uncompressedBytes: payload.size * 2)
        let queue = ActivityMeasurements(limits: limits) { _, _ in }
        for _ in 0..<3 { queue.submit(UUID(), ticket: TokenTicket()) { payload } }
        #expect(queue.pending == 2)
        #expect(queue.bytes == payload.size + compressed.size)
        #expect(queue.uncompressedBytes == 2 * payload.size)
        let tiny = ActivityMeasurements(limits: .init(single: 4)) { _, _ in }
        tiny.submit(UUID(), ticket: TokenTicket()) { payload }
        #expect(tiny.pending == 0 && tiny.bytes == 0)
    }

    @Test func saturatedAnalyticsStillReturnsAndPersistsCalls() async throws {
        let test = try await TestHub(measurementLimits: .init(bytes: 1))
        try await test.hub.add(Fixture.definition("local"))
        let agent = try await test.connectAgent()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for n in 0..<40 {
                group.addTask {
                    let answer = try await agent.call("local__echo", String(n))
                    #expect(answer.text == String(n))
                }
            }
            try await group.waitForAll()
        }
        await test.hub.stop()
        let rows = await ActivityHistory(url: test.paths.activity).events
        #expect(rows.count == 40)
        #expect(rows.allSatisfy { $0.outcome == .success && $0.requestTokens == nil && $0.responseTokens == nil })
    }

    @Test @HubActor func clearWhileBusyAndSaveNewCalls() async throws {
        let home = try TemporaryHome()
        try home.paths.createDataDirectory()
        let url = home.paths.activity
        let history = ActivityHistory(url: url, limits: .init(workers: 1))
        func enqueue(_ tool: String) {
            let event = ToolActivity(
                agent: "Codex", mcp: "local", tool: tool, duration: .seconds(1),
                outcome: .success, requestTokens: nil, responseTokens: nil)
            history.append(event)
            history.measurements.submit(event.id, ticket: TokenTicket()) {
                TrafficTokens(name: tool, arguments: nil, result: .text("ok"), error: nil)
            }
        }
        enqueue("running")
        enqueue("waiting")
        try history.clear()
        #expect(history.measurements.pending == 1)
        enqueue("after")
        await history.finish()
        let restored = ActivityHistory(url: url)
        #expect(restored.events.map(\.tool) == ["after"])
        #expect(restored.events.first?.responseTokens != nil)
    }

    @Test @HubActor func lateCountsPreserveCompletionOrder() async throws {
        let home = try TemporaryHome()
        try home.paths.createDataDirectory()
        let url = home.paths.activity
        let history = ActivityHistory(url: url)
        let events = (0..<150).map { n in
            ToolActivity(agent: "Codex", mcp: "local", tool: String(n), duration: .seconds(1),
                         outcome: .success, requestTokens: nil, responseTokens: nil)
        }
        events.forEach(history.append)
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if ActivityHistory(url: url).events.count == events.count { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(ActivityHistory(url: url).events.count == events.count)
        for event in events.reversed() {
            history.measurements.submit(event.id, ticket: TokenTicket()) {
                TrafficTokens(name: event.tool, arguments: nil, result: .text("ok"), error: nil)
            }
        }
        await history.finish()
        let restored = ActivityHistory(url: url)
        #expect(restored.events.map(\.id) == events.map(\.id))
        #expect(restored.events.allSatisfy { $0.requestTokens != nil && $0.responseTokens != nil })
    }

    @Test @HubActor func independentLimitsSurviveReload() async throws {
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
        await history.finish()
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
        try await waitUntilTrue("token counts arrive") { await test.hub.status.activity.allSatisfy { $0.responseTokens != nil } }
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
        #expect(await ActivityHistory(url: file).events.map(\.tool) == ["calls"])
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
        #expect(await ActivityHistory(url: home.paths.activity).events.count == 1)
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
        try await waitUntilTrue("token counts arrive") { await test.hub.status.activity.allSatisfy { $0.responseTokens != nil } }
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
        try await waitUntilTrue("cached counts arrive") { await test.hub.status.activity.allSatisfy { $0.responseTokens != nil } }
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
        let counts = TrafficTokens(
            name: "local__echo", arguments: ["value": "olá 👋"], result: .text("olá 👋"), error: nil).measure()
        #expect(counts.request == 16 && counts.response == 15)
        let structured = TrafficTokens(
            name: "local__echo", arguments: nil, result: .init(structuredContent: ["x": 42]), error: nil).measure()
        #expect(structured.response == 11)
        let failure = TrafficTokens(
            name: "local__echo", arguments: nil, result: .failure("failed"), error: nil).measure()
        #expect(failure.response == 17)
        let cancelled = TrafficTokens(name: "local__echo", arguments: nil, result: nil, error: nil).measure()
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
