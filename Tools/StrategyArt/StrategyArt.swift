import SwiftUI
import UIKit
import CoreText

// Dev-time generator for the bundled strategy illustrations. It runs the real
// SudokuBoard view through ImageRenderer on whatever puzzle the website serves,
// replays a human-style solve and captures the exact board state in which each
// strategy fires. Not part of the app target.
//
// The technique list follows sudokuwiki.org/killersudoku.aspx. Every deduction
// is checked against the published solution, so a shot is only kept when the
// replay never contradicts the answer.

struct Cage {
    var cells: [Int]
    var sum: Int
    var isVirtual: Bool = false
}

struct Finding {
    var kind: String
    var cells: [Int] = []          // red: the pattern itself
    var support: [Int] = []        // blue: the unit / cage it is read against
    var victims: [Int] = []        // orange: cells that lose candidates
    var place: (cell: Int, digit: Int)? = nil
    var bans: [Int: Set<Int>] = [:]
    var virtualCages: [Cage] = []
    var detail: String = ""
    var key: String = ""

    func withKey(_ key: String) -> Finding {
        var copy = self
        copy.key = key
        return copy
    }
}

final class KillerSolver {
    let p: Puzzle
    let n: Int
    let count: Int
    var values: [Int]
    var cands: [Set<Int>]
    var cages: [Cage]
    var virtualCages: [Cage] = []
    // Digits permanently ruled out of a cell by an elimination technique. The
    // from-scratch candidate recompute has to respect them, otherwise a pair
    // or cage elimination would be undone on the next pass.
    var banned: [Set<Int>]

    init(_ puzzle: Puzzle) {
        p = puzzle
        n = puzzle.size
        count = puzzle.count
        values = (0..<count).map { puzzle.given($0) }
        var byCage: [Int: [Int]] = [:]
        if puzzle.kind != 0 {
            for i in 0..<count { byCage[puzzle.cage(i), default: []].append(i) }
        }
        let sums = puzzle.sums
        cages = byCage.keys.sorted().map { Cage(cells: byCage[$0]!.sorted(), sum: sums[$0]) }
        cands = Array(repeating: [], count: count)
        banned = Array(repeating: [], count: count)
        recompute()
    }

    var solved: Bool { !values.contains(0) }
    var houseTotal: Int { n * (n + 1) / 2 }
    var candidateList: [[Int]] { cands.map { $0.sorted() } }

    // MARK: geometry

    func row(_ i: Int) -> [Int] { (0..<n).map { (i / n) * n + $0 } }
    func col(_ i: Int) -> [Int] { (0..<n).map { $0 * n + i % n } }
    func box(_ i: Int) -> [Int] {
        let br = p.boxRows, bc = p.boxCols
        let r0 = (i / n) / br * br, c0 = (i % n) / bc * bc
        var out: [Int] = []
        for r in r0..<(r0 + br) { for c in c0..<(c0 + bc) { out.append(r * n + c) } }
        return out
    }
    func peers(_ i: Int) -> [Int] { Set(row(i) + col(i) + box(i)).subtracting([i]).sorted() }

    var rows: [[Int]] { (0..<n).map { row($0 * n) } }
    var cols: [[Int]] { (0..<n).map { col($0) } }
    var boxes: [[Int]] {
        var out: [[Int]] = []
        for r0 in stride(from: 0, to: n, by: p.boxRows) {
            for c0 in stride(from: 0, to: n, by: p.boxCols) {
                var cells: [Int] = []
                for r in r0..<(r0 + p.boxRows) { for c in c0..<(c0 + p.boxCols) { cells.append(r * n + c) } }
                out.append(cells)
            }
        }
        return out
    }
    var houses: [[Int]] { rows + cols + boxes }

    // Units that contain every one of `cells`.
    func units(containing cells: [Int]) -> [[Int]] {
        guard let first = cells.first else { return [] }
        let candidates = [row(first), col(first), box(first)]
        return candidates.filter { unit in cells.allSatisfy { unit.contains($0) } }
    }

    // Rectangular groups of adjacent houses, used by innies / outies and cage
    // splitting. Stored with the digit total the group must add up to.
    var blocks: [(cells: [Int], total: Int)] {
        var out: [(cells: [Int], total: Int)] = []
        for size in 1...3 where size < n {
            for start in 0...(n - size) {
                var rowCells: [Int] = []
                for r in start..<(start + size) { rowCells += (0..<n).map { r * n + $0 } }
                out.append((rowCells, houseTotal * size))
                var colCells: [Int] = []
                for c in start..<(start + size) { colCells += (0..<n).map { $0 * n + c } }
                out.append((colCells, houseTotal * size))
            }
        }
        let allBoxes = boxes
        for b in allBoxes { out.append((b, houseTotal)) }
        // Neighbouring boxes inside one band or one stack.
        let bandCount = n / p.boxRows, stackCount = n / p.boxCols
        for br in 0..<bandCount {
            for bc in 0..<stackCount {
                let index = br * stackCount + bc
                if bc + 1 < stackCount { out.append((allBoxes[index] + allBoxes[index + 1], houseTotal * 2)) }
                if br + 1 < bandCount { out.append((allBoxes[index] + allBoxes[index + stackCount], houseTotal * 2)) }
            }
        }
        return out
    }

    // MARK: combination plumbing

    // Perfect matching of `digits` onto `cells` given per-cell candidate sets.
    func assignable(_ digits: [Int], _ cells: [Int], _ c: [[Int]]) -> Bool {
        var used = Set<Int>()
        func rec(_ k: Int) -> Bool {
            if k == digits.count { return true }
            for cell in cells where !used.contains(cell) && c[cell].contains(digits[k]) {
                used.insert(cell)
                if rec(k + 1) { return true }
                used.remove(cell)
            }
            return false
        }
        return rec(0)
    }

    // Combinations of `cage` that survive the placed digits and the current
    // candidates. Empty for a Greater-Than cage, which carries no sum.
    func combos(for cage: Cage) -> [[Int]] {
        guard cage.sum > 0 else { return [] }
        let c = candidateList
        let empties = cage.cells.filter { values[$0] == 0 }
        let placed = cage.cells.compactMap { values[$0] != 0 ? values[$0] : nil }
        return Combinations.generate(sum: cage.sum, size: cage.cells.count, maxDigit: n)
            .filter { Set(placed).isSubset(of: Set($0)) }
            .filter { combo in
                let remaining = combo.filter { !placed.contains($0) }
                return assignable(remaining, empties, c)
            }
    }

