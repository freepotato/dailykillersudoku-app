import Foundation
import SQLite3

final class Store {
    private var db: OpaquePointer?
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    init() throws {
        let dir = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let path = dir.appendingPathComponent("puzzles.sqlite").path
        guard sqlite3_open(path, &db) == SQLITE_OK else { throw Failure.database }
        try execute("PRAGMA journal_mode=WAL")
        try execute("CREATE TABLE IF NOT EXISTS puzzles (id INTEGER PRIMARY KEY, date TEXT NOT NULL, difficulty INTEGER NOT NULL, board BLOB NOT NULL, solution BLOB NOT NULL)")
        try execute("CREATE TABLE IF NOT EXISTS progress (id INTEGER PRIMARY KEY, data BLOB NOT NULL, completed INTEGER NOT NULL, updated INTEGER NOT NULL)")
    }
    deinit { sqlite3_close(db) }
    enum Failure: Error { case database }
    private func execute(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw Failure.database }
    }
    private func statement<T>(_ sql: String, _ body: (OpaquePointer) throws -> T) throws -> T {
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK, let s else { throw Failure.database }
        defer { sqlite3_finalize(s) }
        return try body(s)
    }
    private func bind(_ data: Data, _ s: OpaquePointer, _ i: Int32) {
        _ = data.withUnsafeBytes { sqlite3_bind_blob(s, i, $0.baseAddress, Int32($0.count), transient) }
    }
    private func blob(_ s: OpaquePointer, _ i: Int32) -> Data {
        guard let ptr = sqlite3_column_blob(s, i) else { return Data() }
        return Data(bytes: ptr, count: Int(sqlite3_column_bytes(s, i)))
    }
    private func string(_ s: OpaquePointer, _ i: Int32) -> String {
        guard let p = sqlite3_column_text(s, i) else { return "" }
        return String(cString: p)
    }
    private func done(_ s: OpaquePointer) throws {
        guard sqlite3_step(s) == SQLITE_DONE else { throw Failure.database }
    }
    func put(_ p: Puzzle) throws {
        try statement("INSERT OR REPLACE INTO puzzles VALUES (?,?,?,?,?)") { s in
            sqlite3_bind_int64(s, 1, Int64(p.id))
            sqlite3_bind_text(s, 2, p.date, -1, transient)
            sqlite3_bind_int(s, 3, Int32(p.difficulty))
            bind(p.board, s, 4); bind(p.solution, s, 5)
            try done(s)
        }
    }
    func puzzle(_ id: Int) throws -> Puzzle? {
        try statement("SELECT date,difficulty,board,solution FROM puzzles WHERE id=?") { s in
            sqlite3_bind_int64(s, 1, Int64(id))
            guard sqlite3_step(s) == SQLITE_ROW else { return nil }
            return Puzzle(id: id, date: string(s, 0), difficulty: Int(sqlite3_column_int(s, 1)), board: blob(s, 2), solution: blob(s, 3))
        }
    }
    func progress(_ id: Int, count: Int) throws -> Progress {
        try statement("SELECT data FROM progress WHERE id=?") { s in
            sqlite3_bind_int64(s, 1, Int64(id))
            guard sqlite3_step(s) == SQLITE_ROW else { return Progress(count: count) }
            let bytes = Array(blob(s, 0))
            guard bytes.count == 1 + 3*count else { return Progress(count: count) }
            var p = Progress(count: count)
            p.completed = bytes[0] != 0
            for i in 0..<count {
                p.values[i] = bytes[1+3*i]
                p.notes[i] = UInt16(bytes[2+3*i]) | (UInt16(bytes[3+3*i]) << 8)
            }
            return p
        }
    }
    func save(_ p: Progress, id: Int) throws {
        var bytes: [UInt8] = [p.completed ? 1 : 0]
        for i in p.values.indices {
            bytes.append(p.values[i])
            bytes.append(UInt8(truncatingIfNeeded: p.notes[i]))
            bytes.append(UInt8(truncatingIfNeeded: p.notes[i] >> 8))
        }
        let data = Data(bytes)
        try statement("INSERT OR REPLACE INTO progress VALUES (?,?,?,?)") { s in
            sqlite3_bind_int64(s, 1, Int64(id)); bind(data, s, 2)
            sqlite3_bind_int(s, 3, p.completed ? 1 : 0)
            sqlite3_bind_int64(s, 4, Int64(Date().timeIntervalSince1970 * 1000))
            try done(s)
        }
    }
    func lastModified() throws -> Int? {
        try statement("SELECT id,completed FROM progress ORDER BY updated DESC LIMIT 1") { s in
            sqlite3_step(s) == SQLITE_ROW && sqlite3_column_int(s, 1) == 0 ? Int(sqlite3_column_int64(s, 0)) : nil
        }
    }
    func count() throws -> Int {
        try statement("SELECT COUNT(*) FROM puzzles") { s in
            _ = sqlite3_step(s); return Int(sqlite3_column_int64(s, 0))
        }
    }
    func rows(search: String, offset: Int) throws -> [PuzzleRow] {
        try statement("SELECT p.id,p.date,p.difficulty,COALESCE(g.completed,0),g.id FROM puzzles p LEFT JOIN progress g ON p.id=g.id WHERE (?='' OR CAST(p.id AS TEXT) LIKE ? OR p.date LIKE ?) ORDER BY p.id DESC LIMIT 100 OFFSET ?") { s in
            sqlite3_bind_text(s, 1, search, -1, transient)
            let pattern = "%" + search + "%"
            sqlite3_bind_text(s, 2, pattern, -1, transient); sqlite3_bind_text(s, 3, pattern, -1, transient)
            sqlite3_bind_int64(s, 4, Int64(offset))
            var rows: [PuzzleRow] = []
            while sqlite3_step(s) == SQLITE_ROW {
                rows.append(PuzzleRow(id: Int(sqlite3_column_int64(s, 0)), date: string(s, 1), difficulty: Int(sqlite3_column_int(s, 2)), completed: sqlite3_column_int(s, 3) != 0, started: sqlite3_column_type(s, 4) != SQLITE_NULL))
            }
            return rows
        }
    }
}
