import Foundation
import Yams

/// Edits Hermes' mcp_servers mapping in place. Yams supplies the structure and source
/// positions. Re-encoding the full document would discard comments and change unrelated values.
struct YAMLDocument: ConfigDocument {
    private(set) var text: String
    private let root: Node.Mapping?
    private let servers: ConfigValue?

    init(_ text: String) throws(ConfigDocumentError) {
        self.text = text
        guard !text.contains("\r"), !text.contains("\u{85}"), !text.contains("\u{2028}"),
            !text.contains("\u{2029}"), !(text.contains("\r\n") && text.contains("\n"))
        else { throw .unsupportedYAML(line: 1) }
        let parser: Yams.Parser
        let node: Node?
        do {
            parser = try Yams.Parser(yaml: text)
            node = try parser.singleRoot()
        } catch let error as YamlError {
            switch error {
            case .parser(_, _, let mark, _), .scanner(_, _, let mark, _), .composer(_, _, let mark, _):
                throw .syntax(line: mark.line)
            case .duplicatedKeysInMapping(_, let context): throw .syntax(line: context.mark.line)
            default: throw .syntax(line: 1)
            }
        } catch {
            throw .syntax(line: 1)
        }

        // Parser retains the anchors. An alias points at the original source position, which
        // can be in another section. Never follow one to edit someone else's settings.
        defer { withExtendedLifetime(parser) {} }
        guard let node, !(node.tag == Tag(.null) && node.scalar?.string == "") else {
            root = nil
            servers = nil
            return
        }
        guard let mapping = node.mapping else { throw .notAnObject(path: []) }
        root = mapping
        try Self.checkKeys(mapping)
        let section = mapping.first { $0.key.string == "mcp_servers" }?.value
        if let section, section.tag != Tag(.null) {
            guard section.mapping != nil else { throw .notAnObject(path: ["mcp_servers"]) }
            servers = try Self.convert(section)
        } else {
            servers = nil
        }
    }

    private static func checkKeys(_ mapping: Node.Mapping) throws(ConfigDocumentError) {
        for (key, _) in mapping {
            guard key.anchor == nil, key.scalar != nil, key.string != "<<", key.tag == Tag(.str)
            else { throw .unsupportedYAML(line: key.mark?.line ?? 1) }
        }
    }

    private static func convert(_ node: Node, depth: Int = 0) throws(ConfigDocumentError) -> ConfigValue {
        guard node.anchor == nil, depth < 64 else { throw .unsupportedYAML(line: node.mark?.line ?? 1) }
        switch node {
        case .mapping(let mapping):
            try checkKeys(mapping)
            var members: [ConfigValue.Member] = []
            for (key, value) in mapping {
                members.append(.init(key.scalar!.string, try convert(value, depth: depth + 1)))
            }
            return .object(members)
        case .sequence(let sequence):
            var values: [ConfigValue] = []
            for value in sequence { values.append(try convert(value, depth: depth + 1)) }
            return .array(values)
        case .scalar(let scalar):
            if node.tag == Tag(.str) { return .string(scalar.string) }
            if node.tag == Tag(.bool), let bool = node.bool { return .literal(String(bool)) }
            return .literal(scalar.string)
        case .alias: throw .unsupportedYAML(line: node.mark?.line ?? 1)
        }
    }

    func value(at path: [String]) -> ConfigValue? {
        guard path.first == "mcp_servers" else { return nil }
        return path.dropFirst().reduce(servers) { $0?[$1] }
    }

    mutating func set(_ value: ConfigValue, at path: [String]) throws(ConfigDocumentError) {
        try edit(path, to: value)
    }

    mutating func replace(_ value: ConfigValue, at path: [String]) throws(ConfigDocumentError) {
        if self.value(at: path) != nil { try edit(path, to: value) }
    }

    mutating func remove(at path: [String]) throws(ConfigDocumentError) {
        if value(at: path) != nil { try edit(path, to: nil) }
    }

    private var newline: String { text.contains("\r\n") ? "\r\n" : "\n" }

    /// Insert before the first key, so the last value (possibly a block scalar) stays intact.
    private mutating func edit(_ path: [String], to replacement: ConfigValue?) throws(ConfigDocumentError) {
        guard path.first == "mcp_servers", path.count >= 2 else { throw .notAnObject(path: path) }
        let lines = text.components(separatedBy: newline)
        var changed = lines
        let end = lines.firstIndex { $0 == "..." || $0.hasPrefix("... ") } ?? lines.count
        if let root {
            try patch(root, path: path[...], end: end, replacement: replacement, lines: &changed)
        } else if let replacement {
            let entry = Self.entry(path[...], replacement, indent: 0, newline: newline)
            if text.isEmpty { changed = [entry, ""] }
            else { changed.insert(entry, at: 0) }
        }
        let result = try Self(changed.joined(separator: newline))
        guard result.value(at: path) == replacement else { throw .unsupportedYAML(line: 1) }
        self = result
    }

    private static func entry(
        _ path: ArraySlice<String>, _ value: ConfigValue, indent: Int, newline: String
    ) -> String {
        let prefix = String(repeating: " ", count: indent)
        let name = prefix + path.first! + ":"
        if path.count > 1 {
            return name + newline + entry(path.dropFirst(), value, indent: indent + 2, newline: newline)
        }
        if case .object(let members) = value {
            return name + members.map { newline + prefix + "  " + $0.key + ": " + $0.value.compact }.joined()
        }
        return name + " " + value.compact
    }

