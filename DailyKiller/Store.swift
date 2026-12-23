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
        try execute("CREATE TABLE IF NOT EXISTS site_stats (id INTEGER PRIMARY KEY, attempted INTEGER NOT NULL, solved INTEGER NOT NULL, no_hints INTEGER NOT NULL, updated INTEGER NOT NULL, avg_minutes INTEGER)")
        // Per-puzzle solving clock. Kept in its own table so checkpointing the
        // timer never rewrites the progress blob, and so the statistics screen
        // can average finished times without decoding any board.
        try execute("CREATE TABLE IF NOT EXISTS clock (id INTEGER PRIMARY KEY, seconds INTEGER NOT NULL)")
        try migrate()
    }
    // Lightweight additive migrations for pre-existing on-disk databases.
    private func migrate() throws {
        var columns = Set<String>()
        try statement("PRAGMA table_info(site_stats)") { s in
            while sqlite3_step(s) == SQLITE_ROW { columns.insert(string(s, 1)) }
        }
        if !columns.contains("avg_minutes") {
            try execute("ALTER TABLE site_stats ADD COLUMN avg_minutes INTEGER")
        }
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
    // Existence check that avoids pulling both board/solution BLOBs into memory.
    func puzzleExists(_ id: Int) throws -> Bool {
        try statement("SELECT 1 FROM puzzles WHERE id=? LIMIT 1") { s in
            sqlite3_bind_int64(s, 1, Int64(id))
            return sqlite3_step(s) == SQLITE_ROW
        }
    }
    private func decodeProgress(_ data: Data, count: Int) -> Progress {
        let bytes = Array(data)
        guard bytes.count == 1 + 3*count else { return Progress(count: count) }
        var p = Progress(count: count)
        p.completed = bytes[0] != 0
        for i in 0..<count {
            p.values[i] = bytes[1+3*i]
            p.notes[i] = UInt16(bytes[2+3*i]) | (UInt16(bytes[3+3*i]) << 8)
        }
        return p
    }
    func progress(_ id: Int, count: Int) throws -> Progress {
        try statement("SELECT data FROM progress WHERE id=?") { s in
            sqlite3_bind_int64(s, 1, Int64(id))
            guard sqlite3_step(s) == SQLITE_ROW else { return Progress(count: count) }
            return decodeProgress(blob(s, 0), count: count)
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
    // MARK: solving clock
    func setClock(_ seconds: Int, id: Int) throws {
        try statement("INSERT OR REPLACE INTO clock VALUES (?,?)") { s in
            sqlite3_bind_int64(s, 1, Int64(id))
            sqlite3_bind_int64(s, 2, Int64(max(0, seconds)))
            try done(s)
        }
    }
    func clock(_ id: Int) throws -> Int? {
        try statement("SELECT seconds FROM clock WHERE id=?") { s in
            sqlite3_bind_int64(s, 1, Int64(id))
            guard sqlite3_step(s) == SQLITE_ROW else { return nil }
            return Int(sqlite3_column_int64(s, 0))
        }
    }
    // Solved / attempted counts plus the average finishing time per difficulty
    // band. Bands follow the app's own difficulty scale: 1-4 easy, 5-6 medium,
    // 7-9 hard, 10 expert.
    func solveStats() throws -> SolveStats {
        var attempted = 0, completed = 0
        try statement("SELECT COUNT(*), COALESCE(SUM(completed),0) FROM progress") { s in
            _ = sqlite3_step(s)
            attempted = Int(sqlite3_column_int64(s, 0))
            completed = Int(sqlite3_column_int64(s, 1))
        }
        var totals = [Int](repeating: 0, count: DifficultyBand.allCases.count)
        var counts = [Int](repeating: 0, count: DifficultyBand.allCases.count)
        try statement("SELECT p.difficulty, c.seconds FROM progress g JOIN puzzles p ON p.id=g.id JOIN clock c ON c.id=g.id WHERE g.completed=1 AND c.seconds>0") { s in
            while sqlite3_step(s) == SQLITE_ROW {
                let difficulty = Int(sqlite3_column_int(s, 0))
                let seconds = Int(sqlite3_column_int64(s, 1))
                guard let band = DifficultyBand.band(for: difficulty) else { continue }
                totals[band.rawValue] += seconds
                counts[band.rawValue] += 1
            }
        }
        var averages: [DifficultyBand: Int?] = [:]
        for band in DifficultyBand.allCases {
            let n = counts[band.rawValue]
            averages[band] = n == 0 ? nil : totals[band.rawValue] / n
        }
        return SolveStats(completed: completed, attempted: attempted, averageSeconds: averages)
    }
    func count() throws -> Int {
        try statement("SELECT COUNT(*) FROM puzzles") { s in
            _ = sqlite3_step(s); return Int(sqlite3_column_int64(s, 0))
        }
    }
    func completedCount() throws -> Int {
        try statement("SELECT COUNT(*) FROM progress WHERE completed=1") { s in
            _ = sqlite3_step(s); return Int(sqlite3_column_int64(s, 0))
        }
    }
    func saveStats(_ stats: PuzzleStats, id: Int) throws {
        // Explicit column list: on migrated databases avg_minutes was appended
        // AFTER updated by ALTER TABLE, so positional VALUES would swap them.
        try statement("INSERT OR REPLACE INTO site_stats (id, attempted, solved, no_hints, avg_minutes, updated) VALUES (?,?,?,?,?,?)") { s in
            sqlite3_bind_int64(s, 1, Int64(id))
            sqlite3_bind_int64(s, 2, Int64(stats.attempted))
            sqlite3_bind_int64(s, 3, Int64(stats.solved))
            sqlite3_bind_int64(s, 4, Int64(stats.noHints))
            if let avg = stats.averageMinutes {
                sqlite3_bind_int64(s, 5, Int64(avg))
            } else {
                sqlite3_bind_null(s, 5)
            }
            sqlite3_bind_int64(s, 6, Int64(Date().timeIntervalSince1970 * 1000))
            try done(s)
        }
    }
    func stats(_ id: Int) throws -> PuzzleStats? {
        try statement("SELECT attempted,solved,no_hints,avg_minutes FROM site_stats WHERE id=?") { s in
            sqlite3_bind_int64(s, 1, Int64(id))
            guard sqlite3_step(s) == SQLITE_ROW else { return nil }
            let avg = sqlite3_column_type(s, 3) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(s, 3))
            return PuzzleStats(attempted: Int(sqlite3_column_int64(s, 0)),
                               solved: Int(sqlite3_column_int64(s, 1)),
                               noHints: Int(sqlite3_column_int64(s, 2)),
                               averageMinutes: avg)
        }
    }
    private func readRow(_ s: OpaquePointer) -> PuzzleRow {
        let id = Int(sqlite3_column_int64(s, 0))
        let board = blob(s, 5)
        let kind = board.first.map { Int($0 & 15) } ?? 0
        var stats: PuzzleStats?
        if sqlite3_column_type(s, 6) != SQLITE_NULL {
            let avg = sqlite3_column_type(s, 9) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(s, 9))
            stats = PuzzleStats(attempted: Int(sqlite3_column_int64(s, 6)),
                                solved: Int(sqlite3_column_int64(s, 7)),
                                noHints: Int(sqlite3_column_int64(s, 8)),
                                averageMinutes: avg)
        }
        return PuzzleRow(id: id,
                         date: string(s, 1),
                         difficulty: Int(sqlite3_column_int(s, 2)),
                         completed: sqlite3_column_int(s, 3) != 0,
                         started: sqlite3_column_type(s, 4) != SQLITE_NULL,
                         kind: kind,
                         stats: stats)
    }
    // Only the first board byte (which packs kind in its low nibble) is needed
    // for list rows; substr prevents loading every full board BLOB during scan.
    private static let rowColumns = "p.id,p.date,p.difficulty,COALESCE(g.completed,0),g.id,substr(p.board,1,1),st.attempted,st.solved,st.no_hints,st.avg_minutes"
    private static let rowJoins = "FROM puzzles p LEFT JOIN progress g ON p.id=g.id LEFT JOIN site_stats st ON st.id=p.id"
    private enum SQLArg {
        case text(String)
        case int(Int)
    }

    func rows(search: String, difficulty: Int?, kind: Int?, status: PuzzleStatusFilter?, offset: Int) throws -> [PuzzleRow] {
        var clauses: [String] = []
        var args: [SQLArg] = []
        if !search.isEmpty {
            clauses.append("(CAST(p.id AS TEXT) LIKE ? OR p.date LIKE ?)")
            let pattern = "%" + search + "%"
            args.append(.text(pattern)); args.append(.text(pattern))
        }
        if let difficulty {
            clauses.append("p.difficulty = ?")
            args.append(.int(difficulty))
        }
        if let kind {
            // First board byte is the kind (0/1/2): substr() returns a BLOB,
            // so hex() converts it to "00"/"01"/"02" before CAST.
            clauses.append("(CAST(hex(substr(p.board,1,1)) AS INTEGER) % 16) = ?")
            args.append(.int(kind))
        }
        if let status {
            switch status {
            case .notStarted: clauses.append("g.id IS NULL")
            case .inProgress: clauses.append("g.id IS NOT NULL AND COALESCE(g.completed,0) = 0")
            case .completed: clauses.append("COALESCE(g.completed,0) = 1")
            }
        }
        let whereClause = clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator: " AND ")
        let sql = "SELECT \(Self.rowColumns) \(Self.rowJoins)\(whereClause) ORDER BY p.id DESC LIMIT 100 OFFSET ?"
        return try statement(sql) { s in
            for (index, arg) in args.enumerated() {
                let i = Int32(index + 1)
                switch arg {
                case .text(let value): sqlite3_bind_text(s, i, value, -1, transient)
                case .int(let value): sqlite3_bind_int(s, i, Int32(value))
                }
            }
            sqlite3_bind_int64(s, Int32(args.count + 1), Int64(offset))
            var rows: [PuzzleRow] = []
            while sqlite3_step(s) == SQLITE_ROW { rows.append(readRow(s)) }
            return rows
        }
    }
    // Recent rows additionally carry the full puzzle and the saved progress
    // blob so the home feed can render a read-only board snapshot.
    private static let recentColumns =
        "p.id,p.date,p.difficulty,COALESCE(g.completed,0),g.id,p.board,p.solution,g.data,st.attempted,st.solved,st.no_hints,st.avg_minutes"
    private func readRecentRow(_ s: OpaquePointer) -> PuzzleRow {
        let id = Int(sqlite3_column_int64(s, 0))
        let date = string(s, 1)
        let difficulty = Int(sqlite3_column_int(s, 2))
        let board = blob(s, 5)
        let solution = blob(s, 6)
        // Defensive: a missing/truncated/corrupt board BLOB would make
        // Puzzle.count trap on board[1]. Surface a lightweight row instead of
        // crashing the whole home feed.
        guard Puzzle.validate(board, solution) else {
            return PuzzleRow(id: id,
                             date: date,
                             difficulty: difficulty,
                             completed: sqlite3_column_int(s, 3) != 0,
                             started: sqlite3_column_type(s, 4) != SQLITE_NULL,
                             kind: board.first.map { Int($0 & 15) } ?? 0,
                             stats: nil)
        }
        let puzzle = Puzzle(id: id,
                            date: date,
                            difficulty: difficulty,
                            board: board,
                            solution: solution)
        let savedProgress = decodeProgress(blob(s, 7), count: puzzle.count)
        var stats: PuzzleStats?
        if sqlite3_column_type(s, 8) != SQLITE_NULL {
            let avg = sqlite3_column_type(s, 11) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(s, 11))
            stats = PuzzleStats(attempted: Int(sqlite3_column_int64(s, 8)),
                                solved: Int(sqlite3_column_int64(s, 9)),
                                noHints: Int(sqlite3_column_int64(s, 10)),
                                averageMinutes: avg)
        }
        return PuzzleRow(id: id,
                         date: date,
                         difficulty: difficulty,
                         completed: sqlite3_column_int(s, 3) != 0,
                         started: sqlite3_column_type(s, 4) != SQLITE_NULL,
                         kind: puzzle.kind,
                         stats: stats,
                         puzzle: puzzle,
                         savedProgress: savedProgress)
    }
    // Every puzzle with a progress row, newest modification first. This is the
    // home "Recent" feed; it grows unbounded and pages through `limit` chunks.
    func recentRows(offset: Int, limit: Int) throws -> [PuzzleRow] {
        try statement("SELECT \(Self.recentColumns) FROM progress g JOIN puzzles p ON p.id=g.id LEFT JOIN site_stats st ON st.id=p.id ORDER BY g.updated DESC LIMIT ? OFFSET ?") { s in
            sqlite3_bind_int64(s, 1, Int64(limit))
            sqlite3_bind_int64(s, 2, Int64(offset))
            var rows: [PuzzleRow] = []
            while sqlite3_step(s) == SQLITE_ROW { rows.append(readRecentRow(s)) }
            return rows
        }
    }
}
