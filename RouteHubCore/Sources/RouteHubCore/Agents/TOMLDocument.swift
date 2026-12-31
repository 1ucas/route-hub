import Foundation

/// The entry of the hub becomes a table of its own at the end of the file, as Codex writes it.
/// One that is already there, in any of the forms TOML allows, is found and edited where it is.
struct TOMLDocument: ConfigDocument {
    private var bytes: [UInt8]
    private var statements: [Statement]

    init(_ text: String) throws(ConfigDocumentError) {
        bytes = Array(text.utf8)
        statements = try Parser.parse(bytes)
    }

    var text: String { String(decoding: bytes, as: UTF8.self) }

    // MARK: - Reading

    func value(at path: [String]) -> ConfigValue? {
        var found: ConfigValue?
        for statement in statements {
            if case .pair(let node) = statement.kind, path.starts(with: statement.path) {
                return value(of: node, at: path.dropFirst(statement.path.count))
            }
            guard statement.path.starts(with: path) else { continue }
            let value: ConfigValue =
                switch statement.kind {
                case .table: .object([])
                case .arrayTable: .array([])
                case .pair(let node): self.value(of: node)
                }
            found = (found ?? .object([])).adding(value, at: statement.path.dropFirst(path.count))
        }
        return found
    }

    private func value(of node: Node, at path: ArraySlice<String>) -> ConfigValue? {
        path.reduce(value(of: node)) { $0?[$1] }
    }

    private func value(of node: Node) -> ConfigValue {
        switch node.kind {
        case .string(let string): .string(string)
        case .literal: .literal(String(decoding: bytes[node.range], as: UTF8.self))
        case .array(let elements): .array(elements.map(value(of:)))
        case .table(let pairs):
            pairs.reduce(.object([])) { $0.adding(value(of: $1.value), at: $1.path[...]) }
        }
    }

    // MARK: - Editing

    mutating func set(_ value: ConfigValue, at path: [String]) throws(ConfigDocumentError) {
        for statement in statements where path.starts(with: statement.path) {
            switch statement.kind {
            case .pair(let node):
                let isDone = try set(value, at: path.dropFirst(statement.path.count), in: node, of: path)
                try reparse()
                return isDone ? () : try set(value, at: path)
            case .arrayTable where statement.path.count < path.count:
                throw .notAnObject(path: statement.path)
            case .table, .arrayTable: break
            }
        }
        // Add a missing sibling (e.g. connector args) beside an existing key, preserving the
        // table's spelling, nested tables, comments and any approval settings.
        if let sibling = statements.first(where: {
            if case .pair = $0.kind { $0.path.dropLast() == path.dropLast() } else { false }
        }), case .array = value {
            let parent = statements.last { statement in
                guard statement.range.lowerBound < sibling.range.lowerBound else { return false }
                if case .table = statement.kind { return true }
                return false
            }
            let relative = path.dropFirst(parent?.path.count ?? 0)
            let line = "\(Self.key(relative)) = \(value.toml)" + newline
            bytes.insert(contentsOf: line.utf8, at: lineStart(sibling.range.lowerBound))
            return try reparse()
        }
        guard case .object(let members) = value else { return }
        let lines =
            ["[\(Self.key(path[...]))]"] + members.map { "\(Self.key([$0.key])) = \($0.value.toml)" }
        let table = lines.joined(separator: newline)

        let parts = parts(of: path)
        guard let place = parts.firstIndex(where: \.isTable) else {
            for part in parts.reversed() { cut(part) }
            append(table)
            return try reparse()
        }
        for (index, part) in parts.enumerated().reversed() {
            guard index == place else {
                cut(part)
                continue
            }
            let range = part.range.clamped(to: bytes.indices)
            let isLastLine = bytes[range].last != .newline
            bytes.replaceSubrange(range, with: (table + (isLastLine ? "" : newline)).utf8)
        }
        try reparse()
    }

