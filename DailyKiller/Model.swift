import Foundation

extension Data {
    init?(siteBase64: String) {
        let normalized = siteBase64.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let padded = normalized + String(repeating: "=", count: (4 - normalized.count % 4) % 4)
        self.init(base64Encoded: padded)
    }
}

// Thread-safe derived data for one encoded puzzle. Canvas draws and view
// updates can happen off the main actor, so every cache is guarded by a lock.
// All arrays are recomputed only when the underlying board bytes change.
final class PuzzleCache: @unchecked Sendable {
    private let lock = NSLock()
    private var cachedBoard: Data?
    private var _sums: [Int]?
    private var _relations: [Puzzle.Relation]?
    private var _cellsByCage: [Int: [Int]]?
    private var _relationshipCells: [Int64: (Int, Int)?] = [:]

    private func invalidateIfNeeded(_ p: Puzzle) -> Bool {
        if cachedBoard == p.board { return false }
        cachedBoard = p.board
        _sums = nil
        _relations = nil
        _cellsByCage = nil
        _relationshipCells.removeAll()
        return true
    }

    // Callers must hold `lock`. Never call the public locked methods from here.
    private func unlockedCellsByCage(_ p: Puzzle) -> [Int: [Int]] {
        if let cached = _cellsByCage { return cached }
        var map: [Int: [Int]] = [:]
        if p.kind != 0 {
            for i in 0..<p.count { map[p.cage(i), default: []].append(i) }
        }
        _cellsByCage = map
        return map
    }

    private func unlockedSums(_ p: Puzzle) -> [Int] {
        if let cached = _sums { return cached }
        guard p.kind != 0 else { _sums = []; return [] }
        let cellsByCage = unlockedCellsByCage(p)
        let n = (cellsByCage.keys.max() ?? -1) + 1
        let start = 2 + 2 * p.count
        let result = (0..<n).map { Int(p.board[start + $0]) }
        _sums = result
        return result
    }

    func sums(for p: Puzzle) -> [Int] {
        lock.lock(); defer { lock.unlock() }
        _ = invalidateIfNeeded(p)
        return unlockedSums(p)
    }

    func relations(for p: Puzzle) -> [Puzzle.Relation] {
        lock.lock(); defer { lock.unlock() }
        _ = invalidateIfNeeded(p)
        if let cached = _relations { return cached }
        guard p.kind == 2 else { _relations = []; return [] }
        let start = 2 + 2 * p.count + unlockedSums(p).count
        let result = (0..<Int(p.board[start])).map { k in
            let a = Int(p.board[start + 1 + 2 * k]), b = Int(p.board[start + 2 + 2 * k])
            return Puzzle.Relation(a: (a >> 1) & 63, b: (b >> 2) & 63, op: ((a & 1) << 2) | (b & 3))
        }
        _relations = result
        return result
    }

    func cellsByCage(for p: Puzzle) -> [Int: [Int]] {
        lock.lock(); defer { lock.unlock() }
        _ = invalidateIfNeeded(p)
        return unlockedCellsByCage(p)
    }

    func relationshipCells(for p: Puzzle, _ relation: Puzzle.Relation) -> (Int, Int)? {
        lock.lock(); defer { lock.unlock() }
        _ = invalidateIfNeeded(p)
        let key = Int64(relation.a) << 32 | Int64(relation.b)
        if let cached = _relationshipCells[key] { return cached }
        let cells = unlockedCellsByCage(p)
        var found: (Int, Int)? = nil
        for i in cells[relation.a] ?? [] {
            for j in cells[relation.b] ?? [] {
                if abs(i / p.size - j / p.size) + abs(i % p.size - j % p.size) == 1 {
                    found = (i, j)
                    break
                }
            }
            if found != nil { break }
        }
        _relationshipCells[key] = found
        return found
    }
}

