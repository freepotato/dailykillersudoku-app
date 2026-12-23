import Foundation

extension Data {
    init?(siteBase64: String) {
        let normalized = siteBase64.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let padded = normalized + String(repeating: "=", count: (4 - normalized.count % 4) % 4)
        self.init(base64Encoded: padded)
    }
}

struct Puzzle: Codable, Identifiable {
    var id: Int
    var date: String
    var difficulty: Int
    var board: Data
    var solution: Data
    var size: Int { Int(board[1] >> 4) }
    var boxRows: Int { Int((board[1] >> 2) & 3) + 1 }
    var boxCols: Int { Int(board[1] & 3) + 1 }
    var kind: Int { Int(board[0] & 15) }
    var count: Int { size * size }
    func given(_ i: Int) -> Int { Int(board[2 + (kind == 0 ? i : 2*i)]) }
    func cage(_ i: Int) -> Int { kind == 0 ? -1 : Int(board[3 + 2*i]) }
    var sums: [Int] {
        guard kind != 0 else { return [] }
        let n = (0..<count).map { cage($0) }.max()! + 1
        let start = 2 + 2*count
        return (0..<n).map { Int(board[start+$0]) }
    }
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
    var relations: [Relation] {
        guard kind == 2 else { return [] }
        let start = 2 + 2*count + sums.count
        return (0..<Int(board[start])).map { k in
            let a = Int(board[start+1+2*k]), b = Int(board[start+2+2*k])
            return Relation(a: (a >> 1) & 63, b: (b >> 2) & 63, op: ((a & 1) << 2) | (b & 3))
        }
    }
    // Locate the first shared edge for placing a comparison sign.
    func relationshipCells(_ relation: Relation) -> (Int, Int)? {
        for i in 0..<count where cage(i) == relation.a {
            for j in 0..<count where cage(j) == relation.b {
                if abs(i / size - j / size) + abs(i % size - j % size) == 1 {
                    return (i, j)
                }
            }
        }
        return nil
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