    mutating func replace(_ value: ConfigValue, at path: [String]) throws(ConfigDocumentError) {
        guard self.value(at: path) != nil else { return }
        try set(value, at: path)
    }

    mutating func remove(at path: [String]) throws(ConfigDocumentError) {
        let holder = statements.first {
            if case .pair = $0.kind { $0.path.count < path.count && path.starts(with: $0.path) } else { false }
        }
        if let holder, case .pair(let node) = holder.kind {
            remove(at: path.dropFirst(holder.path.count), in: node)
        } else {
            for part in parts(of: path).reversed() { cut(part) }
        }
        try reparse()
    }

    private mutating func reparse() throws(ConfigDocumentError) { statements = try Parser.parse(bytes) }

    // MARK: - Tables

    /// Whole lines that say something about a path.
    private struct Part {
        /// Whether it starts with the header of a table. Otherwise, it is one key.
        let isTable: Bool
        var range: Range<Int>
    }

    private func parts(of path: [String]) -> [Part] {
        var parts: [Part] = []
        for statement in statements {
            let isKey = if case .pair = statement.kind { true } else { false }
            guard statement.path.starts(with: path) else { continue }
            let lines = lineStart(statement.range.lowerBound)..<lineEnd(statement.range.upperBound)
            // A key after the header of its table, with any comments in between.
            if isKey, let last = parts.last, last.isTable, isInSameTable(last.range.upperBound, lines.lowerBound) {
                parts[parts.count - 1].range = last.range.lowerBound..<lines.upperBound
            } else {
                parts.append(Part(isTable: !isKey, range: lines))
            }
        }
        return parts
    }

    /// Whether no other statement is between two places.
    private func isInSameTable(_ start: Int, _ end: Int) -> Bool {
        !statements.contains { (start..<end).contains($0.range.lowerBound) }
    }

    /// Removes the lines, and for a table also the empty line that sets it apart. With several
    /// parts, the last one goes first: it can take the line break of the one before.
    private mutating func cut(_ part: Part) {
        var range = part.range.clamped(to: bytes.indices)
        if part.isTable {
            if range.lowerBound > 0 {
                let previous = lineStart(range.lowerBound - 1)
                if isBlank(previous..<range.lowerBound) { range = previous..<range.upperBound }
            } else if range.upperBound < bytes.count {
                let next = lineEnd(range.upperBound)
                if isBlank(range.upperBound..<next) { range = range.lowerBound..<next }
            }
        }
        // The last line has no line break. Then neither has the one that becomes the last.
        if range.upperBound == bytes.count, bytes.last != .newline, range.lowerBound > 0 {
            let hasReturn = bytes[..<range.lowerBound].dropLast().last == UInt8(ascii: "\r")
            range = (range.lowerBound - (hasReturn ? 2 : 1))..<range.upperBound
        }
        bytes.removeSubrange(range)
    }

    /// Adds a table at the end, after an empty line. ``cut(_:)`` is the opposite.
    private mutating func append(_ table: String) {
        let text =
            if bytes.isEmpty { table + newline
            } else if bytes.last == .newline { newline + table + newline
            } else { newline + newline + table }
        bytes.append(contentsOf: text.utf8)
    }

    private var newline: String { bytes.firstRange(of: Array("\r\n".utf8)) == nil ? "\n" : "\r\n" }

    private func lineStart(_ index: Int) -> Int {
        bytes[..<index].lastIndex(of: .newline).map { $0 + 1 } ?? 0
    }

    /// After the line break.
    private func lineEnd(_ index: Int) -> Int {
        bytes[index...].firstIndex(of: .newline).map { $0 + 1 } ?? bytes.count
    }

    private func isBlank(_ range: Range<Int>) -> Bool {
        bytes[range].allSatisfy { $0.isTOMLSpace || $0 == .newline || $0 == UInt8(ascii: "\r") }
    }

    // MARK: - Inline tables

