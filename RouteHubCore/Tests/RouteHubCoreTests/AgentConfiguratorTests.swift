import Foundation
import Testing

@testable import RouteHubCore

@Suite("Agents")
struct AgentConfiguratorTests {
    private let home: TemporaryHome
    private let configurator: AgentConfigurator
    private let claude = AgentDefinition.all.first { $0.id == "claude-code" }!
    private let codex = AgentDefinition.all.first { $0.id == "codex" }!
    private let openCode = AgentDefinition.all.first { $0.id == "opencode" }!

    init() throws {
        home = try TemporaryHome()
        configurator = Self.configurator(home, app: "/Applications/RouteHub.app")
    }

    private static func configurator(_ home: TemporaryHome, app: String) -> AgentConfigurator {
        AgentConfigurator(
            home: home.url, backups: home.paths.backups,
            connector: URL(filePath: "\(app)/Contents/MacOS/routehub-connector"))
    }

    private func url(_ path: String) -> URL { home.url.appending(path: path) }

    private func write(_ text: String, to path: String) throws {
        let file = url(path)
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    private func read(_ path: String) throws -> String { try String(contentsOf: url(path), encoding: .utf8) }

    private func permissions(_ url: URL) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.posixPermissions]
            as? Int
    }

    @Test("Claude Code: on and off leave the rest of the file as it was")
    func claudeCode() throws {
        let before = """
            {
              "numStartups": 42,
              "projects": {"/x": {"mcpServers": {"local": {"command": "y"}}}},
              "mcpServers": {
                "other": {
                  "type": "stdio",
                  "command": "/Applications/Other.app/z"
                }
              },
              "bigNumber": 12345678901234567890
            }
            """
        try write(before, to: ".claude.json")
        #expect(configurator.status(of: claude).state == .off)

        try configurator.apply(claude, isOn: true)
        #expect(configurator.status(of: claude).state == .on)
        let object = try #require(
            JSONSerialization.jsonObject(with: Data(read(".claude.json").utf8)) as? [String: Any])
        let servers = try #require(object["mcpServers"] as? [String: [String: Any]])
        #expect(servers.keys.sorted() == ["other", "routehub"])
        #expect(servers["routehub"]?["type"] as? String == "stdio")
        #expect(
            servers["routehub"]?["command"] as? String
                == "/Applications/RouteHub.app/Contents/MacOS/routehub-connector")

        try configurator.apply(claude, isOn: false)
        #expect(configurator.status(of: claude).state == .off)
        #expect(try read(".claude.json") == before)
    }

    @Test("Codex: on and off leave the rest of the file as it was")
    func codexEntry() throws {
        let before = """
            model = "gpt-5" # the default

            [projects."/Users/x/app"]
            trust_level = "trusted"

            [mcp_servers.other]
            command = "npx"
            """
        try write(before, to: ".codex/config.toml")
        #expect(configurator.status(of: codex).state == .off)
        try configurator.apply(codex, isOn: true)
        #expect(configurator.status(of: codex).state == .on)
        #expect(
            try read(".codex/config.toml") == before + """


                [mcp_servers.routehub]
                command = "/Applications/RouteHub.app/Contents/MacOS/routehub-connector"
                """)
        try configurator.apply(codex, isOn: false)
        #expect(try read(".codex/config.toml") == before)
    }

    @Test("Codex: a new config, and one with a mistake")
    func codexFiles() throws {
        try FileManager.default.createDirectory(at: url(".codex"), withIntermediateDirectories: true)
        #expect(configurator.status(of: codex).state == .off)
        try configurator.apply(codex, isOn: true)
        #expect(configurator.status(of: codex).state == .on)

        try write("model = \"x\"\n[mcp_servers\n", to: ".codex/config.toml")
        #expect(
            configurator.status(of: codex).state
                == .unreadable(AgentConfigError.invalid(file: "config.toml", line: 2).localizedDescription))
        #expect(throws: AgentConfigError.self) { try configurator.apply(codex, isOn: true) }
    }

    @Test("An update changes the path, and keeps what the user allowed")
    func updateKeepsTheRest() throws {
        let toml = """
            [mcp_servers.routehub]
            command = "/Old/RouteHub.app/Contents/MacOS/routehub-connector"
            enabled = false
            tool_timeout_sec = 300

            [mcp_servers.routehub.tools.linear__list_issues]
            approval_mode = "approve"

            """
        try write(toml, to: ".codex/config.toml")
        #expect(configurator.status(of: codex).state == .outdated)
        try configurator.apply(codex, isOn: true)
        #expect(configurator.status(of: codex).state == .on)
        #expect(
            try read(".codex/config.toml")
                == toml.replacing("/Old/", with: "/Applications/").replacing("enabled = false\n", with: ""))

        let json = """
            {"mcp": {"servers": {"routehub": {
              "type": "local", "disabled": true, "timeout": {"startup": 1},
              "command": ["/Old/RouteHub.app/Contents/MacOS/routehub-connector"]}}}}
            """
        try write(json, to: ".config/opencode/opencode.json")
        try configurator.apply(openCode, isOn: true)
        #expect(configurator.status(of: openCode).state == .on)
        #expect(try read(".config/opencode/opencode.json").contains(#""timeout": {"startup": 1}"#))
    }

    @Test("An entry with our name that starts something else is replaced as a whole")
    func foreignEntry() throws {
        try write(
            "[mcp_servers.routehub]\nurl = \"https://example.com/mcp\"\nbearer_token_env_var = \"T\"\n",
            to: ".codex/config.toml")
        #expect(configurator.status(of: codex).state == .outdated)
        try configurator.apply(codex, isOn: true)
        #expect(
            try read(".codex/config.toml")
                == "[mcp_servers.routehub]\ncommand = \"/Applications/RouteHub.app/Contents/MacOS/routehub-connector\"\n")
    }

    @Test("OpenCode: comments survive, and the entry has its format")
    func openCodeEntry() throws {
        let before = """
            {
              // my settings
              "$schema": "https://opencode.ai/config.json",
              "mcp": {
                "timeout": { "startup": 5000 }, // shorter
              },
            }

            """
        try write(before, to: ".config/opencode/opencode.jsonc")
        #expect(configurator.status(of: openCode).state == .off)
        try configurator.apply(openCode, isOn: true)
        #expect(configurator.status(of: openCode).state == .on)

        let after = try JSONDocument(read(".config/opencode/opencode.jsonc"), allowsComments: true)
        #expect(
            after.value(at: ["mcp", "servers", "routehub"])
                == .object([
                    .init("type", .string("local")),
                    .init(
                        "command", .array([.string("/Applications/RouteHub.app/Contents/MacOS/routehub-connector")])),
                ]))
        #expect(after.text.contains("// shorter"))
        try configurator.apply(openCode, isOn: false)
        #expect(try read(".config/opencode/opencode.jsonc") == before)
    }

    @Test("OpenCode: with both files, the one with our entry is used")
    func twoFiles() throws {
        try write("{}", to: ".config/opencode/opencode.json")
        try write(
            #"{"mcp":{"servers":{"routehub":{"type":"local","command":["/old"]}}}}"#,
            to: ".config/opencode/opencode.jsonc")
        let status = configurator.status(of: openCode)
        #expect(status.state == .outdated)
        #expect(status.configFile.lastPathComponent == "opencode.jsonc")
        try configurator.apply(openCode, isOn: true)
        #expect(try read(".config/opencode/opencode.json") == "{}")
        #expect(configurator.status(of: openCode).state == .on)
    }

    @Test("An agent that is not installed, and one without a config")
    func missing() throws {
        #expect(configurator.status(of: claude).state == .notInstalled)
        try FileManager.default.createDirectory(at: url(".claude"), withIntermediateDirectories: true)
        #expect(configurator.status(of: claude).state == .off)
        #expect(try configurator.change(claude, isOn: false) == nil)

        try configurator.apply(claude, isOn: true)
        #expect(configurator.status(of: claude).state == .on)
        #expect(try permissions(url(".claude.json")) == 0o600)
    }

    @Test("An empty config is like a missing one", arguments: ["", "\n  \n"])
    func empty(text: String) throws {
        try write(text, to: ".claude.json")
        #expect(configurator.status(of: claude).state == .off)
        try configurator.apply(claude, isOn: true)
        #expect(configurator.status(of: claude).state == .on)
    }

    @Test(
        "A config that is not valid is not touched",
        arguments: ["{\"a\": 1,}", "{ // comment\n}", "not json", "{\"mcpServers\": []}", "[]"])
    func invalid(text: String) throws {
        try write(text, to: ".claude.json")
        #expect(throws: AgentConfigError.self) { try configurator.apply(claude, isOn: true) }
        #expect(try read(".claude.json") == text)
    }

    @Test("When the app moves, the agent is outdated until it is updated")
    func moved() throws {
        try write("{}", to: ".claude.json")
        try Self.configurator(home, app: "/Users/x/Downloads/RouteHub.app").apply(claude, isOn: true)
        #expect(configurator.status(of: claude).state == .outdated)
        try configurator.apply(claude, isOn: true)
        #expect(configurator.status(of: claude).state == .on)
    }

    @Test("Keys added to our entry do not make it outdated, unless they turn it off")
    func extraKeys() throws {
        try write(
            """
            {"mcp": {"servers": {"routehub": {"type": "local", "timeout": {"startup": 1},
            "command": ["/Applications/RouteHub.app/Contents/MacOS/routehub-connector"]}}}}
            """, to: ".config/opencode/opencode.json")
        #expect(configurator.status(of: openCode).state == .on)
        let disabled = try read(".config/opencode/opencode.json")
            .replacing("\"type\"", with: "\"disabled\": true, \"type\"")
        try write(disabled, to: ".config/opencode/opencode.json")
        #expect(configurator.status(of: openCode).state == .outdated)
    }

    @Test("The previous version is backed up, and only the last ones are kept")
    func backups() throws {
        try write("{\"version\": 0}", to: ".claude.json")
        try configurator.apply(claude, isOn: true)
        let folder = home.paths.backups.appending(path: "claude-code")
        let first = try #require(
            FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
        #expect(try String(contentsOf: first, encoding: .utf8) == "{\"version\": 0}")
        #expect(try permissions(first) == 0o600)
        #expect(try permissions(folder) == 0o700)

        for index in 0..<12 { try configurator.apply(claude, isOn: !index.isMultiple(of: 2)) }
        let kept = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        #expect(kept.count == AgentConfigurator.keptBackups)
    }

    @Test("A linked config stays linked, and keeps its permissions")
    func symbolicLink() throws {
        try write("{}", to: "dotfiles/claude.json")
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o640], ofItemAtPath: url("dotfiles/claude.json").path(percentEncoded: false))
        try FileManager.default.createSymbolicLink(
            at: url(".claude.json"), withDestinationURL: url("dotfiles/claude.json"))
        try configurator.apply(claude, isOn: true)
        #expect(try read("dotfiles/claude.json").contains("routehub"))
        #expect(try permissions(url("dotfiles/claude.json")) == 0o640)
        let link = url(".claude.json").path(percentEncoded: false)
        #expect(throws: Never.self) { try FileManager.default.destinationOfSymbolicLink(atPath: link) }
    }

    @Test("Edits by the agent at the same time are not lost")
    func concurrentEdits() async throws {
        try write("{\"counter\": 0}", to: ".claude.json")
        let file = url(".claude.json")
        // Rewrites the file as Claude Code does, and keeps what it finds there.
        let agent = Task.detached {
            for index in 1...200 {
                let object = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
                var config = object as! [String: Any]
                config["counter"] = index
                let data = try JSONSerialization.data(withJSONObject: config, options: .prettyPrinted)
                try data.write(to: file, options: .atomic)
                try await Task.sleep(for: .milliseconds(1))
            }
        }
        for index in 0..<20 {
            do {
                try configurator.apply(claude, isOn: index.isMultiple(of: 2))
            } catch AgentConfigError.keepsChanging {}
            try await Task.sleep(for: .milliseconds(5))
        }
        try await agent.value
        // Always a complete, valid file.
        #expect(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) is [String: Any])
    }

    @Test(
        "A connection belongs to the agent with that name",
        arguments: [
            ("claude-code", true), ("Claude Code", true), ("claude", false), ("opencode", false), (nil, false),
        ])
    func connections(name: String?, isClaude: Bool) {
        let connection = AgentConnection(id: UUID(), name: name, connectedAt: .now)
        #expect(configurator.status(of: claude).opened(connection) == isClaude)
    }

    @Test("The diff shows the change and little else")
    func diff() throws {
        let lines = (0..<50).map { "  \"key\($0)\": \($0)" }.joined(separator: ",\n")
        try write("{\n\(lines)\n}\n", to: ".claude.json")
        let change = try #require(try configurator.change(claude, isOn: true))
        #expect(change.diff.filter { $0.kind == .removed }.map(\.text) == ["  \"key49\": 49"])
        #expect(change.diff.contains { $0.kind == .added && $0.text.contains("\"routehub\"") })
        #expect(change.diff.count < 20)
        // The brace, and all keys but the last four: three are shown around the change.
        #expect(change.diff.first?.kind == .omitted(47))
    }
}
