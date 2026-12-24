import Foundation
import Testing

@testable import RouteHubCore

@Suite("Editing JSON in place")
struct JSONDocumentTests {
    private static let entry = ConfigValue.object([
        .init("command", .string("/Applications/RouteHub.app/x")), .init("args", .array([])),
    ])

    private func edit(
        _ text: String, comments: Bool = true, _ change: (inout JSONDocument) throws -> Void
    ) throws -> String {
        var document = try JSONDocument(text, allowsComments: comments)
        try change(&document)
        return document.text
    }

    @Test(
        "Setting and removing leaves every byte as it was",
        arguments: [
            "{}", "{}\n",
            #"{"a":1}"#, #"{ "a": 1, "b": [1, 2] }"#,
            "{\n  \"a\": 1\n}\n",
            "{\n\t\"a\": 1.0,\n\t\"b\": 12345678901234567890\n}",
            "{\r\n    \"a\": \"\\u00e9 \\/ é\"\r\n}\r\n",
            #"{"servers": {}}"#,
            "{\n  \"servers\": {}\n}\n",
            "{\n  \"servers\": {},\n  \"z\": null\n}\n",
            "{\n  \"servers\": {\n    \"other\": {\"command\": \"x\"}\n  },\n  \"z\": true\n}\n",
            "{\n  \"servers\": {\"other\": {}}\n}",
            "{\n  // first\n  \"a\": 1, // about a\n  \"b\": 2 // about b\n  /* end */\n}\n",
            "{\n  \"a\": 1,\n  \"servers\": {\n    \"other\": {}, // trailing comma\n  },\n}\n",
            "// header\n{\n  \"a\": [\n    1,\n  ],\n}\n// footer",
            "{ /* only a comment */ }",
            "{\"a\": 1,\n \"b\": 2}",
        ])
    func roundTrip(text: String) throws {
        let path = ["servers", "routehub"]
        let changed = try edit(text) { try $0.set(Self.entry, at: path) }
        let document = try JSONDocument(changed, allowsComments: true)
        #expect(document.value(at: path) == Self.entry)
        #expect(try edit(changed) { try $0.remove(at: path) } == text)
        // Setting the same value again changes nothing.
        #expect(try edit(changed) { try $0.set(Self.entry, at: path) } == changed)
    }

    @Test("A new entry has the indentation of the file")
    func formatting() throws {
        let before = """
            {
                "mcp": {
                    "servers": {
                        "other": {
                            "type": "local"
                        }
                    }
                },
                "theme": "dark"
            }
            """
        let after = """
            {
                "mcp": {
                    "servers": {
                        "other": {
                            "type": "local"
                        },
                        "routehub": {
                            "command": "/Applications/RouteHub.app/x",
                            "args": []
                        }
                    }
                },
                "theme": "dark"
            }
            """
        #expect(try edit(before) { try $0.set(Self.entry, at: ["mcp", "servers", "routehub"]) } == after)
    }

    @Test("Missing objects are created, and a new file is readable")
    func created() throws {
        let text = try edit("{}\n") { try $0.set(.string("x"), at: ["mcp", "servers", "routehub"]) }
        #expect(
            text == """
                {
                  "mcp": {
                    "servers": {
                      "routehub": "x"
                    }
                  }
                }

                """)
    }

    @Test("Replacing an entry touches only the entry")
    func replace() throws {
        let before = "{\n  \"a\": 1, // keep\n  \"routehub\": { \"old\": [1, 2] }, // keep too\n  \"z\": 2\n}"
        let after = try edit(before) { try $0.set(.object([.init("new", .string("x"))]), at: ["routehub"]) }
        #expect(
            after
                == "{\n  \"a\": 1, // keep\n  \"routehub\": {\n    \"new\": \"x\"\n  }, // keep too\n  \"z\": 2\n}")
    }

    @Test("Removing from any position keeps the rest valid")
    func removePositions() throws {
        for text in [
            #"{"x":1,"a":1,"b":2}"#, #"{"a":1,"x":1,"b":2}"#, #"{"a":1,"b":2,"x":1}"#,
            "{\n  \"x\": {},\n  \"a\": 1,\n  \"b\": 2\n}", "{\n  \"a\": 1,\n  \"b\": 2,\n  \"x\": {}\n}",
        ] {
            let after = try edit(text, comments: false) { try $0.remove(at: ["x"]) }
            let object = try JSONSerialization.jsonObject(with: Data(after.utf8)) as? [String: Int]
            #expect(object == ["a": 1, "b": 2])
        }
    }

    @Test(
        "Invalid JSON is refused, with the line",
        arguments: [
            ("", 1), ("{", 1), ("{\n  \"a\": 1\n  \"b\": 2\n}", 3), ("{\"a\": tru}", 1), ("{\"a\": 01}", 1),
            ("{\"a\": \"unterminated}", 1), ("{} x", 1), ("{\n\"a\": \"\\x\"\n}", 2), ("{'a': 1}", 1),
            ("{\"a\": 1,, \"b\": 2}", 1), ("[1 2]", 1), ("{\"a\" 1}", 1), ("/* open", 1),
        ])
    func invalid(text: String, line: Int) {
        #expect(throws: ConfigDocumentError.syntax(line: line)) {
            try JSONDocument(text, allowsComments: true)
        }
    }

    @Test("Comments and trailing commas are refused where the agent does not read them")
    func strict() {
        for text in ["{\"a\": 1,}", "{\"a\": [1,]}", "{} // x", "/* x */ {}"] {
            #expect(throws: ConfigDocumentError.self) { try JSONDocument(text, allowsComments: false) }
            #expect(throws: Never.self) { try JSONDocument(text, allowsComments: true) }
        }
    }

    @Test("A value that is not an object is not replaced")
    func notAnObject() {
        #expect(throws: ConfigDocumentError.notAnObject(path: ["mcp"])) {
            try edit("{\"mcp\": [1]}") { try $0.set(Self.entry, at: ["mcp", "servers", "x"]) }
        }
        #expect(throws: ConfigDocumentError.notAnObject(path: [])) {
            try edit("[]") { try $0.set(Self.entry, at: ["mcp"]) }
        }
    }

    @Test("Deep nesting is an error, not a crash")
    func deep() {
        let text = String(repeating: "[", count: 100_000)
        #expect(throws: ConfigDocumentError.self) { try JSONDocument(text, allowsComments: false) }
    }
}
