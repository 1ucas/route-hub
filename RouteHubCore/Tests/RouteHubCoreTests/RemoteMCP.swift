import Foundation
import Network
import Synchronization

/// An HTTP server on 127.0.0.1, for one test.
final class HTTPServer: Sendable {
    struct Request: Sendable {
        var method: String
        var url: URLComponents
        var headers: [String: String]
        var body: Data

        func query(_ name: String) -> String? { url.queryItems?.first { $0.name == name }?.value }
        /// A field of a form-encoded body.
        func form(_ name: String) -> String? {
            var components = URLComponents()
            components.percentEncodedQuery = String(decoding: body, as: UTF8.self)
            return components.queryItems?.first { $0.name == name }?.value
        }
        var json: [String: Any] {
            (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:]
        }
    }

    struct Response: Sendable {
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()

        static func json(_ object: Any, status: Int = 200, headers: [String: String] = [:]) -> Response {
            Response(
                status: status,
                headers: headers.merging(["Content-Type": "application/json"]) { old, _ in old },
                body: try! JSONSerialization.data(withJSONObject: object))
        }
    }

    typealias Handler = @Sendable (Request) -> Response

    private let listener: NWListener
    private let queue = DispatchQueue(label: "test.http")
    let port: UInt16
    var url: URL { URL(string: "http://127.0.0.1:\(port)")! }

    init(port: UInt16 = 0, handler: @escaping Handler) async throws {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(
            host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)
        let listener = try NWListener(using: parameters)
        let queue = queue
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            Self.receive(on: connection, buffer: Data(), handler: handler)
        }
        let states = AsyncStream<NWListener.State> { continuation in
            listener.stateUpdateHandler = { continuation.yield($0) }
        }
        listener.start(queue: queue)
        loop: for await state in states {
            switch state {
            case .ready: break loop
            case .failed(let error): throw error
            default: continue
            }
        }
        self.listener = listener
        self.port = listener.port!.rawValue
    }

    func stop() { listener.cancel() }
    deinit { listener.cancel() }

    private static func receive(on connection: NWConnection, buffer: Data, handler: @escaping Handler) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, isComplete, error in
            let buffer = buffer + (data ?? Data())
            if let request = parse(buffer) {
                let response = handler(request)
                var head = "HTTP/1.1 \(response.status) Test\r\nConnection: close\r\n"
                head += "Content-Length: \(response.body.count)\r\n"
                for (name, value) in response.headers { head += "\(name): \(value)\r\n" }
                connection.send(
                    content: Data((head + "\r\n").utf8) + response.body,
                    completion: .contentProcessed { _ in connection.cancel() })
            } else if isComplete || error != nil {
                connection.cancel()
            } else {
                receive(on: connection, buffer: buffer, handler: handler)
            }
        }
    }

    private static func parse(_ buffer: Data) -> Request? {
        guard let end = buffer.firstRange(of: Data("\r\n\r\n".utf8)) else { return nil }
        var lines = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
            .components(separatedBy: "\r\n")
        let start = lines.removeFirst().split(separator: " ")
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] =
                line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let body = buffer[end.upperBound...]
        guard body.count >= Int(headers["content-length"] ?? "0") ?? 0 else { return nil }
        return Request(
            method: String(start[0]), url: URLComponents(string: String(start[1]))!, headers: headers,
            body: Data(body))
    }
}

/// A remote MCP with its own sign-in server. Written without the SDK, so the tests do not check
/// the SDK against itself.
final class RemoteMCP: Sendable {
    enum Access: Sendable {
        case open
        case header(name: String, value: String)
        case oauth
        /// Anyone can connect. This method needs a sign-in.
        case oauthFor(method: String)
    }

    struct State: Sendable {
        var access: Access
        var acceptsRegistration = true
        var acceptsRefresh = true
        var refreshUnavailable = false
        var tokenLifetime = 3600
        /// Answers `server/discover` with the result of a failed tool call, as Xcode does.
        var misreadsDiscovery = false
        var validTokens: Set<String> = []
        var sessions: Set<String> = []
        // What the tests look at.
        var registrations = 0
        var refreshes = 0
        var authorizations: [String] = []
        var calls = 0
        var requests = 0
        var discoveries = 0
        var listings = 0
        var failListing = false
    }

    private let state: Mutex<State>
    private let server = Mutex<HTTPServer?>(nil)
    let port: UInt16

