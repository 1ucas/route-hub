import Foundation

extension ConfigValue {
    /// On one line, without spaces.
    var compact: String {
        switch self {
        case .string(let string): Self.quote(string)
        case .literal(let text): text
        case .array(let values): "[" + values.map(\.compact).joined(separator: ",") + "]"
        case .object(let members):
            "{" + members.map { "\(Self.quote($0.key)):\($0.value.compact)" }.joined(separator: ",") + "}"
        }
    }

    /// One member or element per line, as `JSON.stringify(value, null, 2)` writes it.
    func pretty(_ layout: JSONLayout, indent: String) -> String {
        let inner = indent + layout.unit
        func block(_ open: String, _ lines: [String], _ close: String) -> String {
            guard !lines.isEmpty else { return open + close }
            return open + layout.newline
                + lines.map { inner + $0 }.joined(separator: "," + layout.newline)
                + layout.newline + indent + close
        }
        switch self {
        case .string, .literal: return compact
        case .array(let values):
            return block("[", values.map { $0.pretty(layout, indent: inner) }, "]")
        case .object(let members):
            return block(
                "{", members.map { "\(Self.quote($0.key)): \($0.value.pretty(layout, indent: inner))" }, "}")
        }
    }
}

/// How a document is indented.
struct JSONLayout: Sendable {
    var unit = "  "
    var newline = "\n"
}

struct JSONDocument: ConfigDocument {
    private(set) var bytes: [UInt8]
    private var root: Node

    /// Comments and trailing commas, as in JSONC, are a syntax error unless allowed.
    let allowsComments: Bool

    init(_ text: String, allowsComments: Bool) throws(ConfigDocumentError) {
        bytes = Array(text.utf8)
        self.allowsComments = allowsComments
        root = try Parser.parse(bytes, allowsComments: allowsComments)
    }

    var text: String { String(decoding: bytes, as: UTF8.self) }

    // MARK: - Reading

    func value(at path: [String]) -> ConfigValue? {
        var node = root
        for key in path {
            guard case .object(let members) = node.kind, let member = members.last(where: { $0.key == key })
            else { return nil }
            node = member.value
        }
        return value(of: node)
    }

    private func value(of node: Node) -> ConfigValue {
        switch node.kind {
        case .object(let members): .object(members.map { .init($0.key, value(of: $0.value)) })
        case .array(let elements): .array(elements.map(value(of:)))
        case .string(let string): .string(string)
        case .literal: .literal(String(decoding: bytes[node.range], as: UTF8.self))
        }
    }

    // MARK: - Editing

    mutating func set(_ value: ConfigValue, at path: [String]) throws(ConfigDocumentError) {
        var node = root
        guard case .object = node.kind else { throw .notAnObject(path: []) }
        for (depth, key) in path.enumerated() {
            guard case .object(let members) = node.kind else {
                throw .notAnObject(path: Array(path[..<depth]))
            }
            guard let member = members.last(where: { $0.key == key }) else {
                insert(value, at: path[depth...], into: node, isRoot: depth == 0)
                return try reparse()
            }
            node = member.value
            if depth == path.count - 1 {
                let isOnOneLine = !bytes[member.range].contains(.newline)
                let text =
                    isOnOneLine && !startsLine(member)
                    ? value.compact : value.pretty(layout, indent: indent(at: member.range.lowerBound))
                bytes.replaceSubrange(node.range, with: text.utf8)
                return try reparse()
            }
        }
    }

    mutating func replace(_ value: ConfigValue, at path: [String]) throws(ConfigDocumentError) {
        if find(path) != nil { try set(value, at: path) }
    }

    /// Also removes the objects on the way that ``set(_:at:)`` created.
    mutating func remove(at path: [String]) throws(ConfigDocumentError) {
        guard let (parent, member) = find(path) else { return }
        guard case .object(let siblings) = parent.kind else { return }
        // `insert` leaves space after the brace of an object it creates, and none in one it found.
        let hasSpace = bytes[parent.range.lowerBound + 1].isJSONWhitespace
        if siblings.count == 1, path.count > 1, hasSpace { return try remove(at: path.dropLast()) }

        let start = whitespaceStart(before: member.range.lowerBound)
        if let comma = member.comma {
            bytes.removeSubrange(start...comma)
        } else {
            bytes.removeSubrange(start..<member.range.upperBound)
            if let comma = siblings.dropLast().last?.comma { bytes.remove(at: comma) }
        }
        try reparse()
        if path.count == 1, case .object(let members) = root.kind, members.isEmpty {
            // The line break that `insert` adds to an object on one line.
            let inside = (root.range.lowerBound + 1)..<(root.range.upperBound - 1)
            let newline = Array(layout.newline.utf8)
            if bytes[inside].starts(with: newline), bytes[inside].count(where: { $0 == .newline }) == 1 {
                bytes.removeSubrange(inside.prefix(newline.count))
            }
            try reparse()
        }
    }

