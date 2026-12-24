/// A line of the difference between two versions of a config.
public struct DiffLine: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case same, added, removed
        /// Stands for this many lines that did not change.
        case omitted(Int)
    }

    public let kind: Kind
    public let text: String

    /// The changed lines and a few around them. An edit is in one place, so what is not in the
    /// common start and end has changed.
    static func compare(_ before: String, _ after: String, context: Int = 3) -> [DiffLine] {
        let old = before.split(separator: "\n", omittingEmptySubsequences: false)
        let new = after.split(separator: "\n", omittingEmptySubsequences: false)
        let shared = min(old.count, new.count)
        var start = 0
        while start < shared, old[start] == new[start] { start += 1 }
        var end = 0
        while end < shared - start, old[old.count - 1 - end] == new[new.count - 1 - end] { end += 1 }

        func lines(_ kind: Kind, _ lines: some Sequence<Substring>) -> [DiffLine] {
            lines.map { DiffLine(kind: kind, text: String($0)) }
        }
        func omitted(_ count: Int) -> [DiffLine] {
            count > 0 ? [DiffLine(kind: .omitted(count), text: "")] : []
        }
        // An empty line after the last line break is not a line.
        let hiddenAtEnd = end - context - (new.last == "" ? 1 : 0)
        return omitted(start - context)
            + lines(.same, new[max(0, start - context)..<start])
            + lines(.removed, old[start..<(old.count - end)])
            + lines(.added, new[start..<(new.count - end)])
            + lines(.same, new[(new.count - end)..<min(new.count, new.count - end + context)])
            + omitted(hiddenAtEnd)
    }
}
