import Foundation
import MCP

/// The answers of the tools the user chose to cache, shared by every agent. In memory only:
/// they hold the user's data.
@HubActor
final class ResponseCache {
    /// Calls with the same key get the same answer. The order of the arguments does not matter.
    struct Key: Hashable, Sendable {
        let mcp: String
        let tool: String
        let arguments: [String: Value]

        init(mcp: String, tool: String, arguments: [String: Value]?) {
            self.mcp = mcp
            self.tool = tool
            self.arguments = arguments ?? [:]
        }
    }

    /// How much is kept, for all MCPs together. Sizes are in bytes of JSON.
    struct Capacity: Sendable {
        var size = 64 << 20
        /// A larger answer is not kept: it would push out most of the others.
        var answerSize = CacheNotice.maximumAnswerSize
        var count = 500
    }

    /// Counts have the same lifetime as the actual answer, including in-flight joins.
    /// The cache treats omitted arguments and {} as equivalent, but their JSON differs.
    @HubActor final class Measurements {
        let omitted = TokenTicket()
        let present = TokenTicket()
    }

    private struct Entry {
        let measurements: Measurements
        let result: CallTool.Result
        let summary: CachedAnswer
        let expiration: ContinuousClock.Instant
        /// Removes the entry when its time ends, also if nobody asks for it again.
        let timer: Task<Void, Never>
        var lastUse: ContinuousClock.Instant
    }

    private let capacity: Capacity
    private let onChange: @HubActor () -> Void
    private var entries: [Key: Entry] = [:]
    private var size = 0
    private var requests: [Key: SharedRequest] = [:]
    private var hits: [String: Int] = [:]
    private var notices: [String: CacheNotice] = [:]

    init(capacity: Capacity = Capacity(), onChange: @escaping @HubActor () -> Void) {
        self.capacity = capacity
        self.onChange = onChange
    }

    /// The answer to a call: the one in memory, the one of an identical call that is running, or
    /// else a new one, which is kept for `limit` unless it is an error.
    func answer(
        to key: Key, keptFor limit: Duration,
        onHit: () -> Void = {},
        onAnswer: (Measurements) -> Void = { _ in },
        asking ask: @escaping @HubActor () async throws -> CallTool.Result
    ) async throws -> CallTool.Result {
        if let entry = entries[key], entry.expiration > .now {
            entries[key]?.lastUse = .now
            onHit()
            countHit(of: key)
            onAnswer(entry.measurements)
            return entry.result
        }
        if let request = requests[key], !request.isAbandoned {
            onHit()
            countHit(of: key)
            let result = try await request.answer()
            onAnswer(request.measurements)
            return result
        }
        let request = SharedRequest()
        requests[key] = request
        request.start { [self] in
            // Not if it was cleared while the call was running: the answer may be out of date.
            var isWanted: Bool { requests[key] === request }
            defer { if isWanted { requests[key] = nil } }
            do {
                let result = try await ask()
                if result.isError {
                    if isWanted { notify(.error(key.tool), about: key.mcp) }
                } else if let summary = await Self.summary(of: result, for: key, limit: limit), isWanted {
                    store(result, summary: summary, for: key, limit: limit, measurements: request.measurements)
                }
                return result
            } catch {
                if isWanted, !(error is CancellationError) { notify(.error(key.tool), about: key.mcp) }
                throw error
            }
        }
        let result = try await request.answer()
        onAnswer(request.measurements)
        return result
    }

    /// What is kept for an MCP, by tool, the newest first.
    func answers(of mcp: String) -> [CachedAnswer] {
        entries.filter { $0.key.mcp == mcp }.map(\.value.summary)
            .sorted { ($0.tool, $1.expiresAt) < ($1.tool, $0.expiresAt) }
    }

    /// The calls that were answered without asking the MCP.
    func hitCount(of mcp: String) -> Int { hits[mcp] ?? 0 }

    /// The last thing that kept an answer of an MCP out of the cache.
    func notice(about mcp: String) -> CacheNotice? { notices[mcp] }

