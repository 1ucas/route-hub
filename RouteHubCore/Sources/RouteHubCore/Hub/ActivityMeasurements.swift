import DequeModule
import Foundation

/// A cached reply can arrive again before the first call's counts are ready.
/// Followers share the work, without keeping another copy of the payload.
@HubActor
final class TokenTicket {
    var counts: TrafficTokens.Counts?
    var pending: [UUID] = []
}

@HubActor
final class ActivityMeasurements {
    struct Limits: Sendable {
        var workers = 2
        var calls = 1_024
        var bytes = 128 << 20
        var uncompressedBytes = 192 << 20
        var single = 8 << 20
    }

    private struct Job {
        let payload: TrafficTokens
        let ticket: TokenTicket
    }

    private let limits: Limits
    private let measure: @Sendable (TrafficTokens) -> TrafficTokens.Counts
    private let completed: ([UUID], TrafficTokens.Counts) -> Void
    private var queue = Deque<Job>()
    private var active = 0
    private(set) var pending = 0
    private(set) var bytes = 0
    private(set) var uncompressedBytes = 0

    init(
        limits: Limits = Limits(),
        measure: @escaping @Sendable (TrafficTokens) -> TrafficTokens.Counts = { $0.measure() },
        completed: @escaping ([UUID], TrafficTokens.Counts) -> Void
    ) {
        self.limits = limits
        self.measure = measure
        self.completed = completed
    }

    /// Admission is synchronous on the hub actor. Never create a task that waits
    /// for capacity. Both budgets include running jobs, and followers use a slot.
    func submit(_ id: UUID, ticket: TokenTicket, payload: () -> TrafficTokens) {
        guard pending < limits.calls else { return }
        if !ticket.pending.isEmpty {
            ticket.pending.append(id)
            pending += 1
            return
        }
        var data = payload()
        guard data.size <= limits.single, data.size <= limits.uncompressedBytes - uncompressedBytes else { return }
        // Keep compression off the common path. Charge the raw work as well as
        // the retained bytes so highly compressible inputs cannot hide a backlog.
        if bytes >= limits.bytes / 2 { data.compressResponse() }
        guard data.size <= limits.bytes - bytes else { return }
        bytes += data.size
        uncompressedBytes += data.uncompressedSize
        pending += 1
        ticket.pending.append(id)
        queue.append(Job(payload: data, ticket: ticket))
        startNext()
    }

    private func startNext() {
        guard active < limits.workers, let job = queue.popFirst() else { return }
        active += 1
        let ticket = job.ticket
        let size = job.payload.size
        let raw = job.payload.uncompressedSize
        Task.detached(priority: .utility) { [weak self, payload = job.payload, measure] in
            let counts = measure(payload)
            await self?.finish(ticket, size: size, raw: raw, counts: counts)
        }
    }

    private func finish(_ ticket: TokenTicket, size: Int, raw: Int, counts: TrafficTokens.Counts) {
        active -= 1
        bytes -= size
        uncompressedBytes -= raw
        pending -= ticket.pending.count
        ticket.counts = counts
        let ids = ticket.pending
        ticket.pending = []
        completed(ids, counts)
        startNext()
    }

    /// Evict waiting work along with its last history row. A shared job is
    /// still useful if another agent received the same result more recently.
    func forget(_ id: UUID) {
        guard let index = queue.firstIndex(where: { $0.ticket.pending.contains(id) }) else { return }
        let ticket = queue[index].ticket
        ticket.pending.removeAll { $0 == id }
        pending -= 1
        if ticket.pending.isEmpty {
            let job = queue.remove(at: index)
            bytes -= job.payload.size
            uncompressedBytes -= job.payload.uncompressedSize
        }
    }

    func discardWaiting() {
        while let job = queue.popFirst() {
            pending -= job.ticket.pending.count
            job.ticket.pending = []
            bytes -= job.payload.size
            uncompressedBytes -= job.payload.uncompressedSize
        }
        // Active work remains charged until it exits. History ignores old IDs.
    }
}