    /// Sets a value inside another one. False when it only made room, by removing one of the keys
    /// that together were the old value. `whole` is for the error.
    private mutating func set(
        _ value: ConfigValue, at path: ArraySlice<String>, in node: Node, of whole: [String]
    ) throws(ConfigDocumentError) -> Bool {
        guard !path.isEmpty else {
            bytes.replaceSubrange(node.range, with: value.toml.utf8)
            return true
        }
        guard case .table(let pairs) = node.kind else {
            throw .notAnObject(path: whole.dropLast(path.count))
        }
        if let pair = pairs.first(where: { path.starts(with: $0.path) }) {
            return try set(value, at: path.dropFirst(pair.path.count), in: pair.value, of: whole)
        }
        if let index = pairs.firstIndex(where: { $0.path.starts(with: path) }) {
            remove(index, of: pairs)
            return false
        }
        let text = "\(Self.key(path)) = \(value.toml)"
        if let last = pairs.last {
            bytes.insert(contentsOf: (", " + text).utf8, at: last.range.upperBound)
        } else {
            bytes.insert(contentsOf: text.utf8, at: node.range.lowerBound + 1)
        }
        return true
    }

    private mutating func remove(at path: ArraySlice<String>, in node: Node) {
        guard case .table(let pairs) = node.kind else { return }
        if let pair = pairs.first(where: { $0.path.count < path.count && path.starts(with: $0.path) }) {
            return remove(at: path.dropFirst(pair.path.count), in: pair.value)
        }
        if let index = pairs.lastIndex(where: { $0.path.starts(with: path) }) { remove(index, of: pairs) }
    }

    /// Removes one key and one comma.
    private mutating func remove(_ index: Int, of pairs: [Pair]) {
        var range = pairs[index].range
        if index > 0 {
            range = pairs[index - 1].range.upperBound..<range.upperBound
        } else if pairs.count > 1 {
            range = range.lowerBound..<pairs[1].range.lowerBound
        }
        bytes.removeSubrange(range)
    }

    // MARK: - Writing

    fileprivate static func key(_ path: ArraySlice<String>) -> String {
        path.map { $0.wholeMatch(of: /[A-Za-z0-9_\-]+/) == nil ? ConfigValue.quote($0) : $0 }
            .joined(separator: ".")
    }

    // MARK: - Nodes

    fileprivate struct Statement {
        enum Kind {
            /// `[path]`
            case table
            /// `[[path]]`
            case arrayTable
            /// `path = value`
            case pair(Node)
        }
        let kind: Kind
        /// From the top level.
        let path: [String]
        /// The header, or from the key to the end of the value.
        let range: Range<Int>
    }

    fileprivate struct Node {
        enum Kind {
            case string(String)
            /// A number, a boolean or a date.
            case literal
            case array([Node])
            case table([Pair])
        }
        let kind: Kind
        let range: Range<Int>
    }

    fileprivate struct Pair {
        let path: [String]
        let value: Node
        /// From the key to the end of the value.
        let range: Range<Int>
    }
}

extension ConfigValue {
    /// On one line.
    fileprivate var toml: String {
        switch self {
        case .string(let string): Self.quote(string)
        case .literal(let text): text
        case .array(let values): "[" + values.map(\.toml).joined(separator: ", ") + "]"
        case .object([]): "{}"
        case .object(let members):
            "{ " + members.map { "\(TOMLDocument.key([$0.key])) = \($0.value.toml)" }.joined(separator: ", ")
                + " }"
        }
    }

    /// With `value` at `path`. TOML can spread a table over the file.
    fileprivate func adding(_ value: ConfigValue, at path: ArraySlice<String>) -> ConfigValue {
        guard let key = path.first else {
            if case .object(let members) = self, case .object([]) = value { return .object(members) }
            return value
        }
        guard case .object(var members) = self else { return self }
        if let index = members.firstIndex(where: { $0.key == key }) {
            members[index] = .init(key, members[index].value.adding(value, at: path.dropFirst()))
        } else {
            members.append(.init(key, ConfigValue.object([]).adding(value, at: path.dropFirst())))
        }
        return .object(members)
    }
}

