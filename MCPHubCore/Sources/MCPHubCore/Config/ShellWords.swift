/// Splits a command line into words as a shell does, so that people can paste the command from
/// the documentation of an MCP. Knows quotes and backslashes. Expands nothing.
public enum ShellWords {
    /// The words of `text`, or nil when a quote is not closed.
    public static func split(_ text: String) -> [String]? {
        var words: [String] = []
        var word: String?
        var quote: Character?
        var characters = text.makeIterator()
        while let character = characters.next() {
            switch (character, quote) {
            case ("\\", nil):
                guard let next = characters.next() else { return nil }
                word = (word ?? "") + String(next)
            case ("\\", "\""):
                guard let next = characters.next() else { return nil }
                word = (word ?? "") + (["\"", "\\", "$", "`"].contains(next) ? "" : "\\") + String(next)
            case (_, let open?):
                if character == open { quote = nil } else { word = (word ?? "") + String(character) }
            case ("\"", nil), ("'", nil):
                quote = character
                word = word ?? ""
            case (_, nil) where character.isWhitespace:
                if let word { words.append(word) }
                word = nil
            default:
                word = (word ?? "") + String(character)
            }
        }
        guard quote == nil else { return nil }
        if let word { words.append(word) }
        return words
    }

    /// The reverse of ``split(_:)``.
    public static func join(_ words: [String]) -> String {
        words.map { word in
            let isPlain = word.wholeMatch(of: /[A-Za-z0-9_@%+=:,.\/~\-]+/) != nil
            return isPlain ? word : "'" + word.replacing("'", with: "'\\''") + "'"
        }.joined(separator: " ")
    }
}