struct Puzzle: Codable, Identifiable {
    var id: Int
    var date: String
    var difficulty: Int
    var board: Data
    var solution: Data
    // Excluded from Codable: derived purely from `board`, shared across copies.
    let cache = PuzzleCache()
    private enum CodingKeys: String, CodingKey {
        case id, date, difficulty, board, solution
    }
    var size: Int { Int(board[1] >> 4) }
    var boxRows: Int { Int((board[1] >> 2) & 3) + 1 }
    var boxCols: Int { Int(board[1] & 3) + 1 }
    var kind: Int { Int(board[0] & 15) }
    var count: Int { size * size }
    func given(_ i: Int) -> Int { Int(board[2 + (kind == 0 ? i : 2*i)]) }
    func cage(_ i: Int) -> Int { kind == 0 ? -1 : Int(board[3 + 2*i]) }
    var sums: [Int] { cache.sums(for: self) }
    struct Relation {
        let a: Int
        let b: Int
        let op: Int
        var symbol: String { ["<", "=", ">", "≤", "≥"][op] }
        func matches(_ x: Int, _ y: Int) -> Bool {
            switch op {
            case 0: return x < y
            case 1: return x == y
            case 2: return x > y
            case 3: return x <= y
            default: return x >= y
            }
        }
    }
    var relations: [Relation] { cache.relations(for: self) }
    // Locate the first shared edge for placing a comparison sign.
    func relationshipCells(_ relation: Relation) -> (Int, Int)? {
        cache.relationshipCells(for: self, relation)
    }
    static func validate(_ board: Data, _ solution: Data) -> Bool {
        let b = Array(board), s = Array(solution)
        guard b.count >= 2, b[0] >> 4 == 0 else { return false }
        let kind = Int(b[0] & 15), n = Int(b[1] >> 4), count = n*n
        let rows = Int((b[1] >> 2) & 3)+1, cols = Int(b[1] & 3)+1
        guard [0,1,2].contains(kind), (1...9).contains(n), rows*cols == n,
              s.count == count+2, s[0] == 0, s[1] >> 4 == n,
              s.dropFirst(2).allSatisfy({ $0 >= 1 && $0 <= n }) else { return false }
        if kind == 0 { return b.count >= 2+count && b[2..<(2+count)].allSatisfy { $0 <= n } }
        guard b.count >= 2+2*count else { return false }
        let ids = stride(from: 3, to: 2+2*count, by: 2).map { Int(b[$0]) }
        let cages = (ids.max() ?? -1)+1
        let end = 2+2*count+cages
        guard Set(ids).count == cages, stride(from: 2, to: 2+2*count, by: 2).allSatisfy({ b[$0] <= n }),
              b.count >= end else { return false }
        if kind == 2 {
            guard cages <= 64, b.count >= end+1, b.count == end+1+2*Int(b[end]) else { return false }
            for i in stride(from: end+1, to: b.count, by: 2) {
                guard Int((b[i] >> 1) & 63) < cages, Int(b[i+1] >> 2) < cages,
                      ((b[i] & 1) << 2 | (b[i+1] & 3)) <= 4 else { return false }
            }
        }
        return true
    }
    func answer(_ i: Int) -> Int { Int(solution[i+2]) }
}

struct Progress: Codable {
    var values: [UInt8]
    var notes: [UInt16]
    var completed: Bool
    init(count: Int) {
        values = Array(repeating: 0, count: count)
        notes = Array(repeating: 0, count: count)
        completed = false
    }
}