extension UInt8 {
    fileprivate static let newline = UInt8(ascii: "\n")
    fileprivate var isTOMLSpace: Bool { self == 0x20 || self == 0x09 }

    fileprivate var isBareKeyCharacter: Bool {
        switch self {
        case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
            UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "_"):
            true
        default: false
        }
    }
}

// MARK: - Parser

/// Reads TOML 1.0, and the line breaks in inline tables of 1.1. https://toml.io
private struct Parser {
    private let bytes: [UInt8]
    private var index = 0
    private var depth = 0
    /// How many elements each array of tables has so far. The keys in the next one are new.
    private var arrays: [[String]: Int] = [:]
    private var tables: Set<[String]> = []
    private var keys: Set<[String]> = []

    static func parse(_ bytes: [UInt8]) throws(ConfigDocumentError) -> [TOMLDocument.Statement] {
        var parser = Parser(bytes: bytes)
        return try parser.statements()
    }

    private init(bytes: [UInt8]) {
        self.bytes = bytes
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { index = 3 }
    }

    private var error: ConfigDocumentError {
        .syntax(line: bytes[..<min(index, bytes.count)].count { $0 == .newline } + 1)
    }

    private var next: UInt8? { index < bytes.count ? bytes[index] : nil }

    private mutating func take(_ text: StaticString) -> Bool {
        let count = text.utf8CodeUnitCount
        guard index + count <= bytes.count,
            (0..<count).allSatisfy({ bytes[index + $0] == text.utf8Start[$0] })
        else { return false }
        index += count
        return true
    }

    // MARK: Statements

    private mutating func statements() throws(ConfigDocumentError) -> [TOMLDocument.Statement] {
        var statements: [TOMLDocument.Statement] = []
        var table: [String] = []
        while true {
            skipBlank()
            guard let byte = next else { return statements }
            let start = index
            if byte == UInt8(ascii: "[") {
                index += 1
                let isArray = take("[")
                skipSpaces()
                table = try path()
                guard isArray ? take("]]") : take("]") else { throw error }
                statements.append(
                    .init(kind: isArray ? .arrayTable : .table, path: table, range: start..<index))
                if isArray {
                    arrays[unique(table.dropLast()) + table.suffix(1), default: 0] += 1
                } else if !tables.insert(unique(table)).inserted {
                    throw duplicate(at: start)
                }
            } else {
                let key = try path()
                let value = try assignedValue()
                statements.append(.init(kind: .pair(value), path: table + key, range: start..<index))
                guard keys.insert(unique(table) + key).inserted else { throw duplicate(at: start) }
            }
            skipSpaces()
            skipComment()
            guard next == nil || take("\n") || take("\r\n") else { throw error }
        }
    }

    /// The path, with the position in each array of tables on the way.
    private func unique(_ path: [String]) -> [String] {
        path.reduce(into: []) { result, key in
            result.append(key)
            if let count = arrays[result] { result.append("\u{0}\(count)") }
        }
    }

    private func duplicate(at start: Int) -> ConfigDocumentError {
        .syntax(line: bytes[..<start].count { $0 == .newline } + 1)
    }

    /// `a.b."c d"`, and the spaces after it.
    private mutating func path() throws(ConfigDocumentError) -> [String] {
        var path: [String] = []
        repeat {
            skipSpaces()
            switch next {
            case UInt8(ascii: "\""): path.append(try basicString())
            case UInt8(ascii: "'"): path.append(try literalString())
            default:
                let start = index
                while let byte = next, byte.isBareKeyCharacter { index += 1 }
                guard index > start else { throw error }
                path.append(String(decoding: bytes[start..<index], as: UTF8.self))
            }
            skipSpaces()
        } while take(".")
        return path
    }

    private mutating func assignedValue() throws(ConfigDocumentError) -> TOMLDocument.Node {
        guard take("=") else { throw error }
        skipSpaces()
        return try value()
    }

    // MARK: Values

