import Foundation
import Testing

@testable import RouteHubCore
@testable import RouteHubIPC

@Suite("Config and names")
struct ConfigTests {
    @Test("Valid ids", arguments: ["a", "linear", "my-mcp-2", "0x"])
    func validID(id: String) throws { try MCPDefinition.validate(id: id) }

    @Test(
        "Invalid ids",
        arguments: [
            "", "Linear", "my_mcp", "a__b", "-a", "a-", "a--b", "a b", "á", "a/b",
            String(repeating: "a", count: 33),
        ])
    func invalidID(id: String) {
        #expect(throws: DefinitionError.invalidID(id)) { try MCPDefinition.validate(id: id) }
    }

    @Test(
        "URLs that would send credentials in clear text, or hold them, are refused",
        arguments: [
            "http://example.com/mcp", "ftp://example.com", "https://", "file:///x",
            "https://user:pass@example.com/mcp", "http://localhost.example.com",
        ])
    func invalidURL(url: String) throws {
        let url = try #require(URL(string: url))
        #expect(throws: DefinitionError.self) { try MCPDefinition.validate(url: url) }
    }

    @Test(
        "Accepted URLs",
        arguments: [
            "https://mcp.example.com/mcp", "http://localhost:3000/mcp", "http://127.0.0.1/mcp",
            "http://[::1]:8080/mcp",
        ])
    func validURL(url: String) throws { try MCPDefinition.validate(url: #require(URL(string: url))) }

    @Test("Header and environment names")
    func names() {
        let url = URL(string: "https://example.com")!
        func headers(_ names: String...) -> MCPDefinition {
            MCPDefinition(id: "a", connection: .headers(url: url, names: names))
        }
        #expect(throws: Never.self) { try headers("X-API-Key", "Authorization").validate() }
        #expect(throws: DefinitionError.self) { try headers("X Key").validate() }
        #expect(throws: DefinitionError.self) { try headers("X-Key\r\nEvil").validate() }
        #expect(throws: DefinitionError.duplicateName("x-key")) { try headers("X-Key", "x-key").validate() }
        #expect(throws: DefinitionError.self) {
            try MCPDefinition(
                id: "a", connection: .command(executable: "x", arguments: [], environmentNames: ["A=B"])
            ).validate()
        }
    }

    @Test("Tool names go back to their MCP")
    func toolNames() throws {
        #expect(ToolName.qualified("get_file", in: "figma") == "figma__get_file")
        for tool in ["get_file", "_private", "a__b", "__x"] {
            let split = try #require(ToolName.split(ToolName.qualified(tool, in: "my-mcp")))
            #expect(split.mcp == "my-mcp")
            #expect(split.tool == tool)
        }
        for name in ["", "x", "__x", "x__", "a_b"] { #expect(ToolName.split(name) == nil) }
    }

    @Test("The config is written and read back, for the user only")
    func roundTrip() throws {
        let home = try TemporaryHome()
        try home.paths.createDataDirectory()
        let store = ConfigStore(url: home.paths.config)
        #expect(try store.load().isEmpty)

        let url = URL(string: "https://example.com/mcp")!
        let definitions = [
            MCPDefinition(id: "a", connection: .oauth(url: url, clientID: nil)),
            MCPDefinition(id: "b", isEnabled: false, connection: .oauth(url: url, clientID: "client")),
            MCPDefinition(id: "c", connection: .headers(url: url, names: ["X-Key"])),
            MCPDefinition(
                id: "d",
                connection: .command(executable: "npx", arguments: ["-y", "x"], environmentNames: ["TOKEN"]),
                cacheLimits: ["read": .seconds(300), "list": .seconds(1)],
                disabledTools: ["write", "delete"], disabledAgents: ["opencode", "codex"]),
        ]
        let byID = Dictionary(uniqueKeysWithValues: definitions.map { ($0.id, $0) })
        try store.save(byID)
        #expect(try store.load() == byID)

        func permissions(_ url: URL) throws -> Int? {
            try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[
                .posixPermissions] as? Int
        }
        #expect(home.paths.data == home.url.appending(path: ".routehub", directoryHint: .isDirectory))
        #expect(try permissions(home.paths.config) == 0o600)
        #expect(try permissions(home.paths.data) == 0o700)
    }

    @Test("A config from before the choices about single tools loads, and has no keys for them until they are used")
    func withoutToolChoices() throws {
        let home = try TemporaryHome()
        try home.paths.createDataDirectory()
        try Data(
            #"{"version": 1, "mcps": {"a": {"enabled": true, "connection": {"type": "command", "command": "x"}}}}"#
                .utf8
        ).write(to: home.paths.config)
        let store = ConfigStore(url: home.paths.config)
        var definitions = try store.load()
        #expect(definitions["a"]?.disabledTools == [])
        #expect(definitions["a"]?.disabledAgents == [])
        #expect(definitions["a"]?.cacheLimits == [:])

        func text() throws -> String { try String(contentsOf: home.paths.config, encoding: .utf8) }
        try store.save(definitions)
        #expect(try !text().contains("disabledTools"))
        #expect(try !text().contains("disabledAgents"))
        #expect(try !text().contains("cacheSeconds"))
        definitions["a"]?.disabledTools = ["write"]
        try store.save(definitions)
        #expect(try text().contains("disabledTools"))
    }

    @Test(
        "An invalid config is an error, and stays as it is",
        arguments: [
            "{", "[]", #"{"version": 2, "mcps": {}}"#,
            #"{"version": 1, "mcps": {"a": {"enabled": true}}}"#,
            #"{"version": 1, "mcps": {"BAD_ID": {"enabled": true, "connection": {"type": "command", "command": "x"}}}}"#,
            #"{"version": 1, "mcps": {"a": {"enabled": true, "connection": {"type": "oauth", "url": "http://x.com"}}}}"#,
            #"{"version": 1, "mcps": {"a": {"enabled": true, "connection": {"type": "command", "command": "x"}, "cacheSeconds": {"t": 0}}}}"#,
            #"{"version": 1, "mcps": {"a": {"enabled": true, "connection": {"type": "command", "command": "x"}, "cacheSeconds": {"t": 86401}}}}"#,
            #"{"version": 1, "mcps": {"a": {"enabled": true, "connection": {"type": "command", "command": "x"}, "disabledTools": "t"}}}"#,
        ])
    func invalid(text: String) async throws {
        let home = try TemporaryHome()
        try home.paths.createDataDirectory()
        try Data(text.utf8).write(to: home.paths.config)
        let hub = Hub(
            paths: home.paths,
            environment: HubEnvironment(vault: .memory(reason: "test"), openBrowser: { _ in false }))
        await hub.start()
        guard case .failed = await hub.status.state else {
            Issue.record("The hub started")
            return
        }
        await #expect(throws: HubError.self) { try await hub.add(Fixture.definition("new")) }
        #expect(try String(contentsOf: home.paths.config, encoding: .utf8) == text)

        // Fixed by hand, it starts without opening the app again.
        try Data(#"{"version": 1, "mcps": {}}"#.utf8).write(to: home.paths.config)
        await hub.start()
        #expect(await hub.status.state == .running)
        await hub.stop()
    }

    @Test("A cache time that is not valid is named in the error", arguments: ["0", "1.5", "86401", "1e300"])
    func invalidCacheTime(value: String) throws {
        let home = try TemporaryHome()
        try home.paths.createDataDirectory()
        try Data(
            #"{"version": 1, "mcps": {"linear": {"enabled": true, "connection": {"type": "command", "command": "x"}, "cacheSeconds": {"list": \#(value)}}}}"#
                .utf8
        ).write(to: home.paths.config)
        let error = ConfigError.invalid(
            reason: "mcps.linear.cacheSeconds.list has to be a whole number from 1 to 86400")
        #expect(throws: error) { try ConfigStore(url: home.paths.config).load() }
    }

    @Test("Secrets are removed from text, longest first, but common short values are not")
    func redactor() {
        let redactor = Redactor(["secret-token", "secret-token-2", "true", ""])
        #expect(redactor.redact("a secret-token-2 b secret-token c true") == "a ••• b ••• c true")
    }

    @Test("Lines that arrive in pieces are joined, and old ones dropped")
    func lineBuffer() {
        var buffer = LineBuffer()
        for piece in ["a", "b\nc", "\n", "\n", "d"] { buffer.append(piece) }
        #expect(buffer.lines == ["ab", "c", "", "d"])
        for index in 0..<500 { buffer.append("\(index)\n") }
        #expect(buffer.lines.count == LineBuffer.maximumLines)
        #expect(buffer.lines.last == "499")
    }

    @Test("Pauses between attempts grow up to a limit")
    func retryDelay() {
        let timing = HubTiming()
        #expect([1, 2, 3, 6, 7, 1000].map(timing.retryDelay(afterFailures:))
            == [1, 2, 4, 32, 60, 60].map { .seconds($0) })
    }
}