// Pure digit-entry state transition, shared by the puzzle screen and unit tests.
// Every key toggles that digit as a candidate on each editable selected cell:
// an absent digit is added, a present digit is removed. A full-size value is
// simply a lone candidate, so pressing its digit clears it; whenever exactly
// one candidate remains it is stored as a full-size value and rendered big.
enum DigitInput {
    @discardableResult
    static func apply(_ digit: Int, to progress: inout Progress,
                      editable: some Collection<Int>) -> Bool {
        let bit = UInt16(1) << UInt16(digit - 1)
        var changed = false
        for i in editable {
            // Fold a committed big value back into the candidate mask first so
            // toggling it off can clear the cell completely.
            var mask = progress.notes[i]
            if progress.values[i] != 0 {
                mask |= UInt16(1) << UInt16(progress.values[i] - 1)
            }
            mask ^= bit
            let value = mask.nonzeroBitCount == 1 ? UInt8(mask.trailingZeroBitCount + 1) : 0
            let notes = value == 0 ? mask : 0
            if progress.values[i] != value || progress.notes[i] != notes {
                progress.values[i] = value
                progress.notes[i] = notes
                changed = true
            }
        }
        return changed
    }
}

struct PuzzleStats: Codable, Equatable {
    var attempted: Int
    var solved: Int
    var noHints: Int
    // Website "Average solving time" in whole minutes. Optional because older
    // cached rows / some page variants may not include it.
    var averageMinutes: Int? = nil
}

struct PuzzleRow: Identifiable {
    let id: Int
    let date: String
    let difficulty: Int
    let completed: Bool
    let started: Bool
    let kind: Int
    let stats: PuzzleStats?
    // Home "Recent" board snapshot: the full puzzle plus the progress as of
    // the last saved modification. Nil for lightweight search/today rows.
    var puzzle: Puzzle? = nil
    var savedProgress: Progress? = nil
}

// One card from the website's by-date page (today's puzzle feed).
struct DayPuzzle: Identifiable, Equatable, Codable {
    let id: Int
    let date: String
    let difficulty: Int
    let kind: Int
    let stats: PuzzleStats?
}

struct DayFeed: Equatable, Codable {
    let date: String
    let puzzles: [DayPuzzle]
}

struct SitePuzzle: Decodable {
    let id: Int
    let date: String
    let difficulty: Int
    let board_base64: String
    let solution_base64: String
}

struct FetchedPuzzle {
    let puzzle: Puzzle
    let stats: PuzzleStats?
}

// Difficulty buckets used by the statistics screen. The site's scale is 1-10;
// these four bands keep the average-time rows readable.
enum DifficultyBand: Int, CaseIterable, Identifiable {
    case easy = 0, medium, hard, expert

    var id: Int { rawValue }

    static func band(for difficulty: Int) -> DifficultyBand? {
        switch difficulty {
        case 1...4: return .easy
        case 5...6: return .medium
        case 7...9: return .hard
        case 10: return .expert
        default: return nil
        }
    }
}

struct SolveStats: Equatable {
    var completed: Int
    var attempted: Int
    // Average finishing time in seconds per band; nil means nothing finished
    // at that band yet, which the UI renders as "no record".
    var averageSeconds: [DifficultyBand: Int?]
}

enum PuzzleStatusFilter: String, CaseIterable, Identifiable {
    case notStarted, inProgress, completed
    var id: String { rawValue }
    var titleKey: String {
        switch self {
        case .notStarted: return "Not started"
        case .inProgress: return "In progress"
        case .completed: return "Completed"
        }
    }
}

// Enumerates killer-cage combinations: distinct digits 1...maxDigit of a given
// count that add up to a sum. Mirrors the website's DKS.Combinations runner.
enum Combinations {
    static func generate(sum: Int, size: Int, maxDigit: Int) -> [[Int]] {
        guard size > 0, sum > 0, size <= maxDigit else { return [] }
        var result: [[Int]] = []

        func recurse(remaining: Int, count: Int, smallest: Int, picked: inout [Int]) {
            if count == 0 {
                if remaining == 0 { result.append(picked) }
                return
            }
            // Smallest possible sum of `count` strictly increasing digits.
            let minSum = count * smallest + count * (count - 1) / 2
            // Largest possible sum: the top `count` digits of the range.
            let maxSum = count * maxDigit - count * (count - 1) / 2
            guard remaining >= minSum, remaining <= maxSum else { return }

            let firstMax = min(maxDigit - count + 1, remaining)
            guard firstMax >= smallest else { return }
            for digit in smallest...firstMax {
                picked.append(digit)
                recurse(remaining: remaining - digit, count: count - 1, smallest: digit + 1, picked: &picked)
                picked.removeLast()
            }
        }

        var picked: [Int] = []
        recurse(remaining: sum, count: size, smallest: 1, picked: &picked)
        return result
    }
}