    // Per-cell digit sets a cage's surviving combinations allow.
    func restrictions(for cage: Cage) -> [Int: Set<Int>] {
        var perCell: [Int: Set<Int>] = [:]
        let empties = cage.cells.filter { values[$0] == 0 }
        for combo in combos(for: cage) {
            for cell in empties {
                perCell[cell, default: []].formUnion(combo.filter { cands[cell].contains($0) })
            }
        }
        return perCell
    }

    // Sum constraint over a cell set that may span several cages. Digits are
    // only forced apart where the cells actually see each other, so a digit may
    // repeat across two different cages — unlike inside one cage.
    func restrictionsForSum(cells: [Int], target: Int) -> [Int: Set<Int>] {
        let empties = cells.filter { values[$0] == 0 }
        let placedSum = cells.reduce(0) { $0 + (values[$1] != 0 ? values[$1] : 0) }
        let goal = target - placedSum
        guard !empties.isEmpty else { return [:] }
        let options = empties.map { cands[$0].sorted() }
        guard options.allSatisfy({ !$0.isEmpty }) else { return [:] }
        // Suffix bounds keep the search from walking into dead ends.
        var minRest = [Int](repeating: 0, count: empties.count + 1)
        var maxRest = [Int](repeating: 0, count: empties.count + 1)
        for k in stride(from: empties.count - 1, through: 0, by: -1) {
            minRest[k] = minRest[k + 1] + options[k].first!
            maxRest[k] = maxRest[k + 1] + options[k].last!
        }
        guard goal >= minRest[0], goal <= maxRest[0] else { return [:] }

        var perCell: [Int: Set<Int>] = [:]
        var assignment = [Int](repeating: 0, count: empties.count)
        // Bailing out keeps a wide innie region from stalling the replay. The
        // technique is simply not reported for that block.
        var budget = 60_000
        func rec(_ k: Int, _ remaining: Int) {
            budget -= 1
            if budget < 0 { return }
            if k == empties.count {
                guard remaining == 0 else { return }
                for j in 0..<empties.count { perCell[empties[j], default: []].insert(assignment[j]) }
                return
            }
            guard remaining >= minRest[k], remaining <= maxRest[k] else { return }
            let cell = empties[k]
            let seen = peers(cell)
            for d in options[k] {
                var clash = false
                for j in 0..<k where assignment[j] == d && seen.contains(empties[j]) { clash = true; break }
                if clash { continue }
                assignment[k] = d
                rec(k + 1, remaining - d)
            }
        }
        rec(0, goal)
        guard budget >= 0 else { return [:] }
        return perCell
    }

    func recompute() {
        var c = [[Int]](repeating: [], count: count)
        for i in 0..<count where values[i] == 0 {
            var set = Set(1...n)
            for j in peers(i) where values[j] != 0 { set.remove(values[j]) }
            set.subtract(banned[i])
            c[i] = set.sorted()
        }
        for cage in cages + virtualCages {
            // Greater-Than cages carry no sum (0); they are constrained by the
            // comparison signs instead, which this replay does not model.
            guard cage.sum > 0 else { continue }
            let empties = cage.cells.filter { values[$0] == 0 }
            guard !empties.isEmpty else { continue }
            let placed = cage.cells.compactMap { values[$0] != 0 ? values[$0] : nil }
            var perCell: [Int: Set<Int>] = [:]
            for combo in Combinations.generate(sum: cage.sum, size: cage.cells.count, maxDigit: n) {
                guard Set(placed).isSubset(of: Set(combo)) else { continue }
                let remaining = combo.filter { !placed.contains($0) }
                guard assignable(remaining, empties, c) else { continue }
                for cell in empties {
                    perCell[cell, default: []].formUnion(combo.filter { c[cell].contains($0) })
                }
            }
            for cell in empties {
                let allowed = perCell[cell] ?? []
                c[cell] = c[cell].filter { allowed.contains($0) }
            }
        }
        cands = c.map { Set($0) }
    }

    // MARK: basic placements

    // A cage with exactly one surviving combination pins every cell's digits.
    func findUniqueCombination(consumed: Set<String>) -> Finding? {
        for (index, cage) in cages.enumerated() {
            guard cage.sum > 0 else { continue }
            let empties = cage.cells.filter { values[$0] == 0 }
            guard !empties.isEmpty else { continue }
            let placed = cage.cells.compactMap { values[$0] != 0 ? values[$0] : nil }
            let all = Combinations.generate(sum: cage.sum, size: cage.cells.count, maxDigit: n)
                .filter { Set(placed).isSubset(of: Set($0)) }
            guard all.count == 1, !consumed.contains("uc-\(index)") else { continue }
            return Finding(kind: "unique-combination",
                           cells: cage.cells,
                           detail: "cage \(index + 1) sum \(cage.sum) -> \(all[0].map(String.init).joined())")
                .withKey("uc-\(index)")
        }
        return nil
    }

    func findNakedSingle() -> Finding? {
        for i in 0..<count where values[i] == 0 && cands[i].count == 1 {
            let d = cands[i].first!
            return Finding(kind: "naked-single",
                           cells: [i],
                           support: peers(i).filter { values[$0] != 0 },
                           place: (i, d),
                           detail: "cell \(i) -> \(d)")
        }
        return nil
    }

    func findHiddenSingle() -> Finding? {
        for house in houses {
            for d in 1...n {
                let spots = house.filter { values[$0] == 0 && cands[$0].contains(d) }
                if spots.count == 1 {
                    return Finding(kind: "hidden-single",
                                   cells: spots,
                                   support: house.filter { $0 != spots[0] },
                                   place: (spots[0], d),
                                   detail: "digit \(d) only in cell \(spots[0])")
                }
            }
        }
        return nil
    }

    // MARK: rules (not strategies)

    // Rule of 45: when cages cover all but one cell of a single house, the
    // leftover cell is the house total minus those cage sums.
    func findRule45() -> Finding? {
        for house in houses {
            let inside = Set(house)
            var covered = Set<Int>()
            var total = 0
            for cage in cages where cage.sum > 0 && Set(cage.cells).isSubset(of: inside) {
                covered.formUnion(cage.cells)
                total += cage.sum
            }
            let leftover = house.filter { !covered.contains($0) }
            guard leftover.count == 1, values[leftover[0]] == 0 else { continue }
            let value = houseTotal - total
            guard (1...n).contains(value), cands[leftover[0]].contains(value) else { continue }
            return Finding(kind: "rule-45",
                           cells: leftover,
                           support: Array(covered).sorted(),
                           place: (leftover[0], value),
                           detail: "house total \(houseTotal) - cages \(total) = \(value)")
        }
        return nil
    }

