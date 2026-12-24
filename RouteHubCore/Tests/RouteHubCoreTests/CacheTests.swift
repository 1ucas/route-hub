import Foundation
import MCP
import Testing

@testable import RouteHubCore

/// The fixture's `calls` answers with the number of calls that reached it, so a repeated answer
/// shows that the MCP was not asked.
@Suite("Response cache")
struct CacheTests {
    private static let minute = Duration.seconds(60)

    /// A hub with the fixture as `local`, and the given tools cached.
    private func hub(caching tools: String..., for limit: Duration = minute) async throws -> TestHub {
        let test = try await TestHub()
        try await test.hub.add(Fixture.definition("local"))
        for tool in tools { try await test.hub.setCacheLimit(limit, for: tool, of: "local") }
        try await test.wait(for: "local", toBe: .connected)
        return test
    }

    @Test("Nothing is cached until the user says so")
    func offByDefault() async throws {
        let test = try await hub()
        let agent = try await test.connectAgent()
        #expect(try await agent.call("local__calls").text == "1")
        #expect(try await agent.call("local__calls").text == "2")
        let status = try await test.status(of: "local")
        #expect(status.cachedAnswers.isEmpty)
        #expect(status.cacheHitCount == 0)
        await test.hub.stop()
    }

    @Test("A repeated call is answered from memory, for any agent, and other arguments are not")
    func hit() async throws {
        let test = try await hub(caching: "calls")
        let first = try await test.connectAgent("first")
        let second = try await test.connectAgent("second")
        #expect(try await first.call("local__calls", "a").text == "1")
        #expect(try await first.call("local__calls", "a").text == "1")
        #expect(try await second.call("local__calls", "a").text == "1")
        #expect(try await second.call("local__calls", "b").text == "2")

        let status = try await test.status(of: "local")
        #expect(status.callCount == 4)
        #expect(status.cacheHitCount == 2)
        #expect(status.cachedAnswers.map(\.tool) == ["calls", "calls"])
        #expect(status.cachedAnswers.map(\.arguments) == [#"{"value":"b"}"#, #"{"value":"a"}"#])
        await test.hub.stop()
    }

    @Test("Identical calls at the same time become one request")
    func joined() async throws {
        let test = try await hub(caching: "slow")
        let first = try await test.connectAgent("first")
        let second = try await test.connectAgent("second")
        async let one = first.call("local__slow", "0.5")
        async let two = second.call("local__slow", "0.5")
        #expect(try await [one.text, two.text] == ["done", "done"])
        #expect(try await first.call("local__calls").text == "2")
        await test.hub.stop()
    }

    @Test("An agent that cancels does not take the answer from another one")
    func cancelledCaller() async throws {
        let test = try await hub(caching: "slow")
        let first = try await test.connectAgent("first")
        let second = try await test.connectAgent("second")
        let cancelled = Task { try await first.call("local__slow", "0.7") }
        try await waitUntilTrue("the call has started") { try await test.status(of: "local").callCount == 1 }
        async let kept = second.call("local__slow", "0.7")
        try await waitUntilTrue("the second has joined") { try await test.status(of: "local").cacheHitCount == 1 }
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(try await kept.text == "done")
        #expect(try await second.call("local__calls").text == "2")
        await test.hub.stop()
    }

    @Test("When everyone cancels, the next call asks again")
    func abandoned() async throws {
        let test = try await hub(caching: "slow")
        let agent = try await test.connectAgent()
        let call = Task { try await agent.call("local__slow", "1") }
        try await waitUntilTrue("the call has started") { try await test.status(of: "local").callCount == 1 }
        call.cancel()
        await #expect(throws: CancellationError.self) { try await call.value }
        #expect(try await agent.call("local__slow", "1").text == "done")
        #expect(try await agent.call("local__calls").text == "3")
        await test.hub.stop()
    }

    @Test("Errors are not cached")
    func errors() async throws {
        let test = try await hub(caching: "calls")
        let agent = try await test.connectAgent()
        for count in ["1", "2"] {
            let answer = try await agent.call("local__calls", "fail")
            #expect(answer.isError)
            #expect(answer.text == count)
        }
        #expect(try await test.status(of: "local").cachedAnswers.isEmpty)
        await test.hub.stop()
    }

    @Test("An answer is gone when its time ends, also if nobody asks")
    func expiration() async throws {
        let test = try await hub(caching: "calls", for: .seconds(1))
        let agent = try await test.connectAgent()
        #expect(try await agent.call("local__calls").text == "1")
        #expect(try await test.status(of: "local").cachedAnswers.count == 1)
        try await waitUntilTrue("the answer is gone") {
            try await test.status(of: "local").cachedAnswers.isEmpty
        }
        #expect(try await agent.call("local__calls").text == "2")
        await test.hub.stop()
    }

