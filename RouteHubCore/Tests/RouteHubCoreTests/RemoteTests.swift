import Foundation
import MCP
import Synchronization
import Testing

@testable import RouteHubCore

@Suite("Hub with remote MCPs")
struct RemoteTests {
    private func oauth(_ id: String, _ server: RemoteMCP, clientID: String? = nil) -> MCPDefinition {
        MCPDefinition(id: id, connection: .oauth(url: server.url, clientID: clientID))
    }

    /// A free port for the redirect. The app's own is one for the whole Mac.
    private func redirectURI() throws -> URL {
        URL(string: "http://127.0.0.1:\(try reservePort())/callback")!
    }

    // MARK: API key

    @Test("An API key is sent, and is not in the config")
    func apiKey() async throws {
        let server = try await RemoteMCP(.header(name: "X-API-Key", value: "key-123456"))
        let test = try await TestHub()
        try await test.hub.add(
            MCPDefinition(id: "remote", connection: .headers(url: server.url, names: ["X-API-Key"])),
            secrets: ["X-API-Key": "key-123456"])
        try await test.wait(for: "remote", toBe: .connected)
        let agent = try await test.connectAgent()
        #expect(try await agent.toolNames() == ["remote__search"])
        #expect(try await agent.call("remote__search").text == "found")
        #expect(try !String(contentsOf: test.paths.config, encoding: .utf8).contains("key-123456"))
        await test.hub.stop()
    }

    @Test("A rejected API key is not tried again until it changes")
    func rejectedKey() async throws {
        let server = try await RemoteMCP(.header(name: "X-API-Key", value: "right-key"))
        let test = try await TestHub()
        let definition = MCPDefinition(
            id: "remote", connection: .headers(url: server.url, names: ["X-API-Key"]))
        try await test.hub.add(definition, secrets: ["X-API-Key": "wrong-key"])
        let status = try await test.wait(for: "remote", toBe: .failed)
        #expect(status.problem?.contains("401") == true)
        #expect(status.health.issue == .credentials)
        await test.hub.networkDidChange()
        let requests = server.snapshot.requests
        try await Task.sleep(for: .milliseconds(500))
        #expect(server.snapshot.requests == requests)

        try await test.hub.update(definition, secrets: ["X-API-Key": "right-key"])
        try await test.wait(for: "remote", toBe: .connected)
        await test.hub.stop()
    }

    @Test("An API key does not follow a redirect to another server")
    func redirect() async throws {
        let received = Received()
        let other = try await HTTPServer { request in
            received.add(request.headers["x-api-key"] ?? "-")
            return .init(status: 404)
        }
        let target = other.url.appending(path: "mcp").absoluteString
        let server = try await HTTPServer { _ in .init(status: 307, headers: ["Location": target]) }
        let test = try await TestHub()
        try await test.hub.add(
            MCPDefinition(
                id: "remote",
                connection: .headers(url: server.url.appending(path: "mcp"), names: ["X-API-Key"])),
            secrets: ["X-API-Key": "key-for-the-first-server"])
        let status = try await test.wait(for: "remote", toBe: .failed)
        #expect(status.problem?.contains("redirected") == true)
        #expect(received.values.isEmpty)
        await test.hub.stop()
    }

    // MARK: Connection

    @Test("A server that is down is found when it comes back")
    func serverComesBack() async throws {
        let first = try await RemoteMCP(.open, port: reservePort())
        first.stop()
        let test = try await TestHub()
        try await test.hub.add(oauth("remote", first))
        try await waitUntilTrue("the first attempt has failed") {
            try await test.status(of: "remote").problem != nil
        }
        let second = try await RemoteMCP(.open, port: first.port)
        try await test.wait(for: "remote", toBe: .connected)
        #expect(second.snapshot.sessions.count == 1)
        await test.hub.stop()
    }

