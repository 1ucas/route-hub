import Foundation
import MCP

/// Why an MCP is not working, in the terms the hub acts on.
enum UpstreamFailure: Error {
    /// Only a sign-in in the browser helps. The detail says why the last one failed.
    case needsSignIn(detail: String?)
    /// Trying again gives the same result until the user changes something.
    case permanent(String, ConnectionHealth.Issue = .configuration)
    /// Worth another try later.
    case temporary(String, ConnectionHealth.Issue = .other)

    init(_ error: any Error, connection: MCPDefinition.Connection) {
        if let failure = error as? UpstreamFailure {
            self = failure
            return
        }
        let cause = Self.cause(of: error)
        switch cause {
        case is SignInRequired:
            self = .needsSignIn(detail: nil)
        case let error as SignInError:
            self = .needsSignIn(detail: error.localizedDescription)
        case let error as OAuthAuthorizationError:
            self = Self.authorization(error)
        case let error as HTTPStatusError where [401, 403].contains(error.statusCode):
            if case .oauth = connection {
                self = .needsSignIn(
                    detail: error.statusCode == 403 ? "This account has no access (HTTP 403)." : nil)
            } else {
                // Not tried again: repeated failures can lock an account.
                self = .permanent(
                    "The server rejected the credentials (HTTP \(error.statusCode)). Edit the MCP to check its headers.",
                    .credentials)
            }
        case let error as HTTPStatusError where error.statusCode == 404 && !error.isSessionExpired:
            // Tried again: a server that is being deployed says this too.
            self = .temporary("There is no MCP at this URL (HTTP 404). Check the server address.", .configuration)
        case is CredentialRedirectError:
            self = .permanent(cause.localizedDescription)
        case let error as URLError where [
            .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
            .networkConnectionLost, .timedOut, .dataNotAllowed,
        ].contains(error.code):
            self = .temporary(error.localizedDescription, .network)
        case is RequestTimeoutError:
            self = .temporary("The MCP did not answer in time.")
        case MCPError.connectionClosed:
            self = .temporary("The MCP closed the connection.")
        default:
            self = .temporary(cause.localizedDescription)
        }
    }

    private static func authorization(_ error: OAuthAuthorizationError) -> UpstreamFailure {
        switch error.code {
        case .tokenRequestFailed where error.statusCode == nil || error.statusCode == 408
            || error.statusCode == 429 || (error.statusCode ?? 0) >= 500:
            .temporary("The sign-in server could not renew the token. Try again later.", .network)
        case .metadataUnavailable:
            // A network problem: it says nothing about the account.
            .temporary("The sign-in server could not be reached.", .network)
        case .registrationInformationRequired, .registrationRequestFailed,
            .registrationResponseInvalid:
            .needsSignIn(
                detail: "This server does not register apps by itself. Edit the MCP and enter a client ID.")
        case .authorizationRequestFailed where error.oauthError == "access_denied":
            .needsSignIn(detail: "The sign-in was cancelled in the browser.")
        default:
            .needsSignIn(detail: error.localizedDescription)
        }
    }

    /// Whether the call failed on the way, instead of being answered by the MCP.
    static func isTransportFailure(_ error: any Error) -> Bool {
        switch error {
        case MCPError.connectionClosed, MCPError.transportError, MCPError.notConnected: true
        case is MCPError, is ResultDecodingError: false
        default: true
        }
    }

    static func cause(of error: any Error) -> any Error {
        if case MCPError.transportError(let underlying) = error { return cause(of: underlying) }
        // URLSession wraps errors that a URLProtocol reports.
        if let error = error as NSError?, error.domain == String(reflecting: CredentialRedirectError.self) {
            return CredentialRedirectError()
        }
        return error
    }
}

/// Removes secret values from text the app shows, such as errors and the output of local MCPs.
struct Redactor: Sendable {
    private let secrets: [String]

    init(_ secrets: some Sequence<String>) {
        // Short values, such as "1" or "true", are not secrets and would blank out normal text.
        // Longest first, for a secret that contains another.
        self.secrets = secrets.filter { $0.count >= 6 }.sorted { $0.count > $1.count }
    }

    func redact(_ text: String) -> String {
        secrets.reduce(text) { $0.replacingOccurrences(of: $1, with: "•••") }
    }
}
