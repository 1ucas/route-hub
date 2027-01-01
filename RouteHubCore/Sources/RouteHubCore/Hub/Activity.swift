import Foundation

/// A completed attempt through the hub. Never retain arguments, results or error messages.
public struct ToolActivity: Identifiable, Hashable, Sendable, Codable {
    public enum Outcome: String, CaseIterable, Sendable, Codable {
        case success = "Success"
        case cacheHit = "Cache hit"
        case error = "Error"
        case blocked = "Blocked"
        case cancelled = "Cancelled"
    }

    public static let limit = 1_000
    public private(set) var id = UUID()
    public private(set) var completedAt = Date.now
    public let agent: String
    public let mcp: String
    public let tool: String
    public let duration: Duration
    public let outcome: Outcome
    public var cacheHit: Bool { outcome == .cacheHit }
    public internal(set) var requestTokens: Int?
    public internal(set) var responseTokens: Int?
}

public struct UsageSummary {
    /// Use a fixed decimal point and K/M/B suffixes regardless of the Mac's region.
    public static func compactTokens(_ count: Int?) -> String {
        guard let count else { return "—" }
        guard count >= 1_000 else { return String(count) }
        return count.formatted(
            .number.notation(.compactName).precision(.fractionLength(1))
                .rounded(rule: .toNearestOrAwayFromZero).locale(Locale(identifier: "en_US")))
    }

    public let calls: Int
    public let errors: Int
    public let cacheHits: Int
    public let average: Duration
    public let requestTokens: Int?
    public let responseTokens: Int?
    public let measuredRequests: Int
    public let measuredResponses: Int

    public init(_ events: [ToolActivity]) {
        calls = events.count
        errors = events.count { $0.outcome == .error }
        cacheHits = events.count(where: \.cacheHit)
        average = events.reduce(Duration.zero) { $0 + $1.duration } / max(1, calls)
        let requests = events.compactMap(\.requestTokens)
        let responses = events.compactMap(\.responseTokens)
        measuredRequests = requests.count
        measuredResponses = responses.count
        requestTokens = Self.total(requests)
        responseTokens = Self.total(responses)
    }

    // Counts may have been read from disk, and the number of MCPs has no fixed cap.
    private static func total(_ counts: [Int]) -> Int? {
        guard !counts.isEmpty else { return nil }
        var sum = 0
        for count in counts {
            guard count >= 0, count <= Int.max - sum else { return nil }
            sum += count
        }
        return sum
    }
}
