import Darwin
import Foundation
import SQLite3
import Synchronization

/// A single completion order across MCPs, with independent retention per MCP.
/// Only the live history is dirty-tracked. A slow disk cannot build up a backlog
/// of snapshots or keep evicted events alive beyond the single in-flight batch.
@HubActor
final class ActivityHistory {
    private(set) var events: [ToolActivity] = []
    private(set) var problem: String?
    private var counts: [String: Int] = [:]
    private var sequence: Int64 = 0
    private var positions: [UUID: Int64] = [:]
    private var dirty: [UUID: Row] = [:]
    private var scheduled: Task<Void, Never>?
    private var writing: UUID?
    private let disk: ActivityStore
    private let changed: () -> Void
    private let limits: ActivityMeasurements.Limits
    private(set) lazy var measurements = ActivityMeasurements(limits: limits) { [weak self] ids, counts in
        self?.update(ids, counts)
    }

    init(url: URL, limits: ActivityMeasurements.Limits = .init(), changed: @escaping () -> Void = {}) {
        self.changed = changed
        self.limits = limits
        disk = ActivityStore(url: url)
        do {
            let saved = try disk.load()
            for event in saved { remember(event) }
            sequence = try disk.lastSequence()
        } catch {
            problem = "Saved history couldn’t be read. New calls will stay in memory until you clear history or quit."
        }
    }

    private func remember(_ event: ToolActivity) {
        if counts[event.mcp, default: 0] == ToolActivity.limit {
            if let oldest = events.firstIndex(where: { $0.mcp == event.mcp }) {
                let id = events.remove(at: oldest).id
                measurements.forget(id)
                positions[id] = nil
                dirty[id] = nil
            }
        } else {
            counts[event.mcp, default: 0] += 1
        }
        events.append(event)
    }

    func append(_ event: ToolActivity) {
        remember(event)
        sequence += 1
        positions[event.id] = sequence
        markDirty(event)
    }

    private func update(_ ids: [UUID], _ counts: TrafficTokens.Counts) {
        var updated = false
        for id in ids where positions[id] != nil {
            guard let index = events.lastIndex(where: { $0.id == id }) else { continue }
            events[index].requestTokens = counts.request
            events[index].responseTokens = counts.response
            markDirty(events[index])
            updated = true
        }
        if updated { changed() }
    }

    private func markDirty(_ event: ToolActivity) {
        guard problem == nil, let index = positions[event.id] else { return }
        dirty[event.id] = Row(sequence: index, event: event)
        guard scheduled == nil, writing == nil else { return }
        scheduled = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
            self?.scheduled = nil
            self?.writeNextBatch()
        }
    }

    private func writeNextBatch() {
        guard !dirty.isEmpty, writing == nil else { return }
        let id = UUID()
        writing = id
        let rows = Array(dirty.values.sorted { $0.sequence < $1.sequence }.prefix(128))
        // Keep unacknowledged rows available for the final flush. A write may
        // finish on the disk queue before its completion runs on the hub actor.
        disk.enqueue(rows) { [weak self] success in
            Task { @HubActor in
                guard let self, self.writing == id else { return }
                self.writing = nil
                guard success else { self.failed(); return }
                // A newer version with token counts may have arrived during I/O.
                for row in rows where self.dirty[row.event.id]?.event == row.event {
                    self.dirty[row.event.id] = nil
                }
                self.writeNextBatch()
            }
        }
    }

    private func failed() {
        dirty.removeAll()
        problem = "History couldn’t be saved. New calls will stay in memory until you clear history or quit."
        changed()
    }

    /// Drain measurements on normal shutdown, up to the app's shutdown deadline.
    /// Persist even the calls whose counts are still missing.
    func finish(timeout: Duration = .seconds(2)) async {
        let deadline = ContinuousClock.now + timeout
        while measurements.pending > 0 && ContinuousClock.now < deadline && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(5))
        }
        measurements.discardWaiting()
        positions.removeAll()
        scheduled?.cancel()
        scheduled = nil
        writing = nil
        do { try disk.finish(dirty.values.sorted { $0.sequence < $1.sequence }) }
        catch { failed() }
        dirty.removeAll()
    }

    func clear() throws {
        try disk.clear()
        scheduled?.cancel()
        scheduled = nil
        writing = nil
        measurements.discardWaiting()
        positions.removeAll()
        dirty.removeAll()
        events.removeAll()
        counts.removeAll()
        problem = nil
    }
}

private struct Row: Sendable {
    let sequence: Int64
    let event: ToolActivity
}

/// Serialized disk access. Only clear and shutdown wait for a pending write.
private final class ActivityStore: Sendable {
    private let queue = DispatchQueue(label: "routehub.activity", qos: .utility)
    private let database = Mutex<ActivityDatabase?>(nil)
    private let url: URL

    init(url: URL) { self.url = url }