    // Splits a block into the cages lying fully inside it and the cages that
    // cross its border. `innieSum` is what the crossing cages must contribute
    // inside the block.
    private func analyse(block cells: [Int], total: Int)
        -> (insideSum: Int, crossing: [Cage], innies: [Int], outies: [Int]) {
        let set = Set(cells)
        var insideSum = 0
        var crossing: [Cage] = []
        var innies: [Int] = []
        var outies: [Int] = []
        for cage in cages where cage.sum > 0 {
            let inside = cage.cells.filter { set.contains($0) }
            if inside.isEmpty { continue }
            if inside.count == cage.cells.count {
                insideSum += cage.sum
            } else {
                crossing.append(cage)
                innies += inside
                outies += cage.cells.filter { !set.contains($0) }
            }
        }
        return (insideSum, crossing, innies.sorted(), outies.sorted())
    }

    // One cell left over inside a multi-house block.
    func findInnieSingle() -> Finding? {
        for block in blocks {
            let a = analyse(block: block.cells, total: block.total)
            guard a.innies.count == 1, a.crossing.count >= 1 else { continue }
            let cell = a.innies[0]
            guard values[cell] == 0 else { continue }
            let value = block.total - a.insideSum
            guard (1...n).contains(value), cands[cell].contains(value) else { continue }
            return Finding(kind: "innie-single",
                           cells: [cell],
                           support: block.cells.filter { $0 != cell },
                           place: (cell, value),
                           detail: "block total \(block.total) - cages \(a.insideSum) = \(value)")
        }
        return nil
    }

    // One cell poking out of a block, with a single cage crossing the border.
    func findOutieSingle() -> Finding? {
        for block in blocks {
            let a = analyse(block: block.cells, total: block.total)
            guard a.crossing.count == 1, a.outies.count == 1 else { continue }
            let cell = a.outies[0]
            guard values[cell] == 0 else { continue }
            let value = a.crossing[0].sum - (block.total - a.insideSum)
            guard (1...n).contains(value), cands[cell].contains(value) else { continue }
            return Finding(kind: "outie-single",
                           cells: [cell],
                           support: block.cells,
                           place: (cell, value),
                           detail: "cage \(a.crossing[0].sum) - innie \(block.total - a.insideSum) = \(value)")
        }
        return nil
    }

    // MARK: candidate eliminations

    // A digit present in every surviving combination of a cage must be inside
    // that cage, so it can be removed from the rest of a unit the cage fills.
    func findCapturedCandidates(consumed: Set<String>) -> Finding? {
        for (index, cage) in cages.enumerated() {
            guard cage.sum > 0 else { continue }
            let empties = cage.cells.filter { values[$0] == 0 }
            guard !empties.isEmpty else { continue }
            let placed = cage.cells.compactMap { values[$0] != 0 ? values[$0] : nil }
            let all = combos(for: cage)
            guard all.count > 1 else { continue }
            var common = Set(all[0])
            for combo in all.dropFirst() { common.formIntersection(Set(combo)) }
            for d in common.sorted() where !placed.contains(d) {
                guard !consumed.contains("cap-\(index)-\(d)") else { continue }
                guard let house = houses.first(where: { Set(cage.cells).isSubset(of: Set($0)) }) else { continue }
                let victims = house.filter { !cage.cells.contains($0) && values[$0] == 0 && cands[$0].contains(d) }
                guard !victims.isEmpty else { continue }
                var bans: [Int: Set<Int>] = [:]
                for v in victims { bans[v] = [d] }
                return Finding(kind: "captured-candidates",
                               cells: cage.cells,
                               support: house.filter { !cage.cells.contains($0) },
                               victims: victims,
                               bans: bans,
                               detail: "cage \(index + 1) always contains \(d); clears \(victims.count) cell(s)")
                    .withKey("cap-\(index)-\(d)")
            }
        }
        return nil
    }

    // Same idea, but the cage does not have to sit inside the unit: it is
    // enough that every cell of the cage able to hold the digit lies on one
    // line, which is what a dog-leg cage produces.
    func findPointingCage(consumed: Set<String>) -> Finding? {
        for (index, cage) in cages.enumerated() {
            guard cage.sum > 0 else { continue }
            let empties = cage.cells.filter { values[$0] == 0 }
            guard !empties.isEmpty else { continue }
            let placed = cage.cells.compactMap { values[$0] != 0 ? values[$0] : nil }
            let all = combos(for: cage)
            guard !all.isEmpty else { continue }
            var common = Set(all[0])
            for combo in all.dropFirst() { common.formIntersection(Set(combo)) }
            for d in common.sorted() where !placed.contains(d) {
                let spots = empties.filter { cands[$0].contains(d) }
                guard !spots.isEmpty else { continue }
                for unit in units(containing: spots) {
                    // Skip the plain case already covered by captured candidates.
                    guard !Set(cage.cells).isSubset(of: Set(unit)) else { continue }
                    let key = "pc-\(index)-\(d)-\(unit[0])"
                    guard !consumed.contains(key) else { continue }
                    let victims = unit.filter { !cage.cells.contains($0) && values[$0] == 0 && cands[$0].contains(d) }
                    guard !victims.isEmpty else { continue }
                    var bans: [Int: Set<Int>] = [:]
                    for v in victims { bans[v] = [d] }
                    return Finding(kind: "pointing-cage",
                                   cells: spots,
                                   support: unit.filter { !cage.cells.contains($0) },
                                   victims: victims,
                                   bans: bans,
                                   detail: "cage \(index + 1) needs \(d) on one line; clears \(victims.count) cell(s)")
                        .withKey(key)
                }
            }
        }
        return nil
    }

    // Box -> line: every cell of a box that can take a digit lies on one row
    // or column, so the digit leaves that line outside the box.
    func findPointingPair(consumed: Set<String>) -> Finding? {
        for box in boxes {
            for d in 1...n {
                let spots = box.filter { values[$0] == 0 && cands[$0].contains(d) }
                guard spots.count >= 2 else { continue }
                for unit in units(containing: spots) where !Set(box).isSubset(of: Set(unit)) {
                    let key = "pp-\(d)-\(box[0])-\(unit[0])"
                    guard !consumed.contains(key) else { continue }
                    let victims = unit.filter { !box.contains($0) && values[$0] == 0 && cands[$0].contains(d) }
                    guard !victims.isEmpty else { continue }
                    var bans: [Int: Set<Int>] = [:]
                    for v in victims { bans[v] = [d] }
                    return Finding(kind: "pointing-pair",
                                   cells: spots,
                                   support: unit.filter { !box.contains($0) },
                                   victims: victims,
                                   bans: bans,
                                   detail: "digit \(d) confined to one line in a box; clears \(victims.count) cell(s)")
                        .withKey(key)
                }
            }
        }
        return nil
    }

