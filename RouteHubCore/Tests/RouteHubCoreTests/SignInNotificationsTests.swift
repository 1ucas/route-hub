import Foundation
import Testing

@testable import RouteHubCore

@Suite("Sign-in notifications")
struct SignInNotificationsTests {
    private typealias Change = SignInNotifications.Change

    private func status(
        _ states: [String: MCPState], signingIn: String? = nil, hub: HubStatus.State = .running
    ) -> HubStatus {
        HubStatus(
            state: hub, credentials: .memory(reason: "test"),
            mcps: states.map { id, state in
                MCPStatus(
                    definition: MCPDefinition(
                        id: id, connection: .oauth(url: URL(string: "https://example.com")!, clientID: nil)),
                    state: state, problem: nil, isSigningIn: id == signingIn, tools: [], callCount: 0,
                    errorOutput: [])
            },
            agents: [])
    }

    /// With one notification, for `mcp`.
    private func notified() -> SignInNotifications {
        var notifications = SignInNotifications()
        let change = notifications.update(with: status(["mcp": .needsSignIn]), isWindowInFront: false)
        #expect(change == Change(added: ["mcp"]))
        return notifications
    }

    @Test("Each MCP gets one notification, until it connects again")
    func once() {
        var notifications = notified()
        // A retry that ends the same way, and one that finds the server down.
        for state in [MCPState.needsSignIn, .connecting, .needsSignIn, .failed, .connecting, .needsSignIn] {
            #expect(notifications.update(with: status(["mcp": state]), isWindowInFront: false) == Change())
        }
        let both = status(["mcp": .needsSignIn, "other": .needsSignIn])
        #expect(notifications.update(with: both, isWindowInFront: false) == Change(added: ["other"]))

        let connected = status(["mcp": .connected, "other": .needsSignIn])
        #expect(notifications.update(with: connected, isWindowInFront: false).removed == ["mcp"])
        #expect(notifications.update(with: both, isWindowInFront: false) == Change(added: ["mcp"]))
    }

    @Test("An MCP that is down gets no notification")
    func down() {
        var notifications = SignInNotifications()
        for state in [MCPState.connecting, .failed, .connecting, .failed] {
            #expect(notifications.update(with: status(["mcp": state]), isWindowInFront: false) == Change())
        }
    }

    @Test(
        "A notification goes away when the MCP connects, is turned off or is removed",
        arguments: [["mcp": .connected], ["mcp": .off], [:]] as [[String: MCPState]])
    func removal(states: [String: MCPState]) {
        var notifications = notified()
        #expect(notifications.update(with: status(states), isWindowInFront: false).removed == ["mcp"])
        #expect(notifications.update(with: status(states), isWindowInFront: false) == Change())
        // From then on it is a new problem.
        let again = notifications.update(with: status(["mcp": .needsSignIn]), isWindowInFront: false)
        #expect(again == Change(added: ["mcp"]))
    }

    @Test("Nothing is posted while the window is in front, nor later for what it showed")
    func windowInFront() {
        var notifications = SignInNotifications()
        #expect(notifications.update(with: status(["mcp": .connecting]), isWindowInFront: true) == Change())
        #expect(notifications.update(with: status(["mcp": .needsSignIn]), isWindowInFront: true) == Change())
        #expect(notifications.update(with: status(["mcp": .needsSignIn]), isWindowInFront: false) == Change())
    }

    @Test("A sign-in that is cancelled or fails posts nothing", arguments: [MCPState.needsSignIn, .failed])
    func cancelled(end: MCPState) {
        // Started before any status said that it was needed, as from a notification that opened
        // the app.
        var notifications = SignInNotifications()
        let signingIn = status(["mcp": .connecting], signingIn: "mcp")
        #expect(notifications.update(with: signingIn, isWindowInFront: false) == Change())
        for state in [end, .connecting, .needsSignIn] {
            #expect(notifications.update(with: status(["mcp": state]), isWindowInFront: false) == Change())
        }
    }

