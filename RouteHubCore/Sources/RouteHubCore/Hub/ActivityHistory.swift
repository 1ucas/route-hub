import Darwin
import Foundation
import SQLite3

/// The hub owns the history while it holds the listener lock. Keep a single completion
/// order across MCPs, but evict only from the MCP that received a new call.
struct ActivityHistory {
    private(set) var events: [ToolActivity] = []
    private(set) var problem: String?
    private var counts: [String: Int] = [:]
    private var database: ActivityDatabase?
    private let url: URL

    init(url: URL) {
        self.url = url
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            let database = try ActivityDatabase(url: url)
            let saved = try database.load()
            for event in saved { remember(event) }
            self.database = database
        } catch {
            // Preserve an unreadable file until the user explicitly clears it.
            problem = "Saved history couldn’t be read. New calls will stay in memory until you clear history or quit."
        }
    }

    private mutating func remember(_ event: ToolActivity) {
        if counts[event.mcp, default: 0] == ToolActivity.limit {
            if let oldest = events.firstIndex(where: { $0.mcp == event.mcp }) {
                events.remove(at: oldest)
            }
        } else {
            counts[event.mcp, default: 0] += 1
        }
        events.append(event)
    }

    mutating func append(_ event: ToolActivity) {
        remember(event)
        guard problem == nil else { return }
        do {
            if database == nil { database = try ActivityDatabase(url: url) }
            try database?.insert(event)
        } catch {
            problem = "History couldn’t be saved. New calls will stay in memory until you clear history or quit."
        }
    }

    mutating func clear() throws {
        database = nil
        // Close the only connection first. Also handle an unreadable database left
        // by an interrupted write. Never recursively remove a directory at this path.
        for suffix in ["-journal", ""] {
            if unlink(url.path + suffix) != 0 && errno != ENOENT {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        self = ActivityHistory(url: url)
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
        let setup = """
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

    func insert(_ event: ToolActivity) throws {
        let data = try JSONEncoder().encode(event)
        try event.mcp.withCString { name in
            try data.withUnsafeBytes { buffer in
                let statement = try prepare("INSERT INTO calls (mcp, event) VALUES (?, ?)")
                defer { sqlite3_finalize(statement) }
                guard sqlite3_bind_text(statement, 1, name, -1, nil) == SQLITE_OK,
                    sqlite3_bind_blob(statement, 2, buffer.baseAddress, Int32(buffer.count), nil) == SQLITE_OK,
                    sqlite3_step(statement) == SQLITE_DONE
                else { throw Failure.database }
            }
        }
    }
}