    // Line -> box: every cell of a row or column that can take a digit lies in
    // one box, so the digit leaves the rest of that box.
    func findBoxLineReduction(consumed: Set<String>) -> Finding? {
        for line in rows + cols {
            for d in 1...n {
                let spots = line.filter { values[$0] == 0 && cands[$0].contains(d) }
                guard spots.count >= 2 else { continue }
                for unit in units(containing: spots) where !Set(line).isSubset(of: Set(unit)) {
                    let key = "bl-\(d)-\(line[0])-\(unit[0])"
                    guard !consumed.contains(key) else { continue }
                    let victims = unit.filter { !line.contains($0) && values[$0] == 0 && cands[$0].contains(d) }
                    guard !victims.isEmpty else { continue }
                    var bans: [Int: Set<Int>] = [:]
                    for v in victims { bans[v] = [d] }
                    return Finding(kind: "box-line",
                                   cells: spots,
                                   support: unit.filter { !line.contains($0) },
                                   victims: victims,
                                   bans: bans,
                                   detail: "digit \(d) confined to one box on a line; clears \(victims.count) cell(s)")
                        .withKey(key)
                }
            }
        }
        return nil
    }

    func findNakedPair(consumed: Set<String>) -> Finding? {
        for house in houses {
            let open = house.filter { values[$0] == 0 }
            guard open.count > 2 else { continue }
            for a in 0..<open.count {
                for b in (a + 1)..<open.count {
                    let ca = cands[open[a]], cb = cands[open[b]]
                    guard ca.count == 2, ca == cb else { continue }
                    let key = "np-\(open[a])-\(open[b])"
                    guard !consumed.contains(key) else { continue }
                    let victims = open.filter { $0 != open[a] && $0 != open[b] && !cands[$0].isDisjoint(with: ca) }
                    guard !victims.isEmpty else { continue }
                    var bans: [Int: Set<Int>] = [:]
                    for v in victims { bans[v] = cands[v].intersection(ca) }
                    return Finding(kind: "naked-pair",
                                   cells: [open[a], open[b]],
                                   support: house.filter { $0 != open[a] && $0 != open[b] },
                                   victims: victims,
                                   bans: bans,
                                   detail: "pair \(ca.sorted()) in cells \(open[a]), \(open[b])")
                        .withKey(key)
                }
            }
        }
        return nil
    }

    func findHiddenPair(consumed: Set<String>) -> Finding? {
        for house in houses {
            var spots: [Int: [Int]] = [:]
            for d in 1...n {
                let cells = house.filter { values[$0] == 0 && cands[$0].contains(d) }
                if cells.count == 2 { spots[d] = cells }
            }
            let digits = spots.keys.sorted()
            for a in 0..<digits.count {
                for b in (a + 1)..<digits.count {
                    let d1 = digits[a], d2 = digits[b]
                    guard spots[d1] == spots[d2] else { continue }
                    let pair = Set([d1, d2])
                    let cells = spots[d1]!
                    let key = "hp-\(cells[0])-\(cells[1])"
                    guard !consumed.contains(key) else { continue }
                    var bans: [Int: Set<Int>] = [:]
                    for cell in cells {
                        let remove = cands[cell].subtracting(pair)
                        if !remove.isEmpty { bans[cell] = remove }
                    }
                    guard !bans.isEmpty else { continue }
                    return Finding(kind: "hidden-pair",
                                   cells: cells,
                                   support: house.filter { !cells.contains($0) },
                                   victims: cells,
                                   bans: bans,
                                   detail: "digits \(d1),\(d2) locked into cells \(cells[0]), \(cells[1])")
                        .withKey(key)
                }
            }
        }
        return nil
    }

    func findXWing(consumed: Set<String>) -> Finding? {
        for d in 1...n {
            // Rows as the base lines, columns as the cover lines, then the
            // transpose. The digit may only leave the two cover lines that the
            // four base cells sit on — never the whole board.
            for (bases, covers, rowMajor) in [(rows, cols, true), (cols, rows, false)] {
                var pairs: [(index: Int, cells: [Int])] = []
                for (index, base) in bases.enumerated() {
                    let cells = base.filter { values[$0] == 0 && cands[$0].contains(d) }
                    if cells.count == 2 { pairs.append((index, cells)) }
                }
                for a in 0..<pairs.count {
                    for b in (a + 1)..<pairs.count {
                        let ca = pairs[a].cells, cb = pairs[b].cells
                        let la = Set(ca.map { rowMajor ? $0 % n : $0 / n })
                        let lb = Set(cb.map { rowMajor ? $0 % n : $0 / n })
                        guard la == lb, la.count == 2 else { continue }
                        let key = "xw-\(d)-\(rowMajor ? "r" : "c")-\(pairs[a].index)-\(pairs[b].index)"
                        guard !consumed.contains(key) else { continue }
                        let base = Set(ca + cb)
                        let coverCells = la.sorted().flatMap { covers[$0] }
                        let victims = coverCells.filter {
                            !base.contains($0) && values[$0] == 0 && cands[$0].contains(d)
                        }
                        guard !victims.isEmpty else { continue }
                        var bans: [Int: Set<Int>] = [:]
                        for v in victims { bans[v] = [d] }
                        return Finding(kind: "x-wing",
                                       cells: ca + cb,
                                       support: coverCells.filter { !base.contains($0) },
                                       victims: victims,
                                       bans: bans,
                                       detail: "digit \(d) forms an X-Wing; clears \(victims.count) cell(s)")
                            .withKey(key)
                    }
                }
            }
        }
        return nil
    }