    @Test("When the server forgets the session, the hub connects again and does not repeat the call")
    func sessionExpired() async throws {
        let server = try await RemoteMCP(.open)
        let test = try await TestHub()
        try await test.hub.add(oauth("remote", server))
        try await test.wait(for: "remote", toBe: .connected)
        let agent = try await test.connectAgent()

        server.change { $0.sessions = [] }
        let lost = try await agent.call("remote__search")
        #expect(lost.isError)
        #expect(server.snapshot.calls == 0)
        try await waitUntilTrue("calls work again") { try await !agent.call("remote__search").isError }
        await test.hub.stop()
    }

    @Test("A server that answers discovery with a failed tool call works, with one sign-in")
    func misreadDiscovery() async throws {
        let server = try await RemoteMCP(.oauth)
        server.change { $0.misreadsDiscovery = true }
        let browser = Browser()
        let test = try await TestHub(redirectURI: redirectURI(), openBrowser: browser.open)
        try await test.hub.add(oauth("remote", server))
        try await test.wait(for: "remote", toBe: .needsSignIn)
        await test.hub.signIn("remote")
        try await test.wait(for: "remote", toBe: .connected)
        #expect(browser.openedURLs.count == 1)
        #expect(server.snapshot.registrations == 1)
        #expect(server.snapshot.discoveries == 1)
        let agent = try await test.connectAgent()
        #expect(try await agent.call("remote__search").text == "found")
        await test.hub.stop()
    }

    // MARK: Connection health

    @Test("Rechecking preserves healthy sessions and replaces stale ones without calling tools")
    func recheck() async throws {
        let server = try await RemoteMCP(.open)
        let test = try await TestHub()
        try await test.hub.add(oauth("remote", server))
        let initial = try await test.wait(for: "remote", toBe: .connected)
        let sessions = server.snapshot.sessions
        #expect(initial.health.lastConnected != nil)
        #expect(initial.health.latency != nil)

        await test.hub.recheckConnections()
        try await waitUntilTrue("the live session was checked") {
            try await test.status(of: "remote").health.lastChecked != initial.health.lastChecked
        }
        #expect(server.snapshot.sessions == sessions)
        server.change { $0.sessions = [] }
        await test.hub.recheck("remote")
        try await waitUntilTrue("the expired session was replaced") {
            try await test.status(of: "remote").health.lastConnected != initial.health.lastConnected
        }
        #expect(server.snapshot.sessions.count == 1)
        #expect(server.snapshot.calls == 0)
        #expect(try await test.status(of: "remote").callCount == 0)
        await test.hub.stop()
    }

    @Test("Wake and path changes coalesce and skip local, disabled and signed-out MCPs")
    func networkChanges() async throws {
        let server = try await RemoteMCP(.open)
        let locked = try await RemoteMCP(.oauth)
        let test = try await TestHub()
        try await test.hub.add(oauth("remote", server))
        try await test.hub.add(oauth("locked", locked))
        try await test.hub.add(Fixture.definition("local"))
        var off = oauth("off", server)
        off.isEnabled = false
        try await test.hub.add(off)
        try await test.wait(for: "remote", toBe: .connected)
        try await test.wait(for: "locked", toBe: .needsSignIn)
        let local = try await test.wait(for: "local", toBe: .connected)
        let requests = locked.snapshot.requests
        for _ in 0..<5 { await test.hub.networkDidChange() }
        try await waitUntilTrue("automatic recheck") { server.snapshot.listings >= 2 }
        try await Task.sleep(for: .milliseconds(150))
        #expect(server.snapshot.listings == 2)
        #expect(locked.snapshot.requests == requests)
        #expect(try await test.status(of: "off").state == .off)
        #expect(try await test.status(of: "local").health == local.health)
        await test.hub.stop()
    }

    @Test("Failed discovery stops after bounded retries and recovers on a path change")
    func boundedRetries() async throws {
        let server = try await RemoteMCP(.open)
        server.change { $0.failListing = true }
        var timing = HubTiming.test
        timing.remoteRetries = 1
        let test = try await TestHub(timing: timing)
        try await test.hub.add(oauth("remote", server))
        try await waitUntilTrue("one retry") { server.snapshot.listings >= 2 }
        let status = try await test.wait(for: "remote", toBe: .failed)
        #expect(status.health.issue == .discovery)
        try await Task.sleep(for: .milliseconds(300))
        #expect(server.snapshot.listings == 2)
        server.change { $0.failListing = false }
        await test.hub.networkDidChange()
        let restored = try await test.wait(for: "remote", toBe: .connected)
        #expect(restored.health.issue == nil)
        await test.hub.stop()
    }

