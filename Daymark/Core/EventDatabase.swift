import Foundation
import SQLite3

/// Owned exclusively by Journal. The relational index and pending deletes commit together.
final class EventDatabase {
    private var db: OpaquePointer?
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    init(_ url: URL) throws {
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK
        else { sqlite3_close(db); db = nil; throw JournalError.invalid }
        try run("PRAGMA secure_delete=ON")
        try run("PRAGMA synchronous=FULL")
        try run("CREATE TABLE IF NOT EXISTS body(seq INTEGER PRIMARY KEY AUTOINCREMENT,id TEXT UNIQUE NOT NULL,start REAL NOT NULL,payload BLOB NOT NULL)")
        try run("CREATE INDEX IF NOT EXISTS bodyTime ON body(start)")
        try run("CREATE TABLE IF NOT EXISTS bodyState(key TEXT PRIMARY KEY,value BLOB NOT NULL)")
        try run("CREATE TABLE IF NOT EXISTS bodyBlocked(id TEXT PRIMARY KEY)")
        try run("CREATE TABLE IF NOT EXISTS record(id TEXT PRIMARY KEY, occurred REAL NOT NULL, payload BLOB NOT NULL)")
        try run("CREATE TABLE IF NOT EXISTS processing(eventID TEXT PRIMARY KEY, payload BLOB NOT NULL)")
        try run("CREATE TABLE IF NOT EXISTS syncBlock(id TEXT PRIMARY KEY)")
        try run("CREATE INDEX IF NOT EXISTS by_time ON record(occurred DESC)")
        try run("CREATE TABLE IF NOT EXISTS state(singleton INTEGER PRIMARY KEY CHECK(singleton=1), version INTEGER, pending BLOB)")
    }
    deinit { sqlite3_close(db) }
    private func run(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw JournalError.invalid }
    }
    private func statement(_ sql: String, _ body: (OpaquePointer) throws -> Void) throws {
        var pointer: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &pointer, nil) == SQLITE_OK, let pointer else {
            throw JournalError.invalid
        }
        defer { sqlite3_finalize(pointer) }
        try body(pointer)
    }
    private func blob(_ stmt: OpaquePointer, _ column: Int32) throws -> Data {
        guard let ptr = sqlite3_column_blob(stmt, column) else { throw JournalError.invalid }
        return Data(bytes: ptr, count: Int(sqlite3_column_bytes(stmt, column)))
    }
    func read() throws -> (rows: [Data], pending: Data)? {
        var pending: Data?
        try statement("SELECT version,pending FROM state") { s in
            let code = sqlite3_step(s)
            if code == SQLITE_DONE { return }
            guard code == SQLITE_ROW, sqlite3_column_int(s,0) == 2 else { throw JournalError.invalid }
            pending = try blob(s,1)
        }
        var rows: [Data] = []
        try statement("SELECT payload FROM record ORDER BY occurred DESC,rowid") { s in
            while true {
                let code = sqlite3_step(s)
                if code == SQLITE_DONE { break }
                guard code == SQLITE_ROW else { throw JournalError.invalid }
                rows.append(try blob(s,0))
            }
        }
        guard let pending else {
            guard rows.isEmpty else { throw JournalError.invalid }
            return nil
        }
        return (rows, pending)
    }
    func derivedRows() throws -> [Data] {
        var result: [Data] = []
        try statement("SELECT payload FROM processing ORDER BY eventID") { stmt in
            while true {
                let code = sqlite3_step(stmt)
                if code == SQLITE_DONE { break }
                guard code == SQLITE_ROW else { throw JournalError.invalid }
                result.append(try blob(stmt,0))
            }
        }
        return result
    }
    func syncBlocks() throws -> Set<UUID> {
        var ids = Set<UUID>()
        try statement("SELECT id FROM syncBlock") { stmt in
            while true {
                let code = sqlite3_step(stmt)
                if code == SQLITE_DONE { break }
                guard code == SQLITE_ROW, let text = sqlite3_column_text(stmt,0),
                      let id = UUID(uuidString: String(cString: text)) else { throw JournalError.invalid }
                ids.insert(id)
            }
        }
        return ids
    }
    func apply(_ changes: [(LifeEvent,Data)], removed: Set<UUID>, pending: Data,
               derived: [UUID: Data] = [:], purged: Set<UUID> = [], health: [HealthBlock]? = nil, clearHealth: Bool = false) throws {
        try run("BEGIN IMMEDIATE")
        do {
            if clearHealth {
                try run("INSERT OR IGNORE INTO bodyBlocked SELECT id FROM body")
                try run("DELETE FROM body")
                try run("DELETE FROM bodyState")
            }
            if let health {
                for block in health { try insertBody(block.records(), restoring: true) }
            }
            for id in removed.union(purged) {
                // Never silently bring back removed records or cleared analyses.
                try statement("INSERT OR IGNORE INTO syncBlock VALUES(?)") { s in
                    sqlite3_bind_text(s,1,id.uuidString,-1,transient)
                    guard sqlite3_step(s) == SQLITE_DONE else { throw JournalError.invalid }
                }
                try statement("DELETE FROM processing WHERE eventID=?") { s in
                    sqlite3_bind_text(s,1,id.uuidString,-1,transient)
                    guard sqlite3_step(s) == SQLITE_DONE else { throw JournalError.invalid }
                }
            }
            for (id, bytes) in derived {
                try statement("INSERT OR REPLACE INTO processing VALUES(?,?)") { s in
                    sqlite3_bind_text(s,1,id.uuidString,-1,transient)
                    _ = bytes.withUnsafeBytes { sqlite3_bind_blob(s,2,$0.baseAddress,Int32(bytes.count),transient) }
                    guard sqlite3_step(s) == SQLITE_DONE else { throw JournalError.invalid }
                }
            }
            for id in removed {
                try statement("DELETE FROM record WHERE id=?") { s in
                    sqlite3_bind_text(s,1,id.uuidString,-1,transient)
                    guard sqlite3_step(s) == SQLITE_DONE else { throw JournalError.invalid }
                }
            }
            for (item,bytes) in changes {
                try statement("INSERT INTO record VALUES(?,?,?) ON CONFLICT(id) DO UPDATE SET occurred=excluded.occurred,payload=excluded.payload") { s in
                    sqlite3_bind_text(s,1,item.id.uuidString,-1,transient)
                    sqlite3_bind_double(s,2,item.occurredAt.timeIntervalSince1970)
                    _ = bytes.withUnsafeBytes { sqlite3_bind_blob(s,3,$0.baseAddress,Int32(bytes.count),transient) }
                    guard sqlite3_step(s) == SQLITE_DONE else { throw JournalError.invalid }
                }
            }
            try statement("INSERT OR REPLACE INTO state VALUES(1,2,?)") { s in
                _ = pending.withUnsafeBytes { sqlite3_bind_blob(s,1,$0.baseAddress,Int32(pending.count),transient) }
                guard sqlite3_step(s) == SQLITE_DONE else { throw JournalError.invalid }
            }
            try run("COMMIT")
        } catch { try? run("ROLLBACK"); throw error }
    }
}