    func findYWing(consumed: Set<String>) -> Finding? {
        for pivot in 0..<count where values[pivot] == 0 && cands[pivot].count == 2 {
            let pair = cands[pivot].sorted()
            let a = pair[0], b = pair[1]
            let pincers = peers(pivot).filter { values[$0] == 0 && cands[$0].count == 2 }
            for p1 in pincers where cands[p1].contains(a) && !cands[p1].contains(b) {
                guard let c = cands[p1].subtracting([a]).first else { continue }
                for p2 in pincers where p2 != p1
                    && cands[p2].contains(b) && !cands[p2].contains(a) && cands[p2].contains(c) {
                    guard peers(p1).contains(p2) else { continue }
                    let key = "yw-\(pivot)-\(p1)-\(p2)"
                    guard !consumed.contains(key) else { continue }
                    let seen = Set(peers(p1)).intersection(peers(p2))
                    let victims = seen.filter {
                        $0 != pivot && $0 != p1 && $0 != p2 && values[$0] == 0 && cands[$0].contains(c)
                    }.sorted()
                    guard !victims.isEmpty else { continue }
                    var bans: [Int: Set<Int>] = [:]
                    for v in victims { bans[v] = [c] }
                    return Finding(kind: "y-wing",
                                   cells: [pivot, p1, p2],
                                   support: [],
                                   victims: victims,
                                   bans: bans,
                                   detail: "pivot \(pivot) pincers \(p1),\(p2) clear \(c) from \(victims.count) cell(s)")
                        .withKey(key)
                }
            }
        }
        return nil
    }

    // MARK: cage arithmetic

    // One cage straddles a block border: both halves get a known sum.
    func findCageSplitting(consumed: Set<String>) -> Finding? {
        for (index, block) in blocks.enumerated() {
            let a = analyse(block: block.cells, total: block.total)
            guard a.crossing.count == 1 else { continue }
            let cage = a.crossing[0]
            // A real split needs both halves to be worth reading; a one-cell
            // side is just an innie / outie single and is covered elsewhere.
            guard a.innies.count >= 2, a.outies.count >= 2 else { continue }
            let key = "cs-\(index)"
            guard !consumed.contains(key) else { continue }
            let innieSum = block.total - a.insideSum
            let outieSum = cage.sum - innieSum
            var proposed: [Cage] = []
            if a.innies.count >= 2 {
                let c = Cage(cells: a.innies, sum: innieSum, isVirtual: true)
                guard !Combinations.generate(sum: c.sum, size: c.cells.count, maxDigit: n).isEmpty else { continue }
                proposed.append(c)
            }
            if a.outies.count >= 2 {
                let c = Cage(cells: a.outies, sum: outieSum, isVirtual: true)
                guard !Combinations.generate(sum: c.sum, size: c.cells.count, maxDigit: n).isEmpty else { continue }
                proposed.append(c)
            }
            guard !proposed.isEmpty else { continue }
            // Only worth reporting when the split actually removes a candidate.
            var bans: [Int: Set<Int>] = [:]
            for virtual in proposed {
                for (cell, allowed) in restrictions(for: virtual) {
                    let remove = cands[cell].subtracting(allowed)
                    if !remove.isEmpty { bans[cell, default: []].formUnion(remove) }
                }
            }
            guard !bans.isEmpty else { continue }
            return Finding(kind: "cage-splitting",
                           cells: a.innies,
                           support: a.outies,
                           victims: Array(bans.keys).sorted(),
                           bans: bans,
                           virtualCages: proposed,
                           detail: "split into innie \(innieSum) and outie \(outieSum)")
                .withKey(key)
        }
        return nil
    }

    // Several cages cross a block border, but their combined innie cells still
    // have a known total.
    func findInniesOuties(consumed: Set<String>) -> Finding? {
        for (index, block) in blocks.enumerated() {
            let a = analyse(block: block.cells, total: block.total)
            // A wide innie region costs more than it teaches; keep the search
            // to the small groups a person would actually spot.
            guard a.crossing.count >= 2, (2...4).contains(a.innies.count) else { continue }
            let key = "io-\(index)"
            guard !consumed.contains(key) else { continue }
            let innieSum = block.total - a.insideSum
            let allowed = restrictionsForSum(cells: a.innies, target: innieSum)
            guard !allowed.isEmpty else { continue }
            var bans: [Int: Set<Int>] = [:]
            for cell in a.innies where values[cell] == 0 {
                let remove = cands[cell].subtracting(allowed[cell] ?? [])
                if !remove.isEmpty { bans[cell, default: []].formUnion(remove) }
            }
            guard !bans.isEmpty else { continue }
            return Finding(kind: "innies-outies",
                           cells: a.innies,
                           support: a.outies,
                           victims: Array(bans.keys).sorted(),
                           bans: bans,
                           detail: "innie cells sum to \(innieSum)")
                .withKey(key)
        }
        return nil
    }

    // Two cages that see each other completely cannot share a digit, so a
    // combination of one that starves the other can be dropped.
    func findCageCompare(consumed: Set<String>) -> Finding? {
        let active = cages.enumerated().filter { $0.element.sum > 0 }
            .filter { $0.element.cells.contains { values[$0] == 0 } }
        for (i, a) in active {
            for (j, b) in active where i != j {
                guard a.cells.allSatisfy({ ca in
                    b.cells.allSatisfy { cb in ca == cb || peers(ca).contains(cb) }
                }) else { continue }
                let key = "cc-\(i)-\(j)"
                guard !consumed.contains(key) else { continue }
                let combosA = combos(for: a)
                let combosB = combos(for: b)
                guard combosA.count > 1, !combosB.isEmpty else { continue }
                let bad = combosA.filter { x in
                    !combosB.contains { y in Set(y).isDisjoint(with: Set(x)) }
                }
                guard !bad.isEmpty, bad.count < combosA.count else { continue }
                let good = combosA.filter { !bad.contains($0) }
                var perCell: [Int: Set<Int>] = [:]
                for combo in good {
                    for cell in a.cells where values[cell] == 0 {
                        perCell[cell, default: []].formUnion(combo.filter { cands[cell].contains($0) })
                    }
                }
                var bans: [Int: Set<Int>] = [:]
                for cell in a.cells where values[cell] == 0 {
                    let remove = cands[cell].subtracting(perCell[cell] ?? [])
                    if !remove.isEmpty { bans[cell] = remove }
                }
                guard !bans.isEmpty else { continue }
                return Finding(kind: "cage-compare",
                               cells: a.cells,
                               support: b.cells,
                               victims: Array(bans.keys).sorted(),
                               bans: bans,
                               detail: "\(bad.count) of \(combosA.count) combinations starve the other cage")
                    .withKey(key)
            }
        }
        return nil
    }