    @Test("A call that may change something clears the answers of its MCP, and only of it")
    func changes() async throws {
        let test = try await hub(caching: "calls")
        try await test.hub.add(Fixture.definition("other"))
        try await test.hub.setCacheLimit(Self.minute, for: "calls", of: "other")
        let agent = try await test.connectAgent()
        #expect(try await agent.call("local__calls").text == "1")
        #expect(try await agent.call("other__calls").text == "1")

        // Marked read-only.
        _ = try await agent.call("local__echo")
        #expect(try await agent.call("local__calls").text == "1")
        // Not marked.
        _ = try await agent.call("local__add_tool", "extra")
        #expect(try await agent.call("local__calls").text == "4")
        #expect(try await agent.call("other__calls").text == "1")
        await test.hub.stop()
    }

    @Test("An answer that was on its way when the cache was cleared is not kept")
    func clearedDuringCall() async throws {
        let test = try await hub(caching: "slow")
        let agent = try await test.connectAgent()
        async let answer = agent.call("local__slow", "0.5")
        try await waitUntilTrue("the call has started") { try await test.status(of: "local").callCount == 1 }
        await test.hub.clearCache(of: "local")
        #expect(try await answer.text == "done")
        #expect(try await test.status(of: "local").cachedAnswers.isEmpty)
        await test.hub.stop()
    }

    @Test("Clearing, another time limit, and turning the MCP off all forget the answers")
    func forgetting() async throws {
        let test = try await hub(caching: "calls")
        let agent = try await test.connectAgent()
        #expect(try await agent.call("local__calls").text == "1")

        await test.hub.clearCache(of: "local")
        #expect(try await agent.call("local__calls").text == "2")

        try await test.hub.setCacheLimit(.seconds(30), for: "calls", of: "local")
        #expect(try await agent.call("local__calls").text == "3")

        // The connection stayed the same until here. Now the process is a new one.
        try await test.hub.setEnabled(false, for: "local")
        #expect(try await test.status(of: "local").cachedAnswers.isEmpty)
        try await test.hub.setEnabled(true, for: "local")
        try await test.wait(for: "local", toBe: .connected)
        #expect(try await agent.call("local__calls").text == "1")
        #expect(try await agent.call("local__calls").text == "1")

        try await test.hub.setCacheLimit(nil, for: "calls", of: "local")
        #expect(try await agent.call("local__calls").text == "2")
        #expect(try await agent.call("local__calls").text == "3")
        await test.hub.stop()
    }

    @Test("An MCP that is down still has its answers in the cache")
    func down() async throws {
        let server = try await RemoteMCP(.open, port: reservePort())
        let test = try await TestHub()
        try await test.hub.add(
            MCPDefinition(
                id: "remote", connection: .oauth(url: server.url, clientID: nil),
                cacheLimits: ["search": Self.minute]))
        try await test.wait(for: "remote", toBe: .connected)
        let agent = try await test.connectAgent()
        #expect(try await agent.call("remote__search", "a").text == "found")

        server.stop()
        await test.hub.reconnect("remote")
        try await waitUntilTrue("the MCP is down") { try await test.status(of: "remote").problem != nil }
        let kept = try await agent.call("remote__search", "a")
        #expect(kept.text == "found")
        #expect(!kept.isError)
        #expect(try await agent.call("remote__search", "b").isError)
        await test.hub.stop()
    }

    @Test("The choice survives a restart, and the answers do not reach the disk")
    func restart() async throws {
        let home = try TemporaryHome()
        let first = try await TestHub(home: home)
        try await first.hub.add(Fixture.definition("local"))
        try await first.hub.setCacheLimit(Self.minute, for: "echo", of: "local")
        let agent = try await first.connectAgent()
        #expect(try await agent.call("local__echo", "private-answer").text == "private-answer")
        #expect(try await first.status(of: "local").cachedAnswers.count == 1)
        for file in try FileManager.default.subpathsOfDirectory(atPath: home.paths.data.path(percentEncoded: false)) {
            // The socket is not a file to read.
            let text = try? String(contentsOf: home.paths.data.appending(path: file), encoding: .utf8)
            #expect(text?.contains("private-answer") != true)
        }
        await first.hub.stop()

        let second = try await TestHub(home: home)
        let status = try await second.wait(for: "local", toBe: .connected)
        #expect(status.definition.cacheLimits == ["echo": Self.minute])
        #expect(status.cachedAnswers.isEmpty)
        await second.hub.stop()
    }