extension EventDatabase {
    func healthInfo() throws -> HealthInventory {
        var result = HealthInventory()
        try statement("SELECT COUNT(*),MIN(start),MAX(start) FROM body") { s in
            guard sqlite3_step(s) == SQLITE_ROW else { throw JournalError.invalid }
            result.count = Int(sqlite3_column_int64(s,0))
            if result.count > 0 {
                result.first = Date(timeIntervalSince1970: sqlite3_column_double(s,1))
                result.last = Date(timeIntervalSince1970: sqlite3_column_double(s,2))
            }
        }
        return result
    }

    func healthState(_ key: String) throws -> Data? {
        var result: Data?
        try statement("SELECT value FROM bodyState WHERE key=?") { s in
            sqlite3_bind_text(s,1,key,-1,transient)
            let code = sqlite3_step(s)
            if code == SQLITE_ROW { result = try blob(s,0) }
            else if code != SQLITE_DONE { throw JournalError.invalid }
        }
        return result
    }

    private func setHealthState(_ key: String, _ bytes: Data) throws {
        try statement("INSERT OR REPLACE INTO bodyState VALUES(?,?)") { s in
            sqlite3_bind_text(s,1,key,-1,transient)
            _ = bytes.withUnsafeBytes { sqlite3_bind_blob(s,2,$0.baseAddress,Int32(bytes.count),transient) }
            guard sqlite3_step(s) == SQLITE_DONE else { throw JournalError.invalid }
        }
    }