    // Three cells in a house share a candidate set of exactly three digits, so
    // those digits leave every other cell of the house.
    func findNakedTriple(consumed: Set<String>) -> Finding? {
        for house in houses {
            let open = house.filter { values[$0] == 0 }
            guard open.count > 3 else { continue }
            for a in 0..<open.count {
                for b in (a + 1)..<open.count {
                    for c in (b + 1)..<open.count {
                        let trio = [open[a], open[b], open[c]]
                        var union = Set<Int>()
                        for cell in trio { union.formUnion(cands[cell]) }
                        guard union.count == 3 else { continue }
                        // A triple built on a solved-size cell is just a pair in
                        // disguise; keep the illustration honest.
                        guard trio.allSatisfy({ cands[$0].count >= 2 }) else { continue }
                        let key = "n3-\(trio[0])-\(trio[1])-\(trio[2])"
                        guard !consumed.contains(key) else { continue }
                        let victims = open.filter { !trio.contains($0) && !cands[$0].isDisjoint(with: union) }
                        guard !victims.isEmpty else { continue }
                        var bans: [Int: Set<Int>] = [:]
                        for v in victims { bans[v] = cands[v].intersection(union) }
                        return Finding(kind: "naked-triple",
                                       cells: trio,
                                       support: house.filter { !trio.contains($0) },
                                       victims: victims,
                                       bans: bans,
                                       detail: "triple \(union.sorted()) in cells \(trio)")
                            .withKey(key)
                    }
                }
            }
        }
        return nil
    }

    // Three digits of a house are confined to the same three cells, so those
    // cells lose every other candidate.
    func findHiddenTriple(consumed: Set<String>) -> Finding? {
        for house in houses {
            var spots: [Int: [Int]] = [:]
            for d in 1...n {
                let cells = house.filter { values[$0] == 0 && cands[$0].contains(d) }
                if cells.count == 2 || cells.count == 3 { spots[d] = cells }
            }
            let digits = spots.keys.sorted()
            guard digits.count >= 3 else { continue }
            for a in 0..<digits.count {
                for b in (a + 1)..<digits.count {
                    for c in (b + 1)..<digits.count {
                        let trio = Set([digits[a], digits[b], digits[c]])
                        var cells = Set<Int>()
                        for d in trio { cells.formUnion(spots[d] ?? []) }
                        guard cells.count == 3 else { continue }
                        let list = cells.sorted()
                        let key = "h3-\(list[0])-\(list[1])-\(list[2])"
                        guard !consumed.contains(key) else { continue }
                        var bans: [Int: Set<Int>] = [:]
                        for cell in list {
                            let remove = cands[cell].subtracting(trio)
                            if !remove.isEmpty { bans[cell] = remove }
                        }
                        guard !bans.isEmpty else { continue }
                        return Finding(kind: "hidden-triple",
                                       cells: list,
                                       support: house.filter { !list.contains($0) },
                                       victims: list,
                                       bans: bans,
                                       detail: "digits \(trio.sorted()) locked into cells \(list)")
                            .withKey(key)
                    }
                }
            }
        }
        return nil
    }

    // One cage pokes a single cell into the block and another pokes a single
    // cell out of it. Neither value is known on its own, but their difference
    // is: outie - innie = inside cages + outie cage clue - block total.
    func findOneInnieOneOutie(consumed: Set<String>) -> Finding? {
        for (index, block) in blocks.enumerated() {
            let a = analyse(block: block.cells, total: block.total)
            guard a.crossing.count == 2 else { continue }
            let set = Set(block.cells)
            var innieCage: Cage?
            var outieCage: Cage?
            for cage in a.crossing {
                let inside = cage.cells.filter { set.contains($0) }
                if inside.count == 1 { innieCage = cage }
                else if inside.count == cage.cells.count - 1 { outieCage = cage }
            }
            guard let ic = innieCage, let oc = outieCage, ic.cells != oc.cells else { continue }
            guard let innie = ic.cells.first(where: { set.contains($0) }),
                  let outie = oc.cells.first(where: { !set.contains($0) }) else { continue }
            guard values[innie] == 0, values[outie] == 0 else { continue }
            let diff = a.insideSum + oc.sum - block.total
            guard diff != 0 else { continue }
            let key = "io1-\(index)"
            guard !consumed.contains(key) else { continue }
            var bans: [Int: Set<Int>] = [:]
            let dropInnie = cands[innie].filter { x in
                let y = x + diff
                return !(1...n).contains(y) || !cands[outie].contains(y)
            }
            let dropOutie = cands[outie].filter { y in
                let x = y - diff
                return !(1...n).contains(x) || !cands[innie].contains(x)
            }
            if !dropInnie.isEmpty { bans[innie] = Set(dropInnie) }
            if !dropOutie.isEmpty { bans[outie] = Set(dropOutie) }
            guard !bans.isEmpty else { continue }
            return Finding(kind: "innie-outie-pair",
                           cells: [innie],
                           support: [outie],
                           victims: Array(bans.keys).sorted(),
                           bans: bans,
                           detail: "outie - innie = \(a.insideSum) + \(oc.sum) - \(block.total) = \(diff)")
                .withKey(key)
        }
        return nil
    }

