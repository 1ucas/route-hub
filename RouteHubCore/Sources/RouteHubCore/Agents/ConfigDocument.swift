import Foundation

/// A config that is edited in place: every byte outside the edit stays as it was.
///
/// Decoding and encoding the file would lose the order of the keys, the formatting, the
/// comments, and the exact form of numbers.
protocol ConfigDocument {
    var text: String { get }

    func value(at path: [String]) -> ConfigValue?

    /// Sets the object at `path`, and creates the ones on the way that are missing.
    mutating func set(_ value: ConfigValue, at path: [String]) throws(ConfigDocumentError)

    /// Replaces a value that exists. Without one, nothing changes.
    mutating func replace(_ value: ConfigValue, at path: [String]) throws(ConfigDocumentError)

    /// Removes the value at `path`, so that setting and removing leaves the text as it was.
    mutating func remove(at path: [String]) throws(ConfigDocumentError)
}

enum ConfigFormat: Sendable {
    case json
    /// JSON with comments and trailing commas.
    case jsonc
    case toml
    case yaml

    /// A blank file is one without settings.
    func document(_ text: String) throws(ConfigDocumentError) -> any ConfigDocument {
        let isBlank = text.allSatisfy(\.isWhitespace)
        return switch self {
        case .json: try JSONDocument(isBlank ? "{}\n" : text, allowsComments: false)
        case .jsonc: try JSONDocument(isBlank ? "{}\n" : text, allowsComments: true)
        case .toml: try TOMLDocument(isBlank ? "" : text)
        case .yaml: try YAMLDocument(text)
        }
    }
}

enum ConfigDocumentError: Error, Equatable {
    case syntax(line: Int)
    case unsupportedYAML(line: Int)
    /// Something other than an object is where the path goes through.
    case notAnObject(path: [String])
}

/// A value in a config. Keeps the order of the keys.
enum ConfigValue: Hashable, Sendable {
    case string(String)
    /// A number, a boolean, a date or a null, as it is written.
    case literal(String)
    case array([ConfigValue])
    case object([Member])

    struct Member: Hashable, Sendable {
        let key: String
        let value: ConfigValue
        init(_ key: String, _ value: ConfigValue) {
            self.key = key
            self.value = value
        }
    }

    /// The value of a member. With a repeated key, the last one counts.
    subscript(key: String) -> ConfigValue? {
        guard case .object(let members) = self else { return nil }
        return members.last { $0.key == key }?.value
    }

    /// The string in quotes, with the escapes that JSON and TOML share.
    static func quote(_ string: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        // Encoding a String cannot fail.
        return String(decoding: try! encoder.encode(string), as: UTF8.self)
            .replacing("\u{7F}", with: "\\u007F")
    }
}