    private func find(_ path: [String]) -> (parent: Node, member: Member)? {
        var parent = root
        for (depth, key) in path.enumerated() {
            guard case .object(let members) = parent.kind, let member = members.last(where: { $0.key == key })
            else { return nil }
            if depth == path.count - 1 { return (parent, member) }
            parent = member.value
        }
        return nil
    }

    /// Adds a member to `object`. A path longer than one key creates the objects in between.
    private mutating func insert(
        _ value: ConfigValue, at path: ArraySlice<String>, into object: Node, isRoot: Bool
    ) {
        guard case .object(let members) = object.kind, let key = path.first else { return }
        let open = object.range.lowerBound
        let close = object.range.upperBound - 1
        let isMultiline = bytes[open...close].contains(.newline)
        let inner = path.dropFirst().reversed()
        let new = ConfigValue.Member(key, inner.reduce(value) { .object([.init($1, $0)]) })
        let compact =
            "\(ConfigValue.quote(key)):"
            + inner.reduce(value.compact) { "{ \(ConfigValue.quote($1)):\($0)}" }

        guard let last = members.last else {
            guard isRoot else {
                bytes.insert(contentsOf: compact.utf8, at: open + 1)
                return
            }
            let member = layout.newline + layout.unit + pretty(new, indent: layout.unit)
            let end = isMultiline ? "" : layout.newline
            bytes.insert(contentsOf: (member + end).utf8, at: open + 1)
            return
        }
        guard isMultiline else {
            if let comma = last.comma {
                bytes.insert(contentsOf: (compact + ",").utf8, at: comma + 1)
            } else {
                bytes.insert(contentsOf: ("," + compact).utf8, at: last.range.upperBound)
            }
            return
        }
        // After the comments that follow the last member, not between it and them.
        let indent = startsLine(last) ? indent(at: last.range.lowerBound) : indent(at: close) + layout.unit
        let end = max(whitespaceStart(before: close), (last.comma ?? last.range.upperBound - 1) + 1)
        let member = layout.newline + indent + pretty(new, indent: indent)
        bytes.insert(contentsOf: (member + (last.comma == nil ? "" : ",")).utf8, at: end)
        if last.comma == nil { bytes.insert(UInt8(ascii: ","), at: last.range.upperBound) }
    }

    private func pretty(_ member: ConfigValue.Member, indent: String) -> String {
        "\(ConfigValue.quote(member.key)): \(member.value.pretty(layout, indent: indent))"
    }

    private mutating func reparse() throws(ConfigDocumentError) {
        root = try Parser.parse(bytes, allowsComments: allowsComments)
    }

    // MARK: - Layout

    private var layout: JSONLayout {
        var layout = JSONLayout()
        if bytes.firstRange(of: Array("\r\n".utf8)) != nil { layout.newline = "\r\n" }
        if case .object(let members) = root.kind, let first = members.first, startsLine(first) {
            let indent = indent(at: first.range.lowerBound)
            if !indent.isEmpty { layout.unit = indent }
        }
        return layout
    }

    private func startsLine(_ member: Member) -> Bool {
        let start = whitespaceStart(before: member.range.lowerBound)
        return bytes[start..<member.range.lowerBound].contains(.newline)
    }

    /// The whitespace at the start of the line that `index` is on.
    private func indent(at index: Int) -> String {
        let lineStart = bytes[..<index].lastIndex(of: .newline).map { $0 + 1 } ?? 0
        let indent = bytes[lineStart...].prefix { $0 == UInt8(ascii: " ") || $0 == UInt8(ascii: "\t") }
        return String(decoding: indent, as: UTF8.self)
    }

    private func whitespaceStart(before index: Int) -> Int {
        bytes[..<index].lastIndex { !$0.isJSONWhitespace }.map { $0 + 1 } ?? 0
    }

    // MARK: - Nodes

    fileprivate struct Node {
        enum Kind {
            case object([Member])
            case array([Node])
            case string(String)
            /// A number, `true`, `false` or `null`.
            case literal
        }
        var kind: Kind
        var range: Range<Int>
    }

    fileprivate struct Member {
        var key: String
        var value: Node
        /// From the key to the end of the value.
        var range: Range<Int>
        /// Where the comma after the value is.
        var comma: Int?
    }
}

extension UInt8 {
    fileprivate static let newline = UInt8(ascii: "\n")
    fileprivate var isJSONWhitespace: Bool { self == 0x20 || self == 0x0A || self == 0x0D || self == 0x09 }
}

