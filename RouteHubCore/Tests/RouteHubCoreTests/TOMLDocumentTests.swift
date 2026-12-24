import Foundation
import Testing

@testable import RouteHubCore

@Suite("Editing TOML in place")
struct TOMLDocumentTests {
    private static let entry = ConfigValue.object([.init("command", .string("/Applications/RouteHub.app/x"))])
    private static let path = ["mcp_servers", "routehub"]

    private func edit(_ text: String, _ change: (inout TOMLDocument) throws -> Void) throws -> String {
        var document = try TOMLDocument(text)
        try change(&document)
        return document.text
    }

    @Test(
        "Setting and removing leaves every byte as it was",
        arguments: [
            "", "model = \"gpt-5\"\n", "model = \"gpt-5\"", "# only a comment\n", "a = 1\n\n\n", "a = 1\r\n\r\n[b]\r\nc = 2\r\n",
            "a = 1\r\n[b]\r\nc = 2",
            "[mcp_servers]\n", "[mcp_servers.other]\ncommand = \"x\"\n\n[mcp_servers.other.env]\nA = \"b\"\n",
            "[projects.\"/Users/x/a b\"]\ntrust_level = \"trusted\" # yes\n\n# last\n",
            "mcp_servers.other.command = \"x\"\n\n[tui]\nx = [\n  1, # one\n  2,\n]\n",
            "[[hooks]]\na = 1\n[[hooks]]\na = 1\n[hooks.b]\nc = 1\n",
            "mcp_servers = {}\n", "mcp_servers = { }", "mcp_servers = { other = { command = \"x\" } } # inline\nb = 1\n",
            "mcp_servers = { other.command = \"x\", } \n",
            "\u{FEFF}a = '''\n[mcp_servers.routehub]\n'''\n",
            "a = \"\"\"\n[mcp_servers.routehub]\ncommand = \\\"x\\\"\n\"\"\"\n",
        ])
    func roundTrip(text: String) throws {
        let changed = try edit(text) { try $0.set(Self.entry, at: Self.path) }
        #expect(try TOMLDocument(changed).value(at: Self.path) == Self.entry)
        #expect(try edit(changed) { try $0.remove(at: Self.path) } == text)
        // Setting the same value again changes nothing.
        #expect(try edit(changed) { try $0.set(Self.entry, at: Self.path) } == changed)
    }