// Candidate fill: derive the possible digits for one cell from the puzzle's
// fixed clues only — its row, column, box givens and its cage sum. Player
// entries (big values and pencil marks) are deliberately ignored, so a guess
// elsewhere can never poison this cell's candidates.
enum CandidateFill {
    static func mask(for cell: Int, in puzzle: Puzzle) -> UInt16 {
        let n = puzzle.size
        guard (0..<puzzle.count).contains(cell), puzzle.given(cell) == 0 else { return 0 }
        let full: UInt16 = (1 << UInt16(n)) - 1

        func houseGivens(_ c: Int) -> UInt16 {
            var used: UInt16 = 0
            let r = c / n, col = c % n
            for k in 0..<n {
                let rowDigit = puzzle.given(k * n + col)
                if rowDigit > 0 { used |= 1 << UInt16(rowDigit - 1) }
                let colDigit = puzzle.given(r * n + k)
                if colDigit > 0 { used |= 1 << UInt16(colDigit - 1) }
            }
            let br = (r / puzzle.boxRows) * puzzle.boxRows
            let bc = (col / puzzle.boxCols) * puzzle.boxCols
            for rr in br..<(br + puzzle.boxRows) {
                for cc in bc..<(bc + puzzle.boxCols) {
                    let g = puzzle.given(rr * n + cc)
                    if g > 0 { used |= 1 << UInt16(g - 1) }
                }
            }
            return used
        }

        let cage = puzzle.cage(cell)
        guard cage >= 0, let cells = puzzle.cache.cellsByCage(for: puzzle)[cage] else {
            return full & ~houseGivens(cell)
        }

        var cageGivens: UInt16 = 0
        for c in cells {
            let g = puzzle.given(c)
            if g > 0 { cageGivens |= 1 << UInt16(g - 1) }
        }
        var base: [Int: UInt16] = [:]
        for c in cells {
            let g = puzzle.given(c)
            base[c] = g > 0 ? (1 << UInt16(g - 1)) : (full & ~houseGivens(c) & ~cageGivens)
        }
        let sum = puzzle.sums[cage]
        guard sum > 0 else { return base[cell] ?? 0 }

        let blanks = cells.filter { puzzle.given($0) == 0 }
        var allowed: UInt16 = 0
        for combo in Combinations.generate(sum: sum, size: cells.count, maxDigit: n) {
            var comboMask: UInt16 = 0
            for d in combo { comboMask |= 1 << UInt16(d - 1) }
            // Every cage given is fixed and must belong to the combination.
            guard comboMask & cageGivens == cageGivens else { continue }
            var options = base[cell]! & comboMask
            while options != 0 {
                let bit = UInt16(1) << UInt16(options.trailingZeroBitCount)
                options ^= bit
                if complete(blanks: blanks, excluding: cell,
                            remaining: comboMask & ~bit, base: base) {
                    allowed |= bit
                }
            }
        }
        return allowed
    }

    // Whether the remaining cage cells can take the remaining distinct digits
    // without colliding with any row/column/box given.
    private static func complete(blanks: [Int], excluding cell: Int,
                                 remaining: UInt16, base: [Int: UInt16]) -> Bool {
        func dfs(_ rest: [Int], _ digits: UInt16) -> Bool {
            guard let first = rest.first else { return digits == 0 }
            var options = base[first]! & digits
            while options != 0 {
                let bit = UInt16(1) << UInt16(options.trailingZeroBitCount)
                options ^= bit
                if dfs(Array(rest.dropFirst()), digits & ~bit) { return true }
            }
            return false
        }
        return dfs(blanks.filter { $0 != cell }, remaining)
    }
}