    private func patch(
        _ parent: Node.Mapping, path: ArraySlice<String>, end: Int, replacement: ConfigValue?,
        lines: inout [String]
    ) throws(ConfigDocumentError) {
        let index = parent.firstIndex { $0.key.string == path.first }
        guard let first = parent.first?.key.mark else {
            // Empty flow map, including a fresh config containing just {}.
            guard let mark = parent.mark, let replacement else { throw .unsupportedYAML(line: 1) }
            let line = mark.line - 1
            guard lines.indices.contains(line) else { throw .unsupportedYAML(line: mark.line) }
            let before = String(lines[line].unicodeScalars.prefix(mark.column - 1))
            let rest = lines[line].dropFirst(before.count)
            guard rest.hasPrefix("{"), let close = rest.firstIndex(of: "}") else {
                throw .unsupportedYAML(line: mark.line)
            }
            let field = Self.flowEntry(path, replacement)
            lines[line] = before + "{" + field + rest[close...]
            return
        }
        guard !Self.isFlow(parent, lines: lines) else {
            try patchFlow(parent, path: path, index: index, replacement: replacement, lines: &lines)
            return
        }
        let indent = first.column - 1
        guard let index, let mark = parent[index].key.mark else {
            guard let replacement else { return }
            lines.insert(Self.entry(path, replacement, indent: indent, newline: newline), at: first.line - 1)
            return
        }
        let start = mark.line - 1
        var limit = index + 1 < parent.count ? (parent[index + 1].key.mark?.line ?? 1) - 1 : end
        guard start >= 0, start < limit, limit <= lines.count,
            lines[start].prefix(indent).allSatisfy({ $0 == " " })
        else { throw .unsupportedYAML(line: mark.line) }
        while limit > start + 1 {
            let trimmed = lines[limit - 1].trimmingCharacters(in: .whitespaces)
            guard trimmed.isEmpty || trimmed.hasPrefix("#") else { break }
            limit -= 1
        }
        let child = parent[index].value
        if path.count > 1, let mapping = child.mapping {
            // Remove the section too when removing the sole server from a block mapping.
            if !(replacement == nil && path.count == 2 && mapping.count == 1 && !Self.isFlow(mapping, lines: lines)) {
                try patch(mapping, path: path.dropFirst(), end: limit, replacement: replacement, lines: &lines)
                return
            }
        } else if path.count > 1, child.tag != Tag(.null) {
            throw .notAnObject(path: [String(path.first!)])
        }
        if let replacement {
            lines.replaceSubrange(start..<limit, with: [Self.entry(path, replacement, indent: indent, newline: newline)])
        } else {
            lines.removeSubrange(start..<limit)
        }
    }

    // Yams can report .any for the mapping style. Read the opening token at the parser mark.
    private static func isFlow(_ mapping: Node.Mapping, lines: [String]) -> Bool {
        guard let mark = mapping.mark, lines.indices.contains(mark.line - 1) else { return false }
        return lines[mark.line - 1].unicodeScalars.dropFirst(mark.column - 1).first == "{"
    }

    /// One-line flow mappings use JSON-compatible values. Keep neighboring entries verbatim.
    private static func flowEntry(_ path: ArraySlice<String>, _ value: ConfigValue) -> String {
        let field = path.first! + ": "
        if path.count == 1 { return field + value.compact }
        return field + "{" + flowEntry(path.dropFirst(), value) + "}"
    }

    private func patchFlow(
        _ parent: Node.Mapping, path: ArraySlice<String>, index: Int?, replacement: ConfigValue?,
        lines: inout [String]
    ) throws(ConfigDocumentError) {
        guard let mark = parent.mark, parent.allSatisfy({ $0.key.mark?.line == mark.line })
        else { throw .unsupportedYAML(line: parent.mark?.line ?? 1) }
        let line = mark.line - 1
        let source = lines[line].unicodeScalars
        guard let open = source.index(source.startIndex, offsetBy: mark.column - 1, limitedBy: source.endIndex),
            open < source.endIndex, source[open] == "{"
        else { throw .unsupportedYAML(line: mark.line) }
        if let index, path.count > 1, let child = parent[index].value.mapping,
            !(replacement == nil && path.count == 2 && child.count == 1) {
            try patch(child, path: path.dropFirst(), end: mark.line, replacement: replacement, lines: &lines)
            return
        }
        guard let index else {
            if let replacement {
                lines[line].insert(contentsOf: Self.flowEntry(path, replacement) + ", ", at: source.index(after: open))
            }
            return
        }
        let start = source.index(source.startIndex, offsetBy: parent[index].key.mark!.column - 1)
        // Find the end by parsing each candidate. This also handles quoted commas and braces.
        for end in source[start...].indices where source[end] == "," || source[end] == "}" {
            let field = String(source[start..<end])
            guard let parsed = try? Yams.compose(yaml: "{" + field + "}"),
                parsed.mapping?.first?.value == parent[index].value else { continue }
            if let replacement {
                lines[line].replaceSubrange(start..<end, with: Self.flowEntry(path, replacement))
            } else if source[end] == "," {
                var next = source.index(after: end)
                while next < source.endIndex, source[next] == " " { next = source.index(after: next) }
                lines[line].removeSubrange(start..<next)
            } else {
                let previous = source[open..<start].lastIndex(of: ",") ?? start
                lines[line].removeSubrange(previous..<end)
            }
            return
        }
        throw .unsupportedYAML(line: mark.line)
    }
}
