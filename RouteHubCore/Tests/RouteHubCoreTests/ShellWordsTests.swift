import Testing

@testable import RouteHubCore

@Suite("Command lines")
struct ShellWordsTests {
    @Test(
        "Words are split as a shell does",
        arguments: [
            ("npx -y @scope/pkg", ["npx", "-y", "@scope/pkg"]),
            ("  a   b  ", ["a", "b"]),
            (#"cmd "two words" 'it''s' a\ b"#, ["cmd", "two words", "its", "a b"]),
            (#"cmd "a \"b\" \n" '' "#, ["cmd", #"a "b" \n"#, ""]),
            ("", []),
        ])
    func split(text: String, words: [String]) { #expect(ShellWords.split(text) == words) }

    @Test("An open quote is not a command", arguments: ["a 'b", "a \"b", "a \\"])
    func open(text: String) { #expect(ShellWords.split(text) == nil) }

    @Test("Joined words split into the same words")
    func roundTrip() {
        let words = ["/Applications/My App/x", "--flag=1", "it's", "", "$HOME", "a\"b", "~/bin/x", "\\"]
        #expect(ShellWords.split(ShellWords.join(words)) == words)
        #expect(ShellWords.join(["npx", "-y", "@scope/pkg"]) == "npx -y @scope/pkg")
    }
}