    func healthSource() throws -> UUID {
        if let data = try healthState("identity") { return try JSONDecoder().decode(UUID.self,from: data) }
        let id = UUID()
        try setHealthState("identity", JSONEncoder().encode(id))
        return id
    }

    func bodyRows(day: DateInterval) throws -> [HealthRecord] {
        var result: [HealthRecord] = []
        try statement("SELECT payload FROM body WHERE start>=? AND start<? ORDER BY start DESC") { s in
            sqlite3_bind_double(s,1,day.start.timeIntervalSince1970)
            sqlite3_bind_double(s,2,day.end.timeIntervalSince1970)
            while true {
                let code = sqlite3_step(s)
                if code == SQLITE_DONE { break }
                guard code == SQLITE_ROW else { throw JournalError.invalid }
                result.append(try JSONDecoder().decode(HealthRecord.self, from: blob(s,0)))
            }
        }
        return result
    }

    func bodyPage(after cursor: Int64) throws -> HealthTransfer? {
        var rows: [HealthRecord] = []
        var sequence = cursor, length = 0
        try statement("SELECT seq,payload FROM body WHERE seq>? ORDER BY seq LIMIT 512") { s in
            sqlite3_bind_int64(s,1,cursor)
            while true {
                let code = sqlite3_step(s)
                if code == SQLITE_DONE { break }
                guard code == SQLITE_ROW else { throw JournalError.invalid }
                let bytes = try blob(s,1)
                if length > 0 && length + bytes.count > 1_000_000 { break }
                length += bytes.count
                sequence = sqlite3_column_int64(s,0)
                rows.append(try JSONDecoder().decode(HealthRecord.self, from: bytes))
            }
        }
        return rows.isEmpty ? nil : try HealthTransfer(sequence: sequence, block: HealthBlock(rows))
    }

    private func insertBody(_ rows: [HealthRecord], restoring: Bool) throws {
        let sql = restoring ? "INSERT INTO body(id,start,payload) VALUES(?,?,?)" :
            "INSERT OR IGNORE INTO body(id,start,payload) SELECT ?,?,? WHERE NOT EXISTS(SELECT 1 FROM bodyBlocked WHERE id=?1)"
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try statement(sql) { s in
            for record in rows {
                try record.validate()
                try Task.checkCancellation()
                let bytes = try encoder.encode(record)
                guard bytes.count <= 19_000_000 else { throw JournalError.invalid }
                sqlite3_reset(s)
                sqlite3_bind_text(s,1,record.id.uuidString,-1,transient)
                sqlite3_bind_double(s,2,record.start)
                _ = bytes.withUnsafeBytes { sqlite3_bind_blob(s,3,$0.baseAddress,Int32(bytes.count),transient) }
                guard sqlite3_step(s) == SQLITE_DONE else { throw JournalError.invalid }
            }
        }
    }

    func saveHealth(_ rows: [HealthRecord], checkpoint: (String, Data)?) throws {
        try run("BEGIN IMMEDIATE")
        do {
            try insertBody(rows, restoring: false)
            if let (key,bytes) = checkpoint { try setHealthState(key, bytes) }
            try Task.checkCancellation()
            try run("COMMIT")
        } catch { try? run("ROLLBACK"); throw error }
    }
}