    @Test("A sign-in that works is reported once, also when no status showed it in progress")
    func signedIn() {
        var notifications = notified()
        let connected = status(["mcp": .connected, "other": .connected])
        #expect(
            notifications.update(with: connected, isWindowInFront: false)
                == Change(removed: ["mcp"], didSignIn: true))
        #expect(notifications.update(with: connected, isWindowInFront: false) == Change())
        // Nothing to sign in to.
        #expect(!notifications.update(with: status(["mcp": .off]), isWindowInFront: false).didSignIn)
    }

    @Test("A notification from before the app was opened is not posted again, and still goes away")
    func alreadyPosted() {
        var notifications = SignInNotifications(posted: ["mcp"])
        #expect(notifications.update(with: status(["mcp": .connecting]), isWindowInFront: false) == Change())
        #expect(notifications.update(with: status(["mcp": .needsSignIn]), isWindowInFront: false) == Change())
        let connected = notifications.update(with: status(["mcp": .connected]), isWindowInFront: false)
        #expect(connected.removed == ["mcp"])
    }

    @Test("A notification that the user acted on is not posted again")
    func acknowledged() {
        var notifications = SignInNotifications()
        notifications.acknowledge("mcp")
        #expect(notifications.update(with: status(["mcp": .needsSignIn]), isWindowInFront: false) == Change())
    }

    /// With one notification that macOS did not show, for `mcp`.
    private func skipped() -> SignInNotifications {
        var notifications = notified()
        notifications.skip("mcp")
        return notifications
    }

    @Test("A skipped notification is posted once it can be shown, and only once")
    func skippedAndPosted() {
        var notifications = skipped()
        let both = status(["mcp": .needsSignIn, "other": .needsSignIn])
        // Still without the permission.
        #expect(notifications.update(with: both, isWindowInFront: false) == Change(added: ["mcp", "other"]))
        notifications.skip("mcp")
        notifications.skip("other")
        #expect(notifications.update(with: both, isWindowInFront: false) == Change(added: ["mcp", "other"]))
        #expect(notifications.update(with: both, isWindowInFront: false) == Change())
    }

    @Test("A skipped notification waits until the window is not in front")
    func skippedAndWindowInFront() {
        // As when the user allows notifications on the Settings page.
        var notifications = skipped()
        let needed = status(["mcp": .needsSignIn])
        #expect(notifications.update(with: needed, isWindowInFront: true) == Change())
        #expect(notifications.update(with: needed, isWindowInFront: false) == Change(added: ["mcp"]))
    }

    @Test("A skipped notification waits while the MCP is down or connecting")
    func skippedAndDown() {
        var notifications = skipped()
        for state in [MCPState.connecting, .failed] {
            #expect(notifications.update(with: status(["mcp": state]), isWindowInFront: false) == Change())
        }
        let needed = notifications.update(with: status(["mcp": .needsSignIn]), isWindowInFront: false)
        #expect(needed == Change(added: ["mcp"]))
    }

    @Test(
        "A skipped notification is forgotten when the MCP connects, is turned off or is removed",
        arguments: [["mcp": .connected], ["mcp": .off], [:]] as [[String: MCPState]])
    func skippedAndRemoved(states: [String: MCPState]) {
        var notifications = skipped()
        let change = notifications.update(with: status(states), isWindowInFront: false)
        #expect(change == Change(removed: ["mcp"], didSignIn: states["mcp"] == .connected))
        // Then it is a new problem, which the window shows.
        let needed = status(["mcp": .needsSignIn])
        #expect(notifications.update(with: needed, isWindowInFront: true) == Change())
        #expect(notifications.update(with: needed, isWindowInFront: false) == Change())
    }

    @Test("A notification that is skipped after the MCP has connected is forgotten too")
    func skippedTooLate() {
        var notifications = notified()
        _ = notifications.update(with: status(["mcp": .connected]), isWindowInFront: false)
        notifications.skip("mcp")
        let needed = status(["mcp": .needsSignIn])
        #expect(notifications.update(with: needed, isWindowInFront: true) == Change())
        #expect(notifications.update(with: needed, isWindowInFront: false) == Change())
    }

    @Test("A skipped notification is not posted after a sign-in that the user started or saw")
    func skippedAndSignIn() {
        var cancelled = skipped()
        let signingIn = status(["mcp": .needsSignIn], signingIn: "mcp")
        #expect(cancelled.update(with: signingIn, isWindowInFront: false) == Change())
        #expect(cancelled.update(with: status(["mcp": .needsSignIn]), isWindowInFront: false) == Change())

        var acknowledged = skipped()
        acknowledged.acknowledge("mcp")
        #expect(acknowledged.update(with: status(["mcp": .needsSignIn]), isWindowInFront: false) == Change())
    }

    @Test(
        "A hub that is not running removes nothing: the app is opening or quitting",
        arguments: [HubStatus.State.stopped, .failed("test")])
    func notRunning(state: HubStatus.State) {
        var notifications = notified()
        for states in [[:], ["mcp": .off]] as [[String: MCPState]] {
            let change = notifications.update(with: status(states, hub: state), isWindowInFront: false)
            #expect(change == Change())
        }
        #expect(notifications.update(with: status(["mcp": .needsSignIn]), isWindowInFront: false) == Change())
    }

    @Test("With a real hub: one when access ends, none for a cancelled sign-in, and one more later")
    func hub() async throws {
        let server = try await RemoteMCP(.oauth)
        let approving = Browser()
        let ignoring = Browser(approves: false)
        let browser = Switch(approving)
        let redirectURI = URL(string: "http://127.0.0.1:\(try reservePort())/callback")!
        let test = try await TestHub(redirectURI: redirectURI) { await browser.current.open($0) }
        // As the app does, with no window.
        let log = Log()
        let reader = Task {
            var notifications = SignInNotifications()
            for await status in test.hub.updates {
                await log.add(notifications.update(with: status, isWindowInFront: false))
            }
        }
        defer { reader.cancel() }

        try await test.hub.add(
            MCPDefinition(id: "remote", connection: .oauth(url: server.url, clientID: nil)))
        try await waitUntilTrue("the first is posted") { await log.added == 1 }
        await test.hub.signIn("remote")
        try await waitUntilTrue("the sign-in is reported") { await log.signIns == 1 }
        #expect(await log.removed == 1)

        let agent = try await test.connectAgent()
        server.revokeAccess()
        #expect(try await agent.call("remote__search").isError)
        try await waitUntilTrue("the second is posted") { await log.added == 2 }

        await browser.change(to: ignoring)
        await test.hub.signIn("remote")
        try await waitUntilTrue("the browser is open") { ignoring.openedURLs.count == 1 }
        await test.hub.reconnect("remote")
        try await test.wait(for: "remote", toBe: .needsSignIn)
        // Longer than the hub joins changes for.
        try await Task.sleep(for: .milliseconds(200))
        #expect(await log.added == 2)
        #expect(await log.removed == 1)
        await test.hub.stop()
    }
}

private actor Switch {
    private(set) var current: Browser
    init(_ browser: Browser) { current = browser }
    func change(to browser: Browser) { current = browser }
}

private actor Log {
    private(set) var added = 0
    private(set) var removed = 0
    private(set) var signIns = 0

    func add(_ change: SignInNotifications.Change) {
        added += change.added.count
        removed += change.removed.count
        signIns += change.didSignIn ? 1 : 0
    }
}
