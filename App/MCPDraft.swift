import Foundation
import RouteHubCore

/// An MCP as the user types it, for the form that adds or edits one.
struct MCPDraft: Equatable {
    enum Kind: Hashable {
        case oauth, headers, command
    }

    /// A header or an environment variable. The value of an existing one is never shown.
    struct Secret: Identifiable, Equatable {
        let id = UUID()
        var name = ""
        var value = ""
        var isStored = false
    }

    /// Nil for a new MCP.
    let editing: MCPDefinition?
    var id = ""
    var kind = Kind.oauth
    var url = ""
    var clientID = ""
    var command = ""
    var headers = [Secret(name: "Authorization")]
    var environment: [Secret] = []

    init() { editing = nil }

    init(editing definition: MCPDefinition) {
        editing = definition
        id = definition.id
        func stored(_ names: [String]) -> [Secret] { names.map { Secret(name: $0, isStored: true) } }
        switch definition.connection {
        case .oauth(let url, let clientID):
            self.url = url.absoluteString
            self.clientID = clientID ?? ""
        case .headers(let url, let names):
            kind = .headers
            self.url = url.absoluteString
            headers = stored(names)
        case .command(let executable, let arguments, let names):
            kind = .command
            command = ShellWords.join([executable] + arguments)
            environment = stored(names)
        }
    }

    /// Marks the values that have to be entered again. A copy of the app without the Keychain
    /// forgets them when it quits.
    mutating func keepStored(_ names: Set<String>) {
        for index in headers.indices where !names.contains(headers[index].name) {
            headers[index].isStored = false
        }
        for index in environment.indices where !names.contains(environment[index].name) {
            environment[index].isStored = false
        }
    }

    /// The definition and the values to store. Throws what the user has to correct.
    func result() throws -> (definition: MCPDefinition, secrets: [String: String]) {
        // In the order of the form, so the first problem reported is the first one on screen.
        try MCPDefinition.validate(id: trim(id))
        let values =
            switch kind {
            case .oauth: [Secret]()
            case .headers: headers
            case .command: environment
            }
        let definition = MCPDefinition(
            id: trim(id), isEnabled: editing?.isEnabled ?? true,
            connection: try connection(names: values.map { trim($0.name) }),
            cacheLimits: editing?.cacheLimits ?? [:], disabledTools: editing?.disabledTools ?? [],
            disabledAgents: editing?.disabledAgents ?? [])
        try definition.validate()
        if let missing = values.first(where: { $0.value.isEmpty && !$0.isStored }) {
            throw Problem(message: "Enter a value for “\(missing.name)”.")
        }
        let secrets = Dictionary(
            uniqueKeysWithValues: values.filter { !$0.value.isEmpty }.map { (trim($0.name), $0.value) })
        return (definition, secrets)
    }

    private func connection(names: [String]) throws -> MCPDefinition.Connection {
        switch kind {
        case .oauth:
            return .oauth(url: try parsedURL, clientID: trim(clientID).isEmpty ? nil : trim(clientID))
        case .headers:
            guard !names.isEmpty else {
                throw Problem(message: "Add a header, or choose Sign-in for a server without an API key.")
            }
            return .headers(url: try parsedURL, names: names)
        case .command:
            guard let words = ShellWords.split(command) else {
                throw Problem(message: "A quote in the command is not closed.")
            }
            guard let executable = words.first else { throw DefinitionError.missingCommand }
            return .command(
                executable: executable, arguments: Array(words.dropFirst()), environmentNames: names)
        }
    }

    private var parsedURL: URL {
        get throws {
            guard let url = URL(string: trim(url)) else { throw DefinitionError.invalidURL }
            return url
        }
    }

    private func trim(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    struct Problem: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
}
