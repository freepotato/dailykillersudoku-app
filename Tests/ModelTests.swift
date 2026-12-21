import Foundation

@main
struct ModelTests {
    static func main() throws {
        guard CommandLine.arguments.count == 2 else {
            print("Usage: model-tests samples.json")
            return
        }
        let samples = try JSONDecoder().decode([SitePuzzle].self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
        precondition(!samples.isEmpty)
        for sample in samples {
            let board = Data(siteBase64: sample.board_base64)!
            let solution = Data(siteBase64: sample.solution_base64)!
            precondition(Puzzle.validate(board, solution), "Invalid puzzle \(sample.id)")
            let p = Puzzle(id: sample.id, date: sample.date, difficulty: sample.difficulty, board: board, solution: solution)
            if p.kind != 0 {
                var totals = Array(repeating: 0, count: p.sums.count)
                for i in 0..<p.count { totals[p.cage(i)] += p.answer(i) }
                for (i, sum) in p.sums.enumerated() where sum != 0 {
                    precondition(totals[i] == sum, "Cage sum mismatch in \(p.id)")
                }
                for r in p.relations {
                    precondition(r.matches(totals[r.a], totals[r.b]), "Cage relationship mismatch in \(p.id)")
                }
            }
            precondition(!Puzzle.validate(Data(), solution))
            precondition(!Puzzle.validate(board, Data()))
            print("Validated \(p.id), kind \(p.kind)")
        }
    }
}