    @Test("Offline during a check preserves the last success and allows a manual retry")
    func offlineCheck() async throws {
        let server = try await RemoteMCP(.open)
        var timing = HubTiming.test
        timing.remoteRetries = 0
        let test = try await TestHub(timing: timing)
        try await test.hub.add(oauth("remote", server))
        let initial = try await test.wait(for: "remote", toBe: .connected)
        server.stop()
        await test.hub.recheckConnections()
        let failed = try await test.wait(for: "remote", toBe: .failed)
        #expect(failed.health.issue == .network)
        #expect(failed.health.lastChecked == initial.health.lastChecked)
        let replacement = try await RemoteMCP(.open, port: server.port)
        await test.hub.recheckConnections()
        try await test.wait(for: "remote", toBe: .connected)
        #expect(replacement.snapshot.listings == 1)
        await test.hub.stop()
    }

    @Test("A check silently renews access and requests user action only after revocation")
    func checkOAuth() async throws {
        let server = try await RemoteMCP(.oauth)
        let browser = Browser()
        let test = try await TestHub(redirectURI: redirectURI(), openBrowser: browser.open)
        try await test.hub.add(oauth("remote", server))
        await test.hub.signIn("remote")
        let initial = try await test.wait(for: "remote", toBe: .connected)
        server.expireTokens()
        await test.hub.networkDidChange()
        try await waitUntilTrue("silent refresh") {
            try await test.status(of: "remote").health.lastChecked != initial.health.lastChecked
        }
        #expect(server.snapshot.refreshes == 1)
        server.revokeAccess()
        await test.hub.recheckConnections()
        try await test.wait(for: "remote", toBe: .needsSignIn)
        #expect(browser.openedURLs.count == 1)
        #expect(server.snapshot.calls == 0)
        await test.hub.stop()
    }

    @Test("A temporary token endpoint outage keeps the saved sign-in")
    func refreshOutage() async throws {
        let server = try await RemoteMCP(.oauth)
        let browser = Browser()
        var timing = HubTiming.test
        timing.remoteRetries = 0
        let test = try await TestHub(timing: timing, redirectURI: redirectURI(), openBrowser: browser.open)
        try await test.hub.add(oauth("remote", server))
        await test.hub.signIn("remote")
        try await test.wait(for: "remote", toBe: .connected)
        server.expireTokens()
        server.change { $0.refreshUnavailable = true }
        await test.hub.recheckConnections()
        let failed = try await test.wait(for: "remote", toBe: .failed)
        #expect(failed.health.issue == .network)
        server.change { $0.refreshUnavailable = false }
        await test.hub.recheckConnections()
        try await test.wait(for: "remote", toBe: .connected)
        #expect(browser.openedURLs.count == 1)
        await test.hub.stop()
    }

    // MARK: Sign-in

    @Test("In the background nothing opens the browser or registers a client")
    func background() async throws {
        let server = try await RemoteMCP(.oauth)
        let test = try await TestHub()  // Fails the test if the browser is opened.
        try await test.hub.add(oauth("remote", server))
        try await test.wait(for: "remote", toBe: .needsSignIn)
        try await Task.sleep(for: .milliseconds(300))
        #expect(server.snapshot.registrations == 0)
        #expect(server.snapshot.authorizations.isEmpty)
        #expect(try await test.status(of: "remote").state == .needsSignIn)
        await test.hub.stop()
    }

