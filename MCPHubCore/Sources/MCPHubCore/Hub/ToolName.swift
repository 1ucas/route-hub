/// Tools reach the agents as `<mcp>__<tool>`, so each call finds its way back.
enum ToolName {
    static let separator = "__"

    static func qualified(_ tool: String, in mcp: String) -> String { mcp + separator + tool }

    /// Splits at the first separator: an id cannot contain it, a tool name can.
    static func split(_ name: String) -> (mcp: String, tool: String)? {
        guard let range = name.firstRange(of: separator),
            range.lowerBound > name.startIndex, range.upperBound < name.endIndex
        else { return nil }
        return (String(name[..<range.lowerBound]), String(name[range.upperBound...]))
    }
}