    private mutating func value() throws(ConfigDocumentError) -> TOMLDocument.Node {
        depth += 1
        defer { depth -= 1 }
        // Each level uses stack, and the threads of Swift concurrency have little.
        guard depth <= 100 else { throw error }
        let start = index
        let kind: TOMLDocument.Node.Kind
        switch next {
        case UInt8(ascii: "\""): kind = .string(take("\"\"\"") ? try multilineBasicString() : try basicString())
        case UInt8(ascii: "'"): kind = .string(take("'''") ? try multilineLiteralString() : try literalString())
        case UInt8(ascii: "["): kind = .array(try elements())
        case UInt8(ascii: "{"): kind = .table(try pairs())
        default:
            try literal()
            kind = .literal
        }
        return .init(kind: kind, range: start..<index)
    }

    private mutating func elements() throws(ConfigDocumentError) -> [TOMLDocument.Node] {
        index += 1
        var elements: [TOMLDocument.Node] = []
        while true {
            skipBlank()
            if take("]") { return elements }
            elements.append(try value())
            skipBlank()
            guard take(",") || next == UInt8(ascii: "]") else { throw error }
        }
    }

    private mutating func pairs() throws(ConfigDocumentError) -> [TOMLDocument.Pair] {
        index += 1
        var pairs: [TOMLDocument.Pair] = []
        while true {
            skipBlank()
            if take("}") { return pairs }
            let start = index
            let path = try path()
            let value = try assignedValue()
            guard !pairs.contains(where: { $0.path == path }) else { throw duplicate(at: start) }
            pairs.append(.init(path: path, value: value, range: start..<index))
            skipBlank()
            guard take(",") || next == UInt8(ascii: "}") else { throw error }
        }
    }