    func load() throws -> [ToolActivity] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try database.withLock { db in
            let opened = try ActivityDatabase(url: url)
            let events = try opened.load()
            db = opened
            return events
        }
    }

    func lastSequence() throws -> Int64 {
        try database.withLock { try $0?.lastSequence() ?? 0 }
    }

    private func save(_ rows: [Row]) throws {
        guard !rows.isEmpty else { return }
        try database.withLock { db in
            if db == nil { db = try ActivityDatabase(url: url) }
            try db?.save(rows)
        }
    }

    func enqueue(_ rows: [Row], completed: @escaping @Sendable (Bool) -> Void) {
        queue.async { [self] in
            do { try save(rows); completed(true) } catch { completed(false) }
        }
    }

    func finish(_ rows: [Row]) throws {
        try queue.sync {
            defer { database.withLock { $0 = nil } }
            try save(rows)
        }
    }

    func clear() throws {
        try queue.sync {
            database.withLock { $0 = nil }
            for suffix in ["-journal", ""] {
                if unlink(url.path + suffix) != 0 && errno != ENOENT {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            }
        }
    }
}

/// SQLite keeps inserts and eviction atomic without rewriting thousands of calls.
/// Only the metadata in ToolActivity crosses the persistence boundary.
private final class ActivityDatabase {
    private let db: OpaquePointer
    private enum Failure: Error { case database }

    init(url: URL) throws {
        var handle: OpaquePointer?
        // NOFOLLOW also rejects symlinked parent directories (including /var on macOS).
        guard let directory = realpath(url.deletingLastPathComponent().path, nil) else {
            throw Failure.database
        }
        defer { free(directory) }
        let path = String(cString: directory) + "/" + url.lastPathComponent
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOFOLLOW
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK, let handle else {
            sqlite3_close(handle)
            throw Failure.database
        }
        db = handle
        // A concurrent reader can briefly hold the rollback journal lock.
        // Retry on the disk queue instead of treating that as a persistent failure.
        let setup = """
            PRAGMA busy_timeout = 1000;
            PRAGMA journal_mode = DELETE;
            PRAGMA secure_delete = ON;
            CREATE TABLE IF NOT EXISTS calls (
                sequence INTEGER PRIMARY KEY, mcp TEXT NOT NULL, event BLOB NOT NULL
            );
            CREATE INDEX IF NOT EXISTS by_mcp ON calls(mcp, sequence);
            CREATE TEMP TRIGGER retain_recent AFTER INSERT ON calls BEGIN
                DELETE FROM calls WHERE mcp = NEW.mcp AND sequence <= (
                    SELECT sequence FROM calls WHERE mcp = NEW.mcp
                    ORDER BY sequence DESC LIMIT 1 OFFSET \(ToolActivity.limit)
                );
            END;
            """
        guard chmod(path, 0o600) == 0, sqlite3_exec(db, setup, nil, nil, nil) == SQLITE_OK else {
            throw Failure.database
        }
    }

    deinit { sqlite3_close(db) }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw Failure.database
        }
        return statement
    }

    func load() throws -> [ToolActivity] {
        let statement = try prepare("SELECT event FROM calls ORDER BY sequence")
        defer { sqlite3_finalize(statement) }
        let decoder = JSONDecoder()
        var events: [ToolActivity] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return events }
            guard result == SQLITE_ROW, let bytes = sqlite3_column_blob(statement, 0) else {
                throw Failure.database
            }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
            let event = try decoder.decode(ToolActivity.self, from: data)
            guard event.duration >= .zero, event.duration < .seconds(Int.max / ToolActivity.limit) else {
                throw Failure.database
            }
            events.append(event)
        }
    }

    func lastSequence() throws -> Int64 {
        let statement = try prepare("SELECT max(sequence) FROM calls")
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { throw Failure.database }
        return sqlite3_column_int64(statement, 0)
    }

    func save(_ rows: [Row]) throws {
        // Explicit sequence numbers let late token counts replace the original
        // event without moving it to the end or changing the retention order.
        let statement = try prepare("INSERT OR REPLACE INTO calls (sequence, mcp, event) VALUES (?, ?, ?)")
        defer { sqlite3_finalize(statement) }
        guard sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else { throw Failure.database }
        do {
            let encoder = JSONEncoder()
            for row in rows {
                let data = try encoder.encode(row.event)
                try row.event.mcp.withCString { name in
                    try data.withUnsafeBytes { bytes in
                        defer { sqlite3_reset(statement); sqlite3_clear_bindings(statement) }
                        guard sqlite3_bind_int64(statement, 1, row.sequence) == SQLITE_OK,
                            sqlite3_bind_text(statement, 2, name, -1, nil) == SQLITE_OK,
                            sqlite3_bind_blob(statement, 3, bytes.baseAddress, Int32(bytes.count), nil) == SQLITE_OK,
                            sqlite3_step(statement) == SQLITE_DONE
                        else { throw Failure.database }
                    }
                }
            }
            guard sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK else { throw Failure.database }
        } catch {
            sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
            throw error
        }
    }
}