    @Test("A time limit out of range is refused")
    func invalidLimit() async throws {
        let test = try await hub()
        for limit in [Duration.zero, .seconds(-1), .seconds(86401)] {
            await #expect(throws: DefinitionError.invalidCacheLimit("echo")) {
                try await test.hub.setCacheLimit(limit, for: "echo", of: "local")
            }
        }
        #expect(try await test.status(of: "local").definition.cacheLimits.isEmpty)
        await test.hub.stop()
    }

    // MARK: What goes wrong

    @Test("The app says which tool cleared the answers, until there are new ones")
    func clearedNotice() async throws {
        let test = try await hub(caching: "calls")
        let agent = try await test.connectAgent()
        // There was nothing to clear.
        _ = try await agent.call("local__pid")
        #expect(try await test.status(of: "local").cacheNotice == nil)

        _ = try await agent.call("local__calls")
        _ = try await agent.call("local__pid")
        #expect(try await test.status(of: "local").cacheNotice == .cleared(by: "pid"))
        _ = try await agent.call("local__calls")
        #expect(try await test.status(of: "local").cacheNotice == nil)

        // The user knows why it is empty.
        _ = try await agent.call("local__pid")
        await test.hub.clearCache(of: "local")
        #expect(try await test.status(of: "local").cacheNotice == nil)
        await test.hub.stop()
    }

    @Test("The app says that an error was not kept, until the tool has an answer")
    func errorNotice() async throws {
        let test = try await hub(caching: "calls", "echo")
        let agent = try await test.connectAgent()
        _ = try await agent.call("local__calls", "fail")
        #expect(try await test.status(of: "local").cacheNotice == .error("calls"))
        _ = try await agent.call("local__echo", "other tool")
        #expect(try await test.status(of: "local").cacheNotice == .error("calls"))
        _ = try await agent.call("local__calls")
        #expect(try await test.status(of: "local").cacheNotice == nil)
        await test.hub.stop()
    }

    @Test("Agents read in the description that a tool is cached, as soon as it changes")
    func description() async throws {
        let test = try await hub()
        let agent = try await test.connectAgent()
        func description() async throws -> String? {
            try await agent.client.listTools().tools.first { $0.name == "local__echo" }?.description
        }
        #expect(try await description() == "Fixture tool echo")

        let before = agent.toolChanges.value
        try await test.hub.setCacheLimit(.seconds(300), for: "echo", of: "local")
        try await waitUntilTrue("the agent is notified") { agent.toolChanges.value > before }
        #expect(
            try await description() == """
                Fixture tool echo

                Cached by RouteHub: the same arguments get the same answer for up to 5 minutes.
                """)
        // The app shows what the MCP says.
        #expect(try await test.status(of: "local").tools.first?.description == "Fixture tool echo")
        await test.hub.stop()
    }

    @Test("A choice that cannot be saved is not made, and the error names the file")
    func notSaved() async throws {
        let test = try await hub(caching: "calls")
        let agent = try await test.connectAgent()
        _ = try await agent.call("local__calls")
        let folder = test.paths.data.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
        await #expect(throws: ConfigError.notSaved(reason: "Permission denied")) {
            try await test.hub.setCacheLimit(nil, for: "calls", of: "local")
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
        let status = try await test.status(of: "local")
        #expect(status.definition.cacheLimits == ["calls": Self.minute])
        #expect(status.cachedAnswers.count == 1)
        await test.hub.stop()
    }

    // MARK: Capacity

    @HubActor
    private func ask(_ cache: ResponseCache, _ tool: String, size: Int = 1) async throws {
        _ = try await cache.answer(
            to: .init(mcp: "local", tool: tool, arguments: nil), keptFor: Self.minute
        ) { CallTool.Result(content: [.text(String(repeating: "x", count: size))]) }
    }

    @Test("Over the limit of memory, the answer that was not used for longest goes first")
    @HubActor
    func eviction() async throws {
        let cache = ResponseCache(capacity: .init(size: 3500, answerSize: 2000, count: 100)) {}
        for tool in ["a", "b", "c"] { try await ask(cache, tool, size: 1000) }
        try await ask(cache, "a", size: 1000)
        #expect(cache.hitCount(of: "local") == 1)
        try await ask(cache, "d", size: 1000)
        #expect(cache.answers(of: "local").map(\.tool) == ["a", "c", "d"])

        // Too large to keep, and the others stay.
        try await ask(cache, "e", size: 3000)
        #expect(cache.answers(of: "local").map(\.tool) == ["a", "c", "d"])
        #expect(cache.notice(about: "local") == .tooLarge("e"))
        try await ask(cache, "e", size: 1000)
        #expect(cache.notice(about: "local") == nil)

        // What was cleared makes room again.
        cache.clear("local")
        for tool in ["a", "b", "c"] { try await ask(cache, tool, size: 1000) }
        #expect(cache.answers(of: "local").count == 3)
    }

    @Test("The number of answers has a limit too")
    @HubActor
    func count() async throws {
        let cache = ResponseCache(capacity: .init(count: 2)) {}
        for tool in ["a", "b", "c"] { try await ask(cache, tool) }
        #expect(cache.answers(of: "local").map(\.tool) == ["b", "c"])
    }
}