    /// Forgets the answers of an MCP, or of one of its tools. Calls that are running still get
    /// their answer, but it is not kept.
    ///
    /// - Parameter cause: The tool whose call is the reason. Nil when the user is.
    func clear(_ mcp: String, tool: String? = nil, because cause: String? = nil) {
        func isCleared(_ key: Key) -> Bool { key.mcp == mcp && (tool == nil || key.tool == tool) }
        let running = requests.keys.filter(isCleared)
        for key in running { requests[key] = nil }
        let cleared = entries.keys.filter(isCleared)
        cleared.forEach(remove)
        if let cause {
            // Nothing was lost, so there is nothing to explain.
            guard !running.isEmpty || !cleared.isEmpty else { return }
            notices[mcp] = .cleared(by: cause)
        } else {
            notices[mcp] = nil
        }
        onChange()
    }

    /// Forgets everything about an MCP, its count of hits included.
    func forget(_ mcp: String) {
        clear(mcp)
        hits[mcp] = nil
    }

    private func notify(_ notice: CacheNotice, about mcp: String) {
        notices[mcp] = notice
        onChange()
    }

    private func countHit(of key: Key) {
        hits[key.mcp, default: 0] += 1
        onChange()
    }

    private func store(
        _ result: CallTool.Result, summary: CachedAnswer, for key: Key, limit: Duration,
        measurements: Measurements
    ) {
        guard summary.size <= capacity.answerSize else {
            return notify(.tooLarge(key.tool), about: key.mcp)
        }
        switch notices[key.mcp] {
        // Of another tool, which still has none.
        case .error(let tool) where tool != key.tool, .tooLarge(let tool) where tool != key.tool: break
        default: notices[key.mcp] = nil
        }
        remove(key)
        let expiration = ContinuousClock.now + limit
        let timer = Task { [weak self] in
            guard (try? await Task.sleep(until: expiration, clock: .continuous)) != nil else { return }
            self?.expire(key, id: summary.id)
        }
        entries[key] = Entry(
            measurements: measurements, result: result, summary: summary, expiration: expiration, timer: timer, lastUse: .now)
        size += summary.size
        while size > capacity.size || entries.count > capacity.count,
            let oldest = entries.min(by: { $0.value.lastUse < $1.value.lastUse })
        {
            remove(oldest.key)
        }
        onChange()
    }

    private func expire(_ key: Key, id: CachedAnswer.ID) {
        guard entries[key]?.summary.id == id else { return }
        remove(key)
        onChange()
    }

    private func remove(_ key: Key) {
        guard let entry = entries.removeValue(forKey: key) else { return }
        entry.timer.cancel()
        size -= entry.summary.size
    }

    /// Outside the actor: an answer can have megabytes.
    @concurrent private nonisolated static func summary(
        of result: CallTool.Result, for key: Key, limit: Duration
    ) async -> CachedAnswer? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let answer = try? encoder.encode(result), let arguments = try? encoder.encode(key.arguments)
        else { return nil }
        return CachedAnswer(
            id: UUID(), tool: key.tool,
            arguments: key.arguments.isEmpty
                ? nil : String(String(decoding: arguments, as: UTF8.self).prefix(CachedAnswer.maximumArgumentsLength)),
            size: answer.count + arguments.count, expiresAt: .now + TimeInterval(limit.components.seconds))
    }
}

/// One call to an MCP, and everyone who waits for its answer.
@HubActor
private final class SharedRequest {
    let measurements = ResponseCache.Measurements()
    private var callers: [UUID: CheckedContinuation<CallTool.Result, any Error>] = [:]
    private var task: Task<Void, Never>?
    /// Whether everyone who waited has cancelled, and so the call too.
    private(set) var isAbandoned = false

    func start(_ operation: @escaping @HubActor () async throws -> CallTool.Result) {
        task = Task {
            let answer: Swift.Result<CallTool.Result, any Error>
            do {
                answer = .success(try await operation())
            } catch {
                answer = .failure(error)
            }
            let waiting = callers.values
            callers = [:]
            for caller in waiting { caller.resume(with: answer) }
        }
    }

    /// Waits for the answer. Someone who cancels leaves at once, and the call goes on for the others.
    func answer() async throws -> CallTool.Result {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { callers[id] = $0 }
        } onCancel: {
            Task { await self.leave(id) }
        }
    }

    private func leave(_ id: UUID) {
        guard let caller = callers.removeValue(forKey: id) else { return }
        if callers.isEmpty {
            isAbandoned = true
            task?.cancel()
        }
        caller.resume(throwing: CancellationError())
    }
}