private struct Parser {
    private let bytes: [UInt8]
    private let allowsComments: Bool
    private var index = 0
    private var depth = 0

    static func parse(
        _ bytes: [UInt8], allowsComments: Bool
    ) throws(ConfigDocumentError) -> JSONDocument.Node {
        var parser = Parser(bytes: bytes, allowsComments: allowsComments)
        try parser.skipSpace()
        let node = try parser.value()
        try parser.skipSpace()
        guard parser.index == bytes.count else { throw parser.error }
        return node
    }

    private init(bytes: [UInt8], allowsComments: Bool) {
        self.bytes = bytes
        self.allowsComments = allowsComments
    }

    private var error: ConfigDocumentError {
        .syntax(line: bytes[..<min(index, bytes.count)].count { $0 == .newline } + 1)
    }

    private var next: UInt8? { index < bytes.count ? bytes[index] : nil }

    private mutating func take(_ character: Unicode.Scalar) -> Bool {
        guard next == UInt8(ascii: character) else { return false }
        index += 1
        return true
    }

    private mutating func skipSpace() throws(ConfigDocumentError) {
        while let byte = next {
            if byte.isJSONWhitespace {
                index += 1
            } else if allowsComments, byte == UInt8(ascii: "/"), index + 1 < bytes.count {
                switch bytes[index + 1] {
                case UInt8(ascii: "/"):
                    index = bytes[index...].firstIndex(of: .newline) ?? bytes.count
                case UInt8(ascii: "*"):
                    guard let end = bytes[(index + 2)...].firstRange(of: Array("*/".utf8)) else { throw error }
                    index = end.upperBound
                default: throw error
                }
            } else {
                return
            }
        }
    }

    private mutating func value() throws(ConfigDocumentError) -> JSONDocument.Node {
        depth += 1
        defer { depth -= 1 }
        // Each level uses stack, and the threads of Swift concurrency have little.
        guard depth <= 100 else { throw error }
        let start = index
        let kind: JSONDocument.Node.Kind
        switch next {
        case UInt8(ascii: "{"): kind = .object(try members())
        case UInt8(ascii: "["): kind = .array(try elements())
        case UInt8(ascii: "\""): kind = .string(try string())
        default:
            try literal()
            kind = .literal
        }
        return .init(kind: kind, range: start..<index)
    }

    private mutating func members() throws(ConfigDocumentError) -> [JSONDocument.Member] {
        index += 1
        var members: [JSONDocument.Member] = []
        while true {
            try skipSpace()
            if take("}") {
                if members.last?.comma != nil, !allowsComments { throw error }
                return members
            }
            if let last = members.last, last.comma == nil { throw error }
            let start = index
            guard next == UInt8(ascii: "\"") else { throw error }
            let key = try string()
            try skipSpace()
            guard take(":") else { throw error }
            try skipSpace()
            let value = try value()
            var member = JSONDocument.Member(
                key: key, value: value, range: start..<value.range.upperBound, comma: nil)
            try skipSpace()
            if next == UInt8(ascii: ",") {
                member.comma = index
                index += 1
            }
            members.append(member)
        }
    }

    private mutating func elements() throws(ConfigDocumentError) -> [JSONDocument.Node] {
        index += 1
        var elements: [JSONDocument.Node] = []
        var hasComma = true
        while true {
            try skipSpace()
            if take("]") {
                if hasComma, !elements.isEmpty, !allowsComments { throw error }
                return elements
            }
            guard hasComma else { throw error }
            elements.append(try value())
            try skipSpace()
            hasComma = take(",")
        }
    }

    private mutating func string() throws(ConfigDocumentError) -> String {
        let start = index
        index += 1
        while let byte = next {
            index += 1
            switch byte {
            case UInt8(ascii: "\\"): index += 1
            case UInt8(ascii: "\""):
                // Foundation checks the escapes.
                guard
                    let string = try? JSONDecoder().decode(String.self, from: Data(bytes[start..<index]))
                else { throw error }
                return string
            case ..<0x20: throw error
            default: break
            }
        }
        throw error
    }

    private mutating func literal() throws(ConfigDocumentError) {
        let start = index
        while let byte = next, byte.isLiteralCharacter { index += 1 }
        let text = String(decoding: bytes[start..<index], as: UTF8.self)
        guard ["true", "false", "null"].contains(text)
            || text.wholeMatch(of: /-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+\-]?[0-9]+)?/) != nil
        else {
            index = start
            throw error
        }
    }
}

extension UInt8 {
    fileprivate var isLiteralCharacter: Bool {
        switch self {
        case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
            UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "+"), UInt8(ascii: "."):
            true
        default: false
        }
    }
}
