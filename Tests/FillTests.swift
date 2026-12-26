import Foundation

// Verifies that candidate fill only excludes digits ruled out by the puzzle's
// own row/column/box givens and cage sum, and never excludes the true answer.
@main
struct FillTests {
    static func main() throws {
        guard CommandLine.arguments.count == 2 else {
            print("Usage: fill-tests samples.json")
            return
        }
        let samples = try JSONDecoder().decode([SitePuzzle].self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
        precondition(!samples.isEmpty)
        var assertions = 0
        for sample in samples {
            let board = Data(siteBase64: sample.board_base64)!
            let solution = Data(siteBase64: sample.solution_base64)!
            let p = Puzzle(id: sample.id, date: sample.date, difficulty: sample.difficulty,
                           board: board, solution: solution)
            let cellsByCage = p.cache.cellsByCage(for: p)
            for i in 0..<p.count where p.given(i) == 0 {
                let mask = CandidateFill.mask(for: i, in: p)
                precondition(mask != 0, "Empty candidates at \(i) of \(p.id)")
                let answerBit = UInt16(1) << UInt16(p.answer(i) - 1)
                precondition(mask & answerBit != 0, "Answer \(p.answer(i)) excluded at \(i) of \(p.id)")

                let r = i / p.size, c = i % p.size
                for k in 0..<p.size {
                    for peer in [r * p.size + k, k * p.size + c] {
                        let g = p.given(peer)
                        if g > 0 {
                            precondition(mask & (1 << UInt16(g - 1)) == 0,
                                         "House given \(g) not excluded at \(i) of \(p.id)")
                        }
                    }
                }
                let br = (r / p.boxRows) * p.boxRows
                let bc = (c / p.boxCols) * p.boxCols
                for rr in br..<(br + p.boxRows) {
                    for cc in bc..<(bc + p.boxCols) {
                        let g = p.given(rr * p.size + cc)
                        if g > 0 {
                            precondition(mask & (1 << UInt16(g - 1)) == 0,
                                         "Box given \(g) not excluded at \(i) of \(p.id)")
                        }
                    }
                }
                let cage = p.cage(i)
                if cage >= 0 {
                    for peer in cellsByCage[cage] ?? [] {
                        let g = p.given(peer)
                        if g > 0 {
                            precondition(mask & (1 << UInt16(g - 1)) == 0,
                                         "Cage given \(g) not excluded at \(i) of \(p.id)")
                        }
                    }
                    if (cellsByCage[cage]?.count ?? 0) <= 4, p.sums[cage] > 0 {
                        let expected = bruteForceMask(for: i, in: p)
                        precondition(mask == expected,
                                     "Cage candidate mismatch at \(i) of \(p.id): \(mask) vs \(expected)")
                    }
                }
                assertions += 5
            }
        }
        print("FillTests: \(assertions) assertions passed")
    }

    // Independent brute-force check for small cages: enumerate every distinct
    // digit assignment of the cage and keep digits that can land on `cell`.
    private static func bruteForceMask(for cell: Int, in p: Puzzle) -> UInt16 {
        let cage = p.cage(cell)
        guard cage >= 0, let cells = p.cache.cellsByCage(for: p)[cage],
              let cellIndex = cells.firstIndex(of: cell) else { return 0 }
        let sum = p.sums[cage]
        guard sum > 0, cells.count <= 4 else { return 0 }
        let n = p.size
        var allowed: UInt16 = 0
        var assignment = [Int](repeating: 0, count: cells.count)

        func houseGivens(_ c: Int) -> UInt16 {
            var used: UInt16 = 0
            let r = c / n, col = c % n
            for k in 0..<n {
                let a = p.given(k * n + col)
                if a > 0 { used |= 1 << UInt16(a - 1) }
                let b = p.given(r * n + k)
                if b > 0 { used |= 1 << UInt16(b - 1) }
            }
            let br = (r / p.boxRows) * p.boxRows
            let bc = (col / p.boxCols) * p.boxCols
            for rr in br..<(br + p.boxRows) {
                for cc in bc..<(bc + p.boxCols) {
                    let g = p.given(rr * n + cc)
                    if g > 0 { used |= 1 << UInt16(g - 1) }
                }
            }
            return used
        }

        func dfs(_ idx: Int, _ used: UInt16, _ total: Int) {
            if idx == cells.count {
                if total == sum { allowed |= 1 << UInt16(assignment[cellIndex] - 1) }
                return
            }
            let c = cells[idx]
            let g = p.given(c)
            for d in g > 0 ? [g] : Array(1...n) {
                let bit = UInt16(1) << UInt16(d - 1)
                if used & bit != 0 { continue }
                if g == 0 && houseGivens(c) & bit != 0 { continue }
                assignment[idx] = d
                dfs(idx + 1, used | bit, total + d)
            }
        }
        dfs(0, 0, 0)
        return allowed
    }
}