    @Test("Connect signs in once, for every agent, also after a restart")
    func signIn() async throws {
        let server = try await RemoteMCP(.oauth)
        let browser = Browser()
        let home = try TemporaryHome()
        let vault = CredentialVault.memory(reason: "test")
        let test = try await TestHub(
            home: home, vault: vault, redirectURI: redirectURI(), openBrowser: browser.open)
        try await test.hub.add(oauth("remote", server))
        try await test.wait(for: "remote", toBe: .needsSignIn)

        await test.hub.signIn("remote")
        #expect(try await test.status(of: "remote").isSigningIn)
        let status = try await test.wait(for: "remote", toBe: .connected)
        #expect(!status.isSigningIn)
        let codex = try #require(AgentDefinition.all.first { $0.id == "codex" })
        let first = try await test.connectAgent(as: .codex)
        let second = try await test.connectAgent(as: .claudeCode)
        let hermes = try await test.connectAgent(as: .hermes)
        #expect(try await first.call("remote__search").text == "found")
        try await test.hub.setEnabled(false, for: codex, of: "remote")
        #expect(try await first.call("remote__search").isError)
        #expect(try await second.call("remote__search").text == "found")
        #expect(try await hermes.call("remote__search").text == "found")
        try await test.hub.setEnabled(true, for: codex, of: "remote")
        #expect(try await first.call("remote__search").text == "found")
        #expect(browser.openedURLs.count == 1)
        #expect(server.snapshot.registrations == 1)
        await test.hub.stop()
        for token in server.snapshot.validTokens {
            #expect(try !String(contentsOf: test.paths.config, encoding: .utf8).contains(token))
        }

        // The same vault, as the Keychain would be, and a browser that must stay closed.
        let restarted = try await TestHub(home: home, vault: vault)
        try await restarted.wait(for: "remote", toBe: .connected)
        await restarted.hub.stop()
    }

    @Test("An expired token is refreshed without the user or the agent noticing")
    func refresh() async throws {
        let server = try await RemoteMCP(.oauth)
        let browser = Browser()
        let test = try await TestHub(redirectURI: redirectURI(), openBrowser: browser.open)
        try await test.hub.add(oauth("remote", server))
        await test.hub.signIn("remote")
        try await test.wait(for: "remote", toBe: .connected)
        let agent = try await test.connectAgent()

        server.expireTokens()
        #expect(try await agent.call("remote__search").text == "found")
        #expect(server.snapshot.refreshes == 1)
        #expect(browser.openedURLs.count == 1)
        await test.hub.stop()
    }

    @Test("When access is revoked during a call, the agent is told what to do and others keep working")
    func revoked() async throws {
        let server = try await RemoteMCP(.oauth)
        let browser = Browser()
        let test = try await TestHub(redirectURI: redirectURI(), openBrowser: browser.open)
        try await test.hub.add(oauth("remote", server))
        try await test.hub.add(Fixture.definition("local"))
        await test.hub.signIn("remote")
        try await test.wait(for: "remote", toBe: .connected)
        let agent = try await test.connectAgent()

        server.revokeAccess()
        let refused = try await agent.call("remote__search")
        #expect(refused.isError)
        #expect(refused.text.contains("click Connect on “remote”"))
        #expect(try await test.status(of: "remote").state == .needsSignIn)
        #expect(browser.openedURLs.count == 1)
        #expect(try await agent.call("local__echo", "fine").text == "fine")
        // Still listed, so that a call can say what is wrong.
        #expect(try await agent.toolNames().contains("remote__search"))

        await test.hub.signIn("remote")
        try await test.wait(for: "remote", toBe: .connected)
        #expect(try await agent.call("remote__search").text == "found")
        await test.hub.stop()
    }

    @Test("A server that asks for a sign-in only on a call can be signed in to")
    func signInForCalls() async throws {
        let server = try await RemoteMCP(.oauthFor(method: "tools/call"))
        let browser = Browser()
        let test = try await TestHub(redirectURI: redirectURI(), openBrowser: browser.open)
        try await test.hub.add(oauth("remote", server))
        try await test.wait(for: "remote", toBe: .connected)
        let agent = try await test.connectAgent()
        #expect(try await agent.call("remote__search").isError)
        try await test.wait(for: "remote", toBe: .needsSignIn)

        await test.hub.signIn("remote")
        try await test.wait(for: "remote", toBe: .connected)
        #expect(browser.openedURLs.count == 1)
        #expect(try await agent.call("remote__search").text == "found")
        await test.hub.stop()
    }