    // Parity: a block has a known total, so once every cage and every cage
    // fragment inside it has a known parity except one, that last piece is
    // pinned to odd or even — which removes candidates of the other parity.
    func findParity(consumed: Set<String>) -> Finding? {
        for (index, block) in blocks.enumerated() {
            let set = Set(block.cells)
            var knownParity = 0
            var unknown: [Int]?
            var unknownCount = 0

            // Parity of a cell group: known when every cell is solved, or when
            // every candidate of every cell has the same parity.
            func parity(of cells: [Int]) -> Int? {
                var total = 0
                for cell in cells {
                    if values[cell] != 0 { total += values[cell]; continue }
                    guard !cands[cell].isEmpty else { return nil }
                    let first = cands[cell].first! % 2
                    guard cands[cell].allSatisfy({ $0 % 2 == first }) else { return nil }
                    total += first
                }
                return total % 2
            }

            for cage in cages where cage.sum > 0 {
                let inside = cage.cells.filter { set.contains($0) }
                guard !inside.isEmpty else { continue }
                if inside.count == cage.cells.count {
                    knownParity = (knownParity + cage.sum) % 2
                    continue
                }
                if let p = parity(of: inside) {
                    knownParity = (knownParity + p) % 2
                } else {
                    unknownCount += 1
                    unknown = inside
                }
            }
            guard unknownCount == 1, let group = unknown else { continue }
            let empties = group.filter { values[$0] == 0 }
            guard !empties.isEmpty, empties.count <= 6 else { continue }
            let key = "par-\(index)"
            guard !consumed.contains(key) else { continue }

            let placedParity = group.reduce(0) { $0 + (values[$1] != 0 ? values[$1] : 0) } % 2
            let wanted = (block.total % 2 + 2 - (knownParity + placedParity) % 2) % 2
            let options = empties.map { cands[$0].sorted() }
            guard options.allSatisfy({ !$0.isEmpty }) else { continue }

            var perCell: [Int: Set<Int>] = [:]
            var assignment = [Int](repeating: 0, count: empties.count)
            var budget = 60_000
            func rec(_ k: Int, _ paritySoFar: Int) {
                budget -= 1
                if budget < 0 { return }
                if k == empties.count {
                    guard paritySoFar % 2 == wanted else { return }
                    for j in 0..<empties.count { perCell[empties[j], default: []].insert(assignment[j]) }
                    return
                }
                let cell = empties[k]
                let seen = peers(cell)
                for d in options[k] {
                    var clash = false
                    for j in 0..<k where assignment[j] == d && seen.contains(empties[j]) { clash = true; break }
                    if clash { continue }
                    assignment[k] = d
                    rec(k + 1, paritySoFar + d)
                }
            }
            rec(0, 0)
            guard budget >= 0, !perCell.isEmpty else { continue }

            var bans: [Int: Set<Int>] = [:]
            for cell in empties {
                let remove = cands[cell].subtracting(perCell[cell] ?? [])
                if !remove.isEmpty { bans[cell] = remove }
            }
            guard !bans.isEmpty else { continue }
            return Finding(kind: "parity",
                           cells: group,
                           support: block.cells.filter { !group.contains($0) },
                           victims: Array(bans.keys).sorted(),
                           bans: bans,
                           detail: "block total \(block.total) forces the unknown piece to be \(wanted == 1 ? "odd" : "even")")
                .withKey(key)
        }
        return nil
    }

    // MARK: application

    func apply(_ finding: Finding) {
        if let place = finding.place { values[place.cell] = place.digit }
        for (cell, digits) in finding.bans { banned[cell].formUnion(digits) }
        for cage in finding.virtualCages {
            guard !virtualCages.contains(where: { $0.cells == cage.cells && $0.sum == cage.sum }) else { continue }
            virtualCages.append(cage)
        }
        recompute()
    }

    func snapshot() -> (values: [Int], cands: [Set<Int>]) { (values, cands) }
}

// MARK: - Rendering

struct AnnotatedBoard: View {
    let puzzle: Puzzle
    let progress: Progress
    let palette: Palette
    let primary: [Int]
    let secondary: [Int]
    let victims: [Int]

    private let primaryColor = Color(red: 0.90, green: 0.22, blue: 0.22)
    private let secondaryColor = Color(red: 0.10, green: 0.45, blue: 0.90)
    private let victimColor = Color(red: 0.95, green: 0.55, blue: 0.08)

    var body: some View {
        SudokuBoard(puzzle: puzzle,
                    progress: progress,
                    selected: [],
                    palette: palette,
                    select: { _, _ in })
            .overlay {
                GeometryReader { geo in
                    let side = min(geo.size.width, geo.size.height)
                    let w = side / CGFloat(puzzle.size)
                    ZStack(alignment: .topLeading) {
                        ForEach(secondary, id: \.self) { i in
                            RoundedRectangle(cornerRadius: w * 0.12, style: .continuous)
                                .stroke(secondaryColor, lineWidth: max(2, w * 0.045))
                                .frame(width: w * 0.94, height: w * 0.94)
                                .offset(x: CGFloat(i % puzzle.size) * w + w * 0.03,
                                        y: CGFloat(i / puzzle.size) * w + w * 0.03)
                        }
                        ForEach(primary, id: \.self) { i in
                            RoundedRectangle(cornerRadius: w * 0.12, style: .continuous)
                                .stroke(primaryColor, lineWidth: max(3, w * 0.07))
                                .background(RoundedRectangle(cornerRadius: w * 0.12, style: .continuous)
                                    .fill(primaryColor.opacity(0.10)))
                                .frame(width: w * 0.94, height: w * 0.94)
                                .offset(x: CGFloat(i % puzzle.size) * w + w * 0.03,
                                        y: CGFloat(i / puzzle.size) * w + w * 0.03)
                        }
                        // Inset so a cell that is both part of the pattern and a
                        // victim still shows both markers.
                        ForEach(victims, id: \.self) { i in
                            RoundedRectangle(cornerRadius: w * 0.08, style: .continuous)
                                .stroke(victimColor, lineWidth: max(2, w * 0.055))
                                .frame(width: w * 0.56, height: w * 0.56)
                                .offset(x: CGFloat(i % puzzle.size) * w + w * 0.22,
                                        y: CGFloat(i / puzzle.size) * w + w * 0.22)
                        }
                    }
                }
            }
    }
}

@MainActor
func render(_ puzzle: Puzzle,
            values: [Int],
            cands: [Set<Int>],
            primary: [Int],
            secondary: [Int],
            victims: [Int],
            side: CGFloat = 400) -> Data? {
    var progress = Progress(count: puzzle.count)
    for i in 0..<puzzle.count {
        progress.values[i] = UInt8(values[i])
        if values[i] == 0 {
            var mask: UInt16 = 0
            for d in cands[i] { mask |= UInt16(1) << UInt16(d - 1) }
            progress.notes[i] = mask
        }
    }
    let view = AnnotatedBoard(puzzle: puzzle,
                              progress: progress,
                              palette: .light,
                              primary: primary,
                              secondary: secondary,
                              victims: victims)
        .frame(width: side, height: side)
    let renderer = ImageRenderer(content: view)
    renderer.scale = 2
    guard let image = renderer.uiImage else { return nil }
    return image.jpegData(compressionQuality: 0.62)
}

// MARK: - Driver

// Techniques that place a digit get an "after" frame; eliminations are
// explained by the article text plus the highlighted victims.
private let placingKinds: Set<String> = [
    "naked-single", "hidden-single", "rule-45", "innie-single", "outie-single"
]

// Diagnostics go to stderr so a piped stdout keeps only the image manifest.
func log(_ text: String) {
    FileHandle.standardError.write((text + "\n").data(using: .utf8)!)
}

