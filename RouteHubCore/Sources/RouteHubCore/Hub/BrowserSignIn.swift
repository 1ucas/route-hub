import Foundation
import MCP
import Network
import Synchronization

/// Whether an MCP may open the browser now.
///
/// The SDK starts a sign-in on any 401, also one in the background. The gate is open only
/// after the user clicked Connect.
final class SignInGate: Sendable {
    private struct State {
        var isOpen = false
        var didPresent = false
        var pending: Task<URL, any Error>?
    }
    private let state = Mutex(State())

    var isOpen: Bool { state.withLock { $0.isOpen } }
    /// Whether the browser was opened since the gate was last opened.
    var didPresent: Bool { state.withLock { $0.didPresent } }

    func open() { state.withLock { $0 = State(isOpen: true) } }

    /// Ends the sign-in in progress, if any, and returns once its port is free again.
    func close() async {
        let pending = state.withLock { state in
            state.isOpen = false
            return state.pending
        }
        pending?.cancel()
        _ = await pending?.result
    }

    /// Runs a sign-in that ``close()`` can end. Cancelling the connection is not enough: the SDK
    /// finishes a sign-in it has started.
    func present(_ signIn: @escaping @Sendable () async throws -> URL) async throws -> URL {
        let task = try state.withLock { state in
            guard state.isOpen else { throw SignInRequired() }
            let task = Task { try await signIn() }
            state.didPresent = true
            state.pending = task
            return task
        }
        defer { state.withLock { $0.pending = nil } }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }
}

/// The server wants a sign-in, and the user has not asked for one.
struct SignInRequired: Error {}

enum SignInError: LocalizedError, Equatable {
    case portInUse(UInt16)
    case browserUnavailable
    case timedOut

    var errorDescription: String? {
        switch self {
        case .portInUse(let port):
            "Port \(port), which receives the sign-in, is in use by another app."
        case .browserUnavailable: "The browser could not be opened."
        case .timedOut: "The sign-in was not completed in time."
        }
    }
}

/// Opens the authorization page and waits for the browser to come back.
struct BrowserSignIn: OAuthAuthorizationDelegate {
    let gate: SignInGate
    let timeout: Duration
    let openBrowser: @Sendable (URL) async -> Bool

    func presentAuthorizationURL(_ url: URL, redirectURI: URL) async throws -> URL {
        let expectedState = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "state" }?.value
        let callback = LoopbackCallback(redirectURI: redirectURI, state: expectedState)
        return try await gate.present {
            do {
                return try await Client.withTimeout(timeout) {
                    try await callback.receive {
                        guard await openBrowser(url) else { throw SignInError.browserUnavailable }
                    }
                }
            } catch is RequestTimeoutError {
                throw SignInError.timedOut
            }
        }
    }
}

/// A web server on 127.0.0.1 that lives for one sign-in and answers one address.
private struct LoopbackCallback {
    let redirectURI: URL
    let state: String?

    private static let queue = DispatchQueue(label: "routehub.sign-in")
    private static let maximumRequestLine = 16 * 1024

    private enum Event {
        case ready
        case redirect(URL)
    }

    /// Listens, runs `onReady`, and returns the redirect URL the browser requested.
    func receive(onReady: @escaping @Sendable () async throws -> Void) async throws -> URL {
        let port = UInt16(redirectURI.port ?? 80)
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(
            host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)
        let listener = try NWListener(using: parameters)

        let (events, continuation) = AsyncThrowingStream<Event, any Error>.makeStream()
        let (released, release) = AsyncStream<Never>.makeStream()
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: continuation.yield(.ready)
            case .failed(.posix(.EADDRINUSE)), .waiting(.posix(.EADDRINUSE)):
                continuation.finish(throwing: SignInError.portInUse(port))
            case .failed(let error): continuation.finish(throwing: error)
            case .cancelled: release.finish()
            default: break
            }
        }
        listener.newConnectionHandler = { connection in
            connection.start(queue: Self.queue)
            read(connection, received: Data()) { continuation.yield(.redirect($0)) }
        }
        listener.start(queue: Self.queue)

        let result: Result<URL, any Error>
        do {
            result = .success(try await redirect(from: events, onReady: onReady))
        } catch {
            result = .failure(error)
        }
        listener.cancel()
        // In a task of its own, because this one may be cancelled. The next sign-in needs the port.
        await Task { for await _ in released {} }.value
        return try result.get()
    }

    private func redirect(
        from events: AsyncThrowingStream<Event, any Error>, onReady: () async throws -> Void
    ) async throws -> URL {
        for try await event in events {
            switch event {
            case .ready: try await onReady()
            case .redirect(let url): return url
            }
        }
        throw CancellationError()
    }

    private func read(
        _ connection: NWConnection, received: Data, onRedirect: @escaping @Sendable (URL) -> Void
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: Self.maximumRequestLine) {
            data, _, isComplete, error in
            let received = received + (data ?? Data())
            guard let end = received.firstRange(of: Data("\r\n".utf8)) else {
                if isComplete || error != nil || received.count > Self.maximumRequestLine {
                    connection.cancel()
                } else {
                    read(connection, received: received, onRedirect: onRedirect)
                }
                return
            }
            let line = String(decoding: received[..<end.lowerBound], as: UTF8.self)
            let redirect = redirect(in: line)
            respond(on: connection, isRedirect: redirect != nil)
            if let redirect { onRedirect(redirect) }
        }
    }

    /// The redirect URL in a request line such as `GET /callback?code=… HTTP/1.1`.
    ///
    /// A request without the `state` of this sign-in is ignored: any web page can send a
    /// request to this port.
    private func redirect(in requestLine: String) -> URL? {
        let parts = requestLine.split(separator: " ")
        guard parts.count == 3, parts[0] == "GET",
            let target = URLComponents(string: String(parts[1])), target.path == redirectURI.path(),
            target.queryItems?.first(where: { $0.name == "state" })?.value == state,
            var components = URLComponents(url: redirectURI, resolvingAgainstBaseURL: false)
        else { return nil }
        components.percentEncodedQuery = target.percentEncodedQuery
        return components.url
    }

    private func respond(on connection: NWConnection, isRedirect: Bool) {
        let message =
            isRedirect ? "You can close this tab and go back to RouteHub." : "There is nothing here."
        let style =
            ":root{color-scheme:light dark}"
            + "body{font:16px -apple-system,sans-serif;display:grid;place-items:center;height:90vh}"
        let body =
            "<!doctype html><html lang=\"en\"><meta charset=\"utf-8\"><title>RouteHub</title>"
            + "<style>\(style)</style><p>\(message)</p></html>"
        let head = [
            "HTTP/1.1 \(isRedirect ? "200 OK" : "404 Not Found")",
            "Content-Type: text/html; charset=utf-8",
            "Content-Length: \(body.utf8.count)",
            "Cache-Control: no-store",
            "Connection: close",
        ].joined(separator: "\r\n")
        connection.send(
            content: Data((head + "\r\n\r\n" + body).utf8),
            completion: .contentProcessed { _ in connection.cancel() })
    }
}