    @Test("A server that asks for a sign-in only to list the tools can be signed in to")
    func signInForTools() async throws {
        let server = try await RemoteMCP(.oauthFor(method: "tools/list"))
        let browser = Browser()
        let test = try await TestHub(redirectURI: redirectURI(), openBrowser: browser.open)
        try await test.hub.add(oauth("remote", server))
        try await test.wait(for: "remote", toBe: .needsSignIn)
        await test.hub.signIn("remote")
        let status = try await test.wait(for: "remote", toBe: .connected)
        #expect(status.tools.map(\.name) == ["search"])
        #expect(browser.openedURLs.count == 1)
        await test.hub.stop()
    }

    @Test("A client ID replaces registration")
    func clientID() async throws {
        let server = try await RemoteMCP(.oauth)
        server.change { $0.acceptsRegistration = false }
        let browser = Browser()
        let test = try await TestHub(redirectURI: redirectURI(), openBrowser: browser.open)
        try await test.hub.add(oauth("remote", server))
        await test.hub.signIn("remote")
        let status = try await waitUntil("the sign-in has failed") {
            await test.hub.status.mcps.first { $0.state == .needsSignIn && $0.problem != nil }
        }
        #expect(status.problem?.contains("client ID") == true)

        try await test.hub.update(oauth("remote", server, clientID: "my-client"))
        await test.hub.signIn("remote")
        try await test.wait(for: "remote", toBe: .connected)
        #expect(server.snapshot.authorizations == ["my-client"])
        #expect(server.snapshot.registrations == 0)
        await test.hub.stop()
    }

    @Test("A sign-in can be cancelled, and does not block the next one")
    func cancelSignIn() async throws {
        let first = try await RemoteMCP(.oauth)
        let second = try await RemoteMCP(.oauth)
        let ignoring = Browser(approves: false)
        let test = try await TestHub(redirectURI: redirectURI(), openBrowser: ignoring.open)
        try await test.hub.add(oauth("first", first))
        try await test.hub.add(oauth("second", second))
        await test.hub.signIn("first")
        try await waitUntilTrue("the browser is open") { ignoring.openedURLs.count == 1 }

        await test.hub.recheckConnections()
        await test.hub.networkDidChange()
        try await Task.sleep(for: .milliseconds(150))
        #expect(try await test.status(of: "first").isSigningIn)

        // Starting another sign-in gives up on the first.
        await test.hub.signIn("second")
        try await waitUntilTrue("the browser is open again") { ignoring.openedURLs.count == 2 }
        try await test.wait(for: "first", toBe: .needsSignIn)

        // A request with another state, as any web page could send, changes nothing.
        let redirect = try #require(
            URLComponents(url: ignoring.openedURLs[1], resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "redirect_uri" }?.value)
        let (_, response) = try await URLSession.shared.data(
            from: URL(string: redirect + "?code=x&state=forged")!)
        #expect((response as? HTTPURLResponse)?.statusCode == 404)
        #expect(try await test.status(of: "second").isSigningIn)

        await test.hub.reconnect("second")
        let status = try await test.wait(for: "second", toBe: .needsSignIn)
        #expect(!status.isSigningIn)
        await test.hub.stop()
    }

    @Test("A redirect port in use is reported")
    func portInUse() async throws {
        let blocker = try await HTTPServer { _ in .init() }
        let server = try await RemoteMCP(.oauth)
        let browser = Browser()
        let test = try await TestHub(
            redirectURI: URL(string: "http://127.0.0.1:\(blocker.port)/callback")!,
            openBrowser: browser.open)
        try await test.hub.add(oauth("remote", server))
        await test.hub.signIn("remote")
        let status = try await waitUntil("the sign-in has failed") {
            await test.hub.status.mcps.first { $0.state == .needsSignIn && $0.problem != nil }
        }
        #expect(status.problem?.contains("\(blocker.port)") == true)
        #expect(browser.openedURLs.isEmpty)
        await test.hub.stop()
    }
}

private final class Received: Sendable {
    private let storage = Mutex<[String]>([])
    var values: [String] { storage.withLock { $0 } }
    func add(_ value: String) { storage.withLock { $0.append(value) } }
}