    var url: URL { URL(string: "\(base)/mcp")! }
    var snapshot: State { state.withLock { $0 } }
    func change(_ body: (inout sending State) -> Void) { state.withLock { body(&$0) } }

    init(_ access: Access, port: UInt16 = 0) async throws {
        state = Mutex(State(access: access))
        // The handler needs `self`, which is complete once the server runs.
        let box = HandlerBox()
        let server = try await HTTPServer(port: port) { box.handle($0) }
        self.port = server.port
        self.server.withLock { $0 = server }
        box.set { [weak self] request in self?.respond(to: request) ?? .init(status: 503) }
    }

    func stop() { server.withLock { $0?.stop() } }

    /// Ends every token, as when an administrator revokes access.
    func revokeAccess() {
        change {
            $0.validTokens = []
            $0.acceptsRefresh = false
        }
    }

    /// Makes the access token invalid. The refresh token still works.
    func expireTokens() { change { $0.validTokens = [] } }

    private var base: String { "https://\(LoopbackHTTPS.host(for: port))" }

    private func respond(to request: HTTPServer.Request) -> HTTPServer.Response {
        switch request.url.path {
        case "/mcp": mcp(request)
        case "/.well-known/oauth-protected-resource", "/.well-known/oauth-protected-resource/mcp":
            // The origin, not the endpoint: many servers do this, and it changes the key the SDK
            // stores the token under.
            .json(["resource": base, "authorization_servers": [base]])
        case "/.well-known/oauth-authorization-server":
            authorizationServerMetadata()
        case "/register": register(request)
        case "/authorize": authorize(request)
        case "/token": token(request)
        default: .init(status: 404)
        }
    }

    // MARK: MCP

    private func mcp(_ request: HTTPServer.Request) -> HTTPServer.Response {
        change { $0.requests += 1 }
        let method = request.json["method"] as? String ?? ""
        guard isAllowed(request, method: method) else {
            let metadata = "\(base)/.well-known/oauth-protected-resource"
            return .init(
                status: 401, headers: ["WWW-Authenticate": "Bearer resource_metadata=\"\(metadata)\""])
        }
        guard request.method == "POST" else { return .init(status: 405) }
        guard let id = request.json["id"] else { return .init(status: 202) }
        func result(_ value: [String: Any], headers: [String: String] = [:]) -> HTTPServer.Response {
            .json(["jsonrpc": "2.0", "id": id, "result": value], headers: headers)
        }
        if method == "initialize" {
            let session = UUID().uuidString
            change { $0.sessions.insert(session) }
            return result(
                [
                    "protocolVersion": "2025-06-18", "capabilities": ["tools": [String: Any]()],
                    "serverInfo": ["name": "remote", "version": "1"],
                ], headers: ["Mcp-Session-Id": session])
        }
        if method == "server/discover" {
            change { $0.discoveries += 1 }
            if snapshot.misreadsDiscovery {
                return result(["content": [["type": "text", "text": "unknown method"]], "isError": true])
            }
        }
        guard let session = request.headers["mcp-session-id"] else { return .init(status: 400) }
        guard snapshot.sessions.contains(session) else { return .init(status: 404) }
        switch method {
        case "tools/list":
            change { $0.listings += 1 }
            if snapshot.failListing {
                return .json(["jsonrpc": "2.0", "id": id, "error": ["code": -32603, "message": "Unavailable"]])
            }
            return result(["tools": [["name": "search", "inputSchema": ["type": "object"]]]])
        case "tools/call":
            change { $0.calls += 1 }
            return result(["content": [["type": "text", "text": "found"]]])
        default:
            return result([:])
        }
    }

    private func isAllowed(_ request: HTTPServer.Request, method: String) -> Bool {
        let token = request.headers["authorization"]?.replacing("Bearer ", with: "") ?? ""
        let state = snapshot
        return switch state.access {
        case .open: true
        case .header(let name, let value): request.headers[name.lowercased()] == value
        case .oauth: state.validTokens.contains(token)
        case .oauthFor(let protected): method != protected || state.validTokens.contains(token)
        }
    }

    // MARK: Sign-in

    private func authorizationServerMetadata() -> HTTPServer.Response {
        var metadata: [String: Any] = [
            "issuer": base, "authorization_endpoint": "\(base)/authorize",
            "token_endpoint": "\(base)/token", "response_types_supported": ["code"],
            "code_challenge_methods_supported": ["S256"],
            "token_endpoint_auth_methods_supported": ["none"],
        ]
        if snapshot.acceptsRegistration { metadata["registration_endpoint"] = "\(base)/register" }
        return .json(metadata)
    }