@main
struct StrategyArt {
    @MainActor
    static func main() async {
        let args = CommandLine.arguments
        guard args.count >= 3 else {
            print("usage: strategy-art <Delius.ttf> <puzzle,id,...>")
            return
        }
        // Registering through fontd stalls in a spawned simulator process, so
        // the font is handed to CoreText directly instead.
        if let data = try? Data(contentsOf: URL(fileURLWithPath: args[1])),
           let provider = CGDataProvider(data: data as CFData),
           let cgFont = CGFont(provider) {
            let status = CTFontManagerRegisterGraphicsFont(cgFont, nil)
            } else {
            log("font load failed")
        }
        let ids = args[2].split(separator: ",").compactMap { Int($0) }
        // Kinds that already have an illustration in the app bundle. They are
        // still applied while solving, they just do not overwrite the shipped
        // artwork (the article captions quote those exact boards).
        // simctl spawn does not forward the environment, so the skip list is an
        // optional fourth argument.
        let skipList = args.count >= 4 ? args[3] : (ProcessInfo.processInfo.environment["SKIP_KINDS"] ?? "")
        let skip = Set(skipList.split(separator: ",").map(String.init))
        let site = Website()
        var shots: [(name: String, data: Data)] = []
        var seen = Set<String>()
        // One illustration per puzzle keeps the articles from all showing the
        // same board; the remaining puzzles supply the later techniques.
        var usedPuzzles = Set<Int>()
        log("start ids \(ids.count) skip \(skip.sorted())")

        for id in ids {
            guard let fetched = try? await site.fetch(id) else { log("fetch failed \(id)"); continue }
            let puzzle = fetched.puzzle
            // Greater-Than puzzles are constrained by comparison signs this
            // replay does not model, so they would only produce noise.
            guard puzzle.kind == 1 else { log("skip \(id) kind \(puzzle.kind)"); continue }
            let solver = KillerSolver(puzzle)
            var consumed = Set<String>()
            var step = 0
            var localShots: [(name: String, data: Data)] = []
            var localKinds: [String] = []
            var corruptAt: String?

            func next() -> Finding? {
                if let f = solver.findNakedSingle() { return f }
                if let f = solver.findHiddenSingle() { return f }
                if let f = solver.findRule45() { return f }
                if let f = solver.findInnieSingle() { return f }
                if let f = solver.findOutieSingle() { return f }
                if let f = solver.findUniqueCombination(consumed: consumed) { return f }
                if let f = solver.findPointingPair(consumed: consumed) { return f }
                if let f = solver.findBoxLineReduction(consumed: consumed) { return f }
                if let f = solver.findNakedPair(consumed: consumed) { return f }
                if let f = solver.findHiddenPair(consumed: consumed) { return f }
                if let f = solver.findNakedTriple(consumed: consumed) { return f }
                if let f = solver.findHiddenTriple(consumed: consumed) { return f }
                if let f = solver.findCapturedCandidates(consumed: consumed) { return f }
                if let f = solver.findPointingCage(consumed: consumed) { return f }
                if let f = solver.findOneInnieOneOutie(consumed: consumed) { return f }
                if let f = solver.findCageSplitting(consumed: consumed) { return f }
                if let f = solver.findInniesOuties(consumed: consumed) { return f }
                if let f = solver.findCageCompare(consumed: consumed) { return f }
                if let f = solver.findParity(consumed: consumed) { return f }
                if let f = solver.findXWing(consumed: consumed) { return f }
                if let f = solver.findYWing(consumed: consumed) { return f }
                return nil
            }

            while !solver.solved && step < 600 {
                step += 1
                guard let f = next() else { break }
                if !f.key.isEmpty { consumed.insert(f.key) }
                // DEBUG: report the first step that removes a true answer.
                let lostBefore = (0..<puzzle.count).filter {
                    solver.values[$0] == 0 && !solver.cands[$0].contains(puzzle.answer($0))
                }
                if !seen.contains(f.kind), !usedPuzzles.contains(id), !skip.contains(f.kind) {
                    seen.insert(f.kind)
                    usedPuzzles.insert(id)
                    let before = solver.snapshot()
                    solver.apply(f)
                    let after = solver.snapshot()
                    if let data = render(puzzle, values: before.values, cands: before.cands,
                                         primary: f.cells, secondary: f.support, victims: f.victims) {
                        localShots.append((name: "\(f.kind)-before.jpg", data: data))
                    }
                    if placingKinds.contains(f.kind),
                       let data = render(puzzle, values: after.values, cands: after.cands,
                                         primary: f.cells, secondary: f.support, victims: f.victims) {
                        localShots.append((name: "\(f.kind)-after.jpg", data: data))
                    }
                    localKinds.append(f.kind)
                    log("SHOT \(id) difficulty \(puzzle.difficulty) \(f.kind) \(f.detail)")
                } else {
                    solver.apply(f)
                }
                let lostAfter = (0..<puzzle.count).filter {
                    solver.values[$0] == 0 && !solver.cands[$0].contains(puzzle.answer($0))
                }
                if corruptAt == nil, lostAfter.count > lostBefore.count {
                    let fresh = Set(lostAfter).subtracting(lostBefore).sorted()
                    corruptAt = "\(f.kind) \(f.detail) | lost \(fresh) answers \(fresh.map { puzzle.answer($0) })"
                }
            }
            if let corruptAt {
                log("CORRUPT \(id) at \(corruptAt) - dropping \(localKinds)")
                for kind in localKinds { seen.remove(kind); usedPuzzles.remove(id) }
            } else {
                shots.append(contentsOf: localShots)
            }
            let ok = (0..<puzzle.count).allSatisfy { solver.values[$0] == puzzle.answer($0) }
            let empty = solver.values.filter { $0 == 0 }.count
            let noCand = (0..<puzzle.count).filter { solver.values[$0] == 0 && solver.cands[$0].isEmpty }.count
            let missingTrue = (0..<puzzle.count).filter { solver.values[$0] == 0 && !solver.cands[$0].contains(puzzle.answer($0)) }.count
            log("SOLVE \(id) difficulty \(puzzle.difficulty) steps \(step) solved \(ok) empty \(empty) zeroCand \(noCand) candMissingAnswer \(missingTrue)")
        }

        log("KINDS \(seen.sorted().joined(separator: ","))")
        var manifest: [[String: String]] = []
        for shot in shots {
            manifest.append(["name": shot.name, "base64": shot.data.base64EncodedString()])
        }
        let json = try! JSONSerialization.data(withJSONObject: ["images": manifest])
        FileHandle.standardOutput.write("MANIFEST\n".data(using: .utf8)!)
        FileHandle.standardOutput.write(json)
        FileHandle.standardOutput.write("\n".data(using: .utf8)!)
    }
}
