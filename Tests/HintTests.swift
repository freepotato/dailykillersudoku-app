import Foundation

@main
struct HintTests {
    static func main() throws {
        guard CommandLine.arguments.count == 2 else {
            print("Usage: hint-tests samples.json")
            return
        }
        let samples = try JSONDecoder().decode([SitePuzzle].self,
                                              from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
        precondition(!samples.isEmpty)
        var assertions = 0

        for sample in samples {
            let board = Data(siteBase64: sample.board_base64)!
            let solution = Data(siteBase64: sample.solution_base64)!
            precondition(Puzzle.validate(board, solution))
            let p = Puzzle(id: sample.id, date: sample.date, difficulty: sample.difficulty,
                           board: board, solution: solution)

            // 1. Hints alone must finish the puzzle, and every digit they place
            //    must match the stored solution.
            var progress = Progress(count: p.count)
            var used: [String: Int] = [:]
            var steps = 0
            func solved() -> Bool {
                (0..<p.count).allSatisfy { i in
                    (p.given(i) == 0 ? Int(progress.values[i]) : p.given(i)) == p.answer(i)
                }
            }
            while !solved() {
                guard let step = HintEngine.next(puzzle: p, progress: progress) else { break }
                precondition(step.cell >= 0 && step.cell < p.count)
                precondition(p.given(step.cell) == 0, "A hint must never touch a given cell")
                precondition(step.digit >= 1 && step.digit <= p.size, "Unexpected clear-only hint")
                precondition(step.digit == p.answer(step.cell), "Hint digit must match the solution")
                precondition(!step.reason.isEmpty && !step.strategy.title.isEmpty)
                for (cell, mask) in step.noteRemovals where cell < progress.notes.count {
                    progress.notes[cell] &= ~mask
                }
                progress.values[step.cell] = UInt8(step.digit)
                progress.notes[step.cell] = 0
                used[step.strategy.rawValue, default: 0] += 1
                steps += 1
                precondition(steps <= p.count, "Hint loop did not terminate")
                assertions += 5
            }
            precondition(solved(), "Hints should solve puzzle \(p.id) on their own")
            assertions += 1

            // 2. A wrong entry is always reported as a correction first.
            var broken = Progress(count: p.count)
            let target = (0..<p.count).first { p.given($0) == 0 }!
            let wrong = (p.answer(target) % p.size) + 1
            broken.values[target] = UInt8(wrong == p.answer(target) ? 1 : wrong)
            let fix = HintEngine.next(puzzle: p, progress: broken)
            precondition(fix?.strategy == .correction, "A wrong value must be corrected first")
            precondition(fix?.cell == target && fix?.digit == 0)
            assertions += 2

            // 3. Deterministic: the same board always yields the same hint.
            let a = HintEngine.next(puzzle: p, progress: Progress(count: p.count))
            let b = HintEngine.next(puzzle: p, progress: Progress(count: p.count))
            precondition(a?.cell == b?.cell && a?.digit == b?.digit && a?.strategy == b?.strategy)
            assertions += 1

            print("Puzzle \(p.id) (kind \(p.kind)): \(steps) hints · "
                  + used.sorted { $0.key < $1.key }.map { "\($0.key)×\($0.value)" }.joined(separator: " "))
        }
        print("HintTests: \(assertions) assertions passed")
    }
}
