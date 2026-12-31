import Foundation
import Testing

@testable import RouteHubCore

@Suite("Hermes Agent")
struct HermesTests {
    private let home: TemporaryHome
    private let config: AgentConfigurator
    private let agent = AgentDefinition.all.first { $0.id == "hermes" }!
    private let connector = "/Applications/RouteHub.app/Contents/MacOS/routehub-connector"
    private var file: URL { home.url.appending(path: ".hermes/config.yaml") }

    init() throws {
        home = try TemporaryHome()
        config = AgentConfigurator(home: home.url, backups: home.paths.backups, connector: URL(filePath: connector))
    }

    private func write(_ text: String) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    private func read() throws -> String { try String(contentsOf: file, encoding: .utf8) }

    @Test("Set up a new installation via the reviewed diff")
    func firstRun() throws {
        #expect(config.status(of: agent).state == .notInstalled)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        #expect(config.status(of: agent).state == .off)
        let change = try #require(try config.change(agent, isOn: true))
        #expect(change.before == nil)
        #expect(change.file == file)
        #expect(change.after == """
            mcp_servers:
              routehub:
                command: "\(connector)"
                args: ["--agent","hermes"]

            """)
        try config.apply(agent, isOn: true)
        #expect(try read() == change.after)
        #expect(config.status(of: agent).state == .on)
        #expect(try config.change(agent, isOn: true) == nil)
        try config.apply(agent, isOn: false)
        #expect(config.status(of: agent).state == .off)
    }

    @Test("Enabling and disabling leaves unrelated YAML byte-for-byte intact", arguments: [
        "model: deepseek\nagent:\n  max_turns: 99",
        "model: '☤'\r\n# keep\r\nmcp_servers:\r\n    search: {command: find}\r\n",
        "mcp_servers: {} # keep\nmodel: test\n",
        "mcp_servers: {search: {command: abc, args: ['x,y']}}\n",
        "---\n# Notes\nmodel: |\n  mcp_servers:\n    routehub: ignore\n...\n",
        "# First run\n", "{}\n", "{model: abc}\n",
        "mcp_servers:\n  local:\n    command: test\n    args:\n    - --work\n    - '123'\n# next\nmode: 1\n"
    ])
    func roundTrip(text: String) throws {
        try write(text)
        try config.apply(agent, isOn: true)
        #expect(config.status(of: agent).state == .on)
        try config.apply(agent, isOn: false)
        #expect(try read() == text)
    }

    @Test("Fix a stale connector and preserve other settings", arguments: [
        "  routehub:\n    command: /Old/routehub-connector\n    enabled: false\n    timeout: 20",
        "  routehub: {command: /Old/routehub-connector, args: [--agent, codex], enabled: false, timeout: 20}",
        "  routehub:\n    command: /Old/routehub-connector\n    args:\n    - --agent\n    - codex\n    timeout: 20"
    ])
    func upgrade(entry: String) throws {
        try write("mcp_servers:\n" + entry + "\n  other: {command: keep}\nmodel: test\n")
        #expect(config.status(of: agent).state == .outdated)
        try config.apply(agent, isOn: true)
        #expect(config.status(of: agent).state == .on)
        #expect(try read().contains("timeout: 20"))
        #expect(try read().contains("other: {command: keep}\nmodel: test"))
    }

    @Test("Direct stdio and HTTP entries, substitutions, migration and backups")
    func migrate() throws {
        let original = """
            model: example
            mcp_servers:
              local:
                command: npx
                args: [-y, example]
                env:
                  KEY: '123'
              remote:
                url: https://example.org/mcp
                headers:
                  X-Token: secret
              reference:
                command: test
                env:
                  TOKEN: ${MY_TOKEN}
            # preserve
            settings: {flag: true}
            """
        try write(original)
        let direct = config.status(of: agent).direct
        #expect(direct.map(\.id) == ["local", "reference", "remote"])
        let local = try #require(direct.first)
        #expect(try local.settings().secrets == ["KEY": "123"])
        #expect(try direct.last?.settings().secrets == ["X-Token": "secret"])
        #expect(throws: DirectMCP.Problem.self) { try direct[1].settings() }
        try config.finishMigration(local, remove: true)
        #expect(config.status(of: agent).state == .on)
        #expect(config.status(of: agent).direct.map(\.id) == ["reference", "remote"])
        #expect(try read().hasSuffix("# preserve\nsettings: {flag: true}"))
        let backups = try FileManager.default.contentsOfDirectory(
            at: home.paths.backups.appending(path: "hermes"), includingPropertiesForKeys: nil)
        #expect(try String(contentsOf: #require(backups.first), encoding: .utf8) == original)
    }

    @Test("Unsafe mappings and invalid YAML fail without overwriting files", arguments: [
        "mcp_servers: [broken", "mcp_servers: []", "mcp_servers: true",
        "mcp_servers: {}\nmcp_servers: {}\n", "[]", "model: x\n---\nmcp_servers: {}",
        "shared: &servers {other: {command: test}}\nmcp_servers: *servers\n",
        "mcp_servers:\n  routehub: {}\n  routehub: {}\n"
    ])
    func invalid(text: String) throws {
        try write(text)
        #expect(throws: AgentConfigError.self) { try config.apply(agent, isOn: true) }
        #expect(try read() == text)
    }
}
