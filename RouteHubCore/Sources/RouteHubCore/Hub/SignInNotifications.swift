/// Decides when to notify the user that an MCP needs a sign-in: once, until it connects again.
///
/// Compares each status with what is known, because the hub skips some when many come together.
public struct SignInNotifications {
    public struct Change: Equatable, Sendable {
        /// The MCPs to notify about, also the ones that were skipped and still need a sign-in.
        public var added: Set<MCPStatus.ID> = []
        /// The MCPs whose notification no longer applies. Some never had one.
        public var removed: Set<MCPStatus.ID> = []
        /// Whether an MCP that needed a sign-in has just connected.
        public var didSignIn = false
    }

    /// The MCPs that the user knows about, by a notification or by having seen it, since they
    /// last connected.
    private var known: Set<MCPStatus.ID>
    /// The known MCPs whose notification could not be shown. The user still gets it, when the
    /// permission is there and the window is not in front.
    private var skipped: Set<MCPStatus.ID> = []

    /// - Parameter posted: The MCPs with a notification from before the app was opened.
    public init(posted: Set<MCPStatus.ID> = []) { known = posted }

    /// Notes that the user has acted on a notification, which macOS then removes.
    public mutating func acknowledge(_ id: MCPStatus.ID) {
        known.insert(id)
        skipped.remove(id)
    }

    /// Notes that macOS did not let a notification be shown. The next update has it again.
    public mutating func skip(_ id: MCPStatus.ID) {
        // Not when the MCP has connected in the meantime.
        if known.contains(id) { skipped.insert(id) }
    }

    /// - Parameter isWindowInFront: Whether the user is looking at the window, which says it too.
    public mutating func update(with status: HubStatus, isWindowInFront: Bool) -> Change {
        // While the hub is not running, an MCP that is missing or off says nothing.
        guard status.state == .running else { return Change() }
        func ids(where isIncluded: (MCPStatus) -> Bool) -> Set<MCPStatus.ID> {
            Set(status.mcps.filter(isIncluded).map(\.id))
        }
        var change = Change()
        change.removed = known.subtracting(ids { $0.state != .connected && $0.state != .off })
        change.didSignIn = !change.removed.isDisjoint(with: ids { $0.state == .connected })
        known.subtract(change.removed)
        skipped.subtract(change.removed)

        // The user started these, and knows if one is cancelled or fails.
        let signingIn = ids(where: \.isSigningIn)
        known.formUnion(signingIn)
        skipped.subtract(signingIn)

        let needSignIn = ids { $0.state == .needsSignIn }
        if !isWindowInFront {
            change.added = needSignIn.subtracting(known.subtracting(skipped))
            skipped.subtract(change.added)
        }
        known.formUnion(needSignIn)
        return change
    }
}