    private mutating func literal() throws(ConfigDocumentError) {
        let start = index
        func isPart(_ byte: UInt8) -> Bool {
            byte.isBareKeyCharacter || [UInt8(ascii: "+"), UInt8(ascii: "."), UInt8(ascii: ":")].contains(byte)
        }
        func text() -> String { String(decoding: bytes[start..<index], as: UTF8.self) }
        while let byte = next, isPart(byte) { index += 1 }
        // A space can separate the date and the time.
        if text().wholeMatch(of: /\d{4}-\d{2}-\d{2}/) != nil, next == UInt8(ascii: " "),
            index + 1 < bytes.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[index + 1])
        {
            index += 1
            while let byte = next, isPart(byte) { index += 1 }
        }
        let forms: [Regex<Substring>] = [
            /true|false|[+\-]?(?:inf|nan)/,
            /[+\-]?(?:0|[1-9](?:_?\d)*)(?:\.\d(?:_?\d)*)?(?:[eE][+\-]?\d(?:_?\d)*)?/,
            /0x[0-9A-Fa-f](?:_?[0-9A-Fa-f])*|0o[0-7](?:_?[0-7])*|0b[01](?:_?[01])*/,
            /\d{4}-\d{2}-\d{2}(?:[Tt ]\d{2}:\d{2}(?::\d{2}(?:\.\d+)?)?(?:[Zz]|[+\-]\d{2}:\d{2})?)?/,
            /\d{2}:\d{2}(?::\d{2}(?:\.\d+)?)?/,
        ]
        guard forms.contains(where: { text().wholeMatch(of: $0) != nil }) else {
            index = start
            throw error
        }
    }

    // MARK: Strings

    private mutating func basicString() throws(ConfigDocumentError) -> String {
        index += 1
        var content: [UInt8] = []
        while let byte = next, !byte.isForbidden {
            if take("\"") { return String(decoding: content, as: UTF8.self) }
            if take("\\") {
                content += try escape()
            } else {
                content.append(byte)
                index += 1
            }
        }
        throw error
    }

    private mutating func literalString() throws(ConfigDocumentError) -> String {
        index += 1
        let start = index
        while let byte = next, !byte.isForbidden {
            if take("'") { return String(decoding: bytes[start..<(index - 1)], as: UTF8.self) }
            index += 1
        }
        throw error
    }

    private mutating func multilineBasicString() throws(ConfigDocumentError) -> String {
        var content: [UInt8] = []
        skipFirstLineBreak()
        while let byte = next {
            if byte == UInt8(ascii: "\"") {
                if try takeQuotes(byte, into: &content) { return String(decoding: content, as: UTF8.self) }
            } else if take("\\") {
                // At the end of a line, joins it with the next text.
                let rest = bytes[index...].prefix { $0.isTOMLSpace || $0 == UInt8(ascii: "\r") }
                if rest.endIndex < bytes.count, bytes[rest.endIndex] == .newline {
                    index = bytes[index...].firstIndex { !$0.isTOMLSpace && !$0.isLineBreak } ?? bytes.count
                } else {
                    content += try escape()
                }
            } else {
                guard !byte.isForbidden || byte.isLineBreak else { throw error }
                content.append(byte)
                index += 1
            }
        }
        throw error
    }

    private mutating func multilineLiteralString() throws(ConfigDocumentError) -> String {
        var content: [UInt8] = []
        skipFirstLineBreak()
        while let byte = next {
            if byte == UInt8(ascii: "'") {
                if try takeQuotes(byte, into: &content) { return String(decoding: content, as: UTF8.self) }
            } else {
                guard !byte.isForbidden || byte.isLineBreak else { throw error }
                content.append(byte)
                index += 1
            }
        }
        throw error
    }

    private mutating func skipFirstLineBreak() { _ = take("\n") || take("\r\n") }

    /// One or two quotes are text, also right before the three that end the string.
    private mutating func takeQuotes(
        _ quote: UInt8, into content: inout [UInt8]
    ) throws(ConfigDocumentError) -> Bool {
        let count = bytes[index...].prefix { $0 == quote }.count
        guard count <= 5 else { throw error }
        index += count
        let isEnd = count >= 3
        content += Array(repeating: quote, count: isEnd ? count - 3 : count)
        return isEnd
    }

    private mutating func escape() throws(ConfigDocumentError) -> [UInt8] {
        guard let byte = next else { throw error }
        index += 1
        let digits: Int
        switch byte {
        case UInt8(ascii: "\""), UInt8(ascii: "\\"): return [byte]
        case UInt8(ascii: "b"): return [0x08]
        case UInt8(ascii: "t"): return [0x09]
        case UInt8(ascii: "n"): return [0x0A]
        case UInt8(ascii: "f"): return [0x0C]
        case UInt8(ascii: "r"): return [0x0D]
        case UInt8(ascii: "e"): return [0x1B]
        case UInt8(ascii: "x"): digits = 2
        case UInt8(ascii: "u"): digits = 4
        case UInt8(ascii: "U"): digits = 8
        default: throw error
        }
        let text = String(decoding: bytes[index...].prefix(digits), as: UTF8.self)
        guard text.count == digits, text.allSatisfy(\.isHexDigit), let code = UInt32(text, radix: 16),
            let scalar = Unicode.Scalar(code)
        else { throw error }
        index += digits
        return Array(String(scalar).utf8)
    }

    // MARK: Space

    private mutating func skipSpaces() {
        while let byte = next, byte.isTOMLSpace { index += 1 }
    }

    private mutating func skipComment() {
        guard next == UInt8(ascii: "#") else { return }
        index = bytes[index...].firstIndex(of: .newline) ?? bytes.count
    }

    /// Also empty lines and comments.
    private mutating func skipBlank() {
        while let byte = next {
            if byte.isTOMLSpace || byte.isLineBreak {
                index += 1
            } else if byte == UInt8(ascii: "#") {
                skipComment()
            } else {
                return
            }
        }
    }
}

extension UInt8 {
    fileprivate var isLineBreak: Bool { self == 0x0A || self == 0x0D }
    /// Control characters other than the tab.
    fileprivate var isForbidden: Bool { (self < 0x20 && self != 0x09) || self == 0x7F }
}
