import Foundation
import MCP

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
    public let agentTokens: Int?
    public let mcpTokens: Int?

    /// Optional per-call reports only. A result can describe a model inside an MCP,
    /// which is distinct from the agent's own context. Never infer either from text.
    static func tokens(_ metadata: Metadata?) -> Int? {
        guard case .object(let usage) = metadata?["usage"] else { return nil }
        func count(_ key: String) -> Int? {
            // Leave room for both input and output counts.
            guard case .int(let n) = usage[key], (0...Int.max / 2).contains(n) else { return nil }
            return n
        }
        if let total = count("total_tokens") ?? count("totalTokens") { return total }
        guard let input = count("input_tokens") ?? count("inputTokens") ?? count("prompt_tokens"),
            let output = count("output_tokens") ?? count("outputTokens") ?? count("completion_tokens")
        else { return nil }
        return input + output
    }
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
    public let agentTokens: Int?
    public let mcpTokens: Int?
    public let agentReports: Int
    public let mcpReports: Int

    public init(_ events: [ToolActivity]) {
        calls = events.count
        errors = events.count { $0.outcome == .error }
        cacheHits = events.count(where: \.cacheHit)
        average = events.reduce(Duration.zero) { $0 + $1.duration } / max(1, calls)
        let agent = events.compactMap(\.agentTokens)
        let mcp = events.compactMap(\.mcpTokens)
        agentReports = agent.count
        mcpReports = mcp.count
        agentTokens = Self.total(agent)
        mcpTokens = Self.total(mcp)
    }

    // Counts come from clients and servers, and the number of MCPs has no fixed cap.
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