    @Test("A new entry is a table at the end, as Codex writes it")
    func newEntry() throws {
        #expect(
            try edit("model = \"gpt-5\"\n") { try $0.set(Self.entry, at: Self.path) } == """
                model = "gpt-5"

                [mcp_servers.routehub]
                command = "/Applications/RouteHub.app/x"

                """)
    }

    @Test(
        "The entry is found and replaced in every form TOML allows",
        arguments: [
            "[mcp_servers.routehub]\ncommand = \"old\"\nargs = [\"y\"]\n",
            "[mcp_servers.routehub]\n# mine\ncommand = \"old\"\n\n[mcp_servers.routehub.env]\nA = \"b\"\n",
            "[mcp_servers.routehub.env]\nA = \"b\"\n[z]\n[mcp_servers.routehub]\ncommand = 'old'\n",
            "[ mcp_servers . \"routehub\" ]\ncommand = \"old\"\n",
            "[mcp_servers]\nroutehub = { command = \"old\", args = [] }\n",
            "[mcp_servers]\nroutehub.command = \"old\"\nroutehub.args = [\n  \"y\",\n]\n",
            "mcp_servers.routehub.command = \"old\"\n",
            "mcp_servers.routehub = { command = \"old\" }\n",
            "mcp_servers = { routehub = { command = \"old\" }, b = 1 }\n",
            "mcp_servers = { routehub.command = \"old\", b = 1, routehub.args = [] }\n",
            "mcp_servers = { routehub.command = \"old\" }\n",
        ])
    func forms(text: String) throws {
        let text = "first = 1\n" + text + "\n[last]\nx = 2 # end\n"
        let before = try TOMLDocument(text)
        #expect(before.value(at: Self.path)?["command"] == .string("old"))
        let changed = try edit(text) { try $0.set(Self.entry, at: Self.path) }
        let after = try TOMLDocument(changed)
        #expect(after.value(at: Self.path) == Self.entry)
        #expect(after.value(at: ["mcp_servers", "b"]) == before.value(at: ["mcp_servers", "b"]))
        #expect(changed.hasPrefix("first = 1\n") && changed.contains("\n[last]\nx = 2 # end\n"))

        var removed = before
        while removed.value(at: Self.path) != nil { try removed.remove(at: Self.path) }
        #expect(!removed.text.contains("old"))
        #expect(removed.value(at: ["last", "x"]) == .literal("2"))
        #expect(removed.text.contains("first = 1\n") && removed.text.hasSuffix("\n[last]\nx = 2 # end\n"))
    }

    @Test("An entry in several tables at the end of a file without a last line break")
    func severalTablesAtTheEnd() throws {
        let text = "a = 1\n\n[mcp_servers.routehub]\ncommand = \"old\"\n\n[mcp_servers.routehub.env]\nA = \"b\""
        #expect(try edit(text) { try $0.remove(at: Self.path) } == "a = 1")
        #expect(
            try edit(text) { try $0.set(Self.entry, at: Self.path) }
                == "a = 1\n\n[mcp_servers.routehub]\ncommand = \"/Applications/RouteHub.app/x\"")
    }

    @Test("One key changes, and the rest of the entry stays")
    func oneKey() throws {
        let text = """
            [mcp_servers.routehub]
            command = "old" # where it is
            enabled = false
            tool_timeout_sec = 120

            [mcp_servers.routehub.tools.linear__list_issues]
            approval_mode = "approve"

            """
        let changed = try edit(text) {
            try $0.replace(.string("new \"x\""), at: Self.path + ["command"])
            try $0.remove(at: Self.path + ["enabled"])
            try $0.replace(.string("nothing"), at: Self.path + ["missing"])
        }
        #expect(
            changed
                == text.replacing("\"old\"", with: #""new \"x\"""#).replacing("enabled = false\n", with: ""))
    }

    @Test("Values are read as TOML defines them")
    func values() throws {
        let document = try TOMLDocument(
            #"""
            a = "tab\t \u00e9 \U0001F600 \"q\""
            b = 'C:\no\escape'
            c = """
            one \
                two ""three"""""
            d = '''
            'x''''
            e = [1_000, 0xff, -1.5e3, inf, true, 1979-05-27 07:32:00Z, 07:32:00]
            "f g".h = {i.j = "k", l = [{m = 1}]}
            """#)
        #expect(document.value(at: ["a"]) == .string("tab\t é 😀 \"q\""))
        #expect(document.value(at: ["b"]) == .string(#"C:\no\escape"#))
        #expect(document.value(at: ["c"]) == .string("one two \"\"three\"\""))
        #expect(document.value(at: ["d"]) == .string("'x'"))
        #expect(
            document.value(at: ["e"])
                == .array(
                    ["1_000", "0xff", "-1.5e3", "inf", "true", "1979-05-27 07:32:00Z", "07:32:00"]
                        .map { .literal($0) }))
        #expect(document.value(at: ["f g", "h", "i", "j"]) == .string("k"))
        #expect(document.value(at: ["f g", "h", "l"]) == .array([.object([.init("m", .literal("1"))])]))
        #expect(document.value(at: ["a", "b"]) == nil)
    }

    @Test(
        "A file with a mistake is refused, with its line",
        arguments: [
            ("a = 1\nb = \n", 2), ("a = 1\n[b\n", 2), ("a = 1 b = 2", 1), ("a", 1), ("a = \"x\ny\"", 1),
            ("a = 01", 1), ("a = yes", 1), ("a = [1 2]", 1), ("a = 1\na = 2", 2), ("[a]\n\n[a]", 3),
            ("a = {b = 1", 1), ("a = \"\\q\"", 1), ("a = \"\"\"\nx", 2), ("= 1", 1), ("[a]]", 1),
            ("a = " + String(repeating: "[", count: 5000), 1),
        ])
    func mistakes(text: String, line: Int) {
        #expect(throws: ConfigDocumentError.syntax(line: line)) { try TOMLDocument(text) }
    }

    @Test(
        "An entry cannot go inside something that is not a table",
        arguments: ["mcp_servers = 1\n", "[[mcp_servers]]\na = 1\n", "mcp_servers = [1]\n"])
    func notATable(text: String) throws {
        var document = try TOMLDocument(text)
        #expect(throws: ConfigDocumentError.notAnObject(path: ["mcp_servers"])) {
            try document.set(Self.entry, at: Self.path)
        }
        #expect(document.text == text)
    }
}