    private func register(_ request: HTTPServer.Request) -> HTTPServer.Response {
        change { $0.registrations += 1 }
        var client = request.json
        client["client_id"] = "registered-client"
        return .json(client, status: 201)
    }

    private func authorize(_ request: HTTPServer.Request) -> HTTPServer.Response {
        change { $0.authorizations.append(request.query("client_id") ?? "") }
        var redirect = URLComponents(string: request.query("redirect_uri")!)!
        redirect.queryItems = [
            URLQueryItem(name: "code", value: "code"),
            URLQueryItem(name: "state", value: request.query("state")),
        ]
        return .init(status: 302, headers: ["Location": redirect.string!])
    }

    private func token(_ request: HTTPServer.Request) -> HTTPServer.Response {
        if request.form("grant_type") == "refresh_token" {
            if snapshot.refreshUnavailable { return .json(["error": "temporarily_unavailable"], status: 503) }
            guard snapshot.acceptsRefresh else { return .json(["error": "invalid_grant"], status: 400) }
            change { $0.refreshes += 1 }
        } else {
            change { $0.acceptsRefresh = true }
        }
        let token = "access-\(UUID().uuidString)"
        change { $0.validTokens.insert(token) }
        return .json([
            "access_token": token, "token_type": "Bearer", "expires_in": snapshot.tokenLifetime,
            "refresh_token": "refresh-\(UUID().uuidString)",
        ])
    }
}

private final class HandlerBox: Sendable {
    private let handler = Mutex<HTTPServer.Handler>({ _ in .init(status: 503) })
    func set(_ new: @escaping HTTPServer.Handler) { handler.withLock { $0 = new } }
    func handle(_ request: HTTPServer.Request) -> HTTPServer.Response { handler.withLock { $0 }(request) }
}

/// Stands in for the browser and a user who approves everything: follows the redirects.
final class Browser: Sendable {
    private let opened = Mutex<[URL]>([])
    var openedURLs: [URL] { opened.withLock { $0 } }
    let approves: Bool

    init(approves: Bool = true) { self.approves = approves }

    @Sendable func open(_ url: URL) async -> Bool {
        opened.withLock { $0.append(url) }
        if approves {
            Task {
                let session = URLSession(configuration: LoopbackHTTPS.sessionConfiguration)
                _ = try? await session.data(from: url)
            }
        }
        return true
    }
}

/// Carries requests for `https://mcp-<port>.test` to the server on that port of this Mac.
///
/// The SDK accepts sign-in servers over https only, and a test server has no certificate.
final class LoopbackHTTPS: URLProtocol {
    static func host(for port: UInt16) -> String { "mcp-\(port).test" }

    static var sessionConfiguration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LoopbackHTTPS.self]
        return configuration
    }

    private static func target(of url: URL?) -> URL? {
        guard let url, let host = url.host(), let match = host.wholeMatch(of: /mcp-(\d+)\.test/),
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }
        components.scheme = "http"
        components.host = "127.0.0.1"
        components.port = Int(match.1)
        return components.url
    }

    override class func canInit(with request: URLRequest) -> Bool { target(of: request.url) != nil }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var forwarded = request
        forwarded.url = Self.target(of: request.url)
        if let stream = request.httpBodyStream { forwarded.httpBody = Data(reading: stream) }
        nonisolated(unsafe) let this = self
        let task = URLSession.shared.dataTask(with: forwarded) { data, response, error in
            guard let data, let response = response as? HTTPURLResponse else {
                this.client?.urlProtocol(this, didFailWithError: error ?? URLError(.unknown))
                return
            }
            let answer = HTTPURLResponse(
                url: this.request.url!, statusCode: response.statusCode, httpVersion: "HTTP/1.1",
                headerFields: response.allHeaderFields as? [String: String])!
            this.client?.urlProtocol(this, didReceive: answer, cacheStoragePolicy: .notAllowed)
            this.client?.urlProtocol(this, didLoad: data)
            this.client?.urlProtocolDidFinishLoading(this)
        }
        task.resume()
    }

    override func stopLoading() {}
}

extension Data {
    fileprivate init(reading stream: InputStream) {
        self.init()
        stream.open()
        defer { stream.close() }
        var buffer = [UInt8](repeating: 0, count: 4096)
        while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
            append(buffer, count: count)
        }
    }
}
