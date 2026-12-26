import Foundation

// MARK: - Hint engine
//
// The old hint simply revealed the next unsolved cell in board order, which is
// exactly how nobody solves a killer sudoku. This engine walks the same ladder
// a person does: fix a wrong entry first, then the cheapest technique that
// makes progress (singles, cage arithmetic, innies/outies, pairs, box-line
// reductions), and only reveals a cell when nothing above applies. Every step
// names the technique it used and explains why in board coordinates.
//
// Every placement is verified against the stored solution before it is
// returned, so a bug in a technique can never fill a cell with a wrong digit.

// Techniques, ordered roughly by how early a solver would reach for them.
// `guideID` matches an entry in the bundled Strategies/strategies.json.
enum HintStrategy: String {
    case correction
    case nakedSingle
    case hiddenSingle
    case cageSingle
    case uniqueCombination
    case cageArithmetic
    case cageCompare
    case innieSingle
    case outieSingle
    case nakedPair
    case hiddenPair
    case pointingPair
    case boxLine
    case reveal

    var title: String { Loc.string("hint.strategy.\(rawValue)") }

    var guideID: String? {
        switch self {
        case .nakedSingle: return "naked-single"
        case .hiddenSingle, .cageSingle: return "hidden-single"
        case .uniqueCombination, .cageArithmetic: return "unique-combination"
        case .cageCompare: return "cage-compare"
        case .innieSingle: return "innie-single"
        case .outieSingle: return "outie-single"
        case .nakedPair: return "naked-pair"
        case .hiddenPair: return "hidden-pair"
        case .pointingPair: return "pointing-pair"
        case .boxLine: return "box-line"
        case .correction, .reveal: return nil
        }
    }
}

// One hint. `digit == 0` means "clear the wrong value in `cell`"; any other
// value is written into `cell` as a full-size entry. `chain` lists the
// eliminations that had to be applied before the placement became available.
struct HintStep {
    let strategy: HintStrategy
    let cell: Int
    let digit: Int
    let support: Set<Int>
    let reason: String
    let chain: [String]
    let noteRemovals: [Int: UInt16]
}

enum HintEngine {
    // `focus` is the current selection: a mistake or an unsolvable cell inside
    // it is preferred over the first one in board order.
    static func next(puzzle: Puzzle, progress: Progress, focus: Set<Int> = []) -> HintStep? {
        let n = puzzle.size
        let count = puzzle.count
        guard n >= 2, n <= 9,
              progress.values.count == count, progress.notes.count == count else { return nil }
        let grid = Grid(puzzle)

        // A wrong entry poisons every later deduction, so it is always first.
        var wrong: [Int] = []
        for i in 0..<count where puzzle.given(i) == 0 {
            let v = Int(progress.values[i])
            if v != 0, v != puzzle.answer(i) { wrong.append(i) }
        }
        if !wrong.isEmpty {
            let target = focus.sorted().first { wrong.contains($0) } ?? wrong[0]
            return HintStep(strategy: .correction,
                            cell: target,
                            digit: 0,
                            support: [target],
                            reason: Loc.format("hint.reason.correction",
                                               grid.coord(target), Int(progress.values[target])),
                            chain: [],
                            noteRemovals: [:])
        }

        var fixed = [Int](repeating: 0, count: count)
        for i in 0..<count {
            fixed[i] = puzzle.given(i) != 0 ? puzzle.given(i) : Int(progress.values[i])
        }
        let deduction = Deduction(grid: grid, fixed: fixed)
        return deduction.next(focus: focus) { puzzle.answer($0) }
    }
}

// MARK: - Board geometry

private struct Grid {
    let n: Int
    let count: Int
    let boxRows: Int
    let boxCols: Int
    let rows: [[Int]]
    let cols: [[Int]]
    let boxes: [[Int]]
    let units: [(name: String, cells: [Int])]
    let cageOf: [Int]
    let cages: [Int]
    let cageCells: [Int: [Int]]
    // 0 means the sum is not published (greater-than puzzles hide some of them).
    let sums: [Int: Int]
    let relations: [Puzzle.Relation]
    let hasCages: Bool

    init(_ p: Puzzle) {
        let n = p.size
        self.n = n
        count = p.count
        boxRows = p.boxRows
        boxCols = p.boxCols
        let rowCells = (0..<n).map { r in (0..<n).map { r * n + $0 } }
        let colCells = (0..<n).map { c in (0..<n).map { $0 * n + c } }
        let boxesPerRow = max(1, n / max(1, p.boxCols))
        let boxCells: [[Int]] = (0..<n).map { b in
            let br = b / boxesPerRow, bc = b % boxesPerRow
            var cells: [Int] = []
            for r in (br * p.boxRows)..<(br * p.boxRows + p.boxRows) {
                for c in (bc * p.boxCols)..<(bc * p.boxCols + p.boxCols) where r < n && c < n {
                    cells.append(r * n + c)
                }
            }
            return cells
        }
        rows = rowCells
        cols = colCells
        boxes = boxCells
        // Built incrementally: the chained +map expression exceeds the
        // type-checker's time budget on the GitHub Actions Swift toolchain.
        var unitList: [(name: String, cells: [Int])] = []
        unitList.reserveCapacity(3 * n)
        for r in 0..<n { unitList.append((Loc.format("hint.unit.row", r + 1), rowCells[r])) }
        for c in 0..<n { unitList.append((Loc.format("hint.unit.col", c + 1), colCells[c])) }
        for b in 0..<n { unitList.append((Loc.format("hint.unit.box", b + 1), boxCells[b])) }
        units = unitList

        hasCages = p.kind != 0
        if hasCages {
            cageOf = (0..<p.count).map { p.cage($0) }
            let map = p.cache.cellsByCage(for: p)
            cageCells = map.mapValues { $0.sorted() }
            cages = map.keys.sorted()
            let all = p.sums
            var s: [Int: Int] = [:]
            for cage in cages { s[cage] = cage < all.count ? all[cage] : 0 }
            sums = s
        } else {
            cageOf = [Int](repeating: -1, count: p.count)
            cageCells = [:]
            cages = []
            sums = [:]
        }
        relations = p.kind == 2 ? p.relations : []
    }

    func coord(_ i: Int) -> String { Loc.format("hint.coord", i / n + 1, i % n + 1) }
    func boxOf(_ i: Int) -> Int {
        let boxesPerRow = max(1, n / max(1, boxCols))
        return (i / n) / max(1, boxRows) * boxesPerRow + (i % n) / max(1, boxCols)
    }
    func cageName(_ cage: Int) -> String { Loc.format("hint.unit.cage", cage + 1) }

    // Every cell that shares a row, column, box or cage with `i`.
    func peers(_ i: Int) -> [Int] {
        var set: Set<Int> = []
        for c in rows[i / n] { set.insert(c) }
        for c in cols[i % n] { set.insert(c) }
        if boxOf(i) < boxes.count { for c in boxes[boxOf(i)] { set.insert(c) } }
        if hasCages, let cells = cageCells[cageOf[i]] { for c in cells { set.insert(c) } }
        set.remove(i)
        return Array(set)
    }
}

// MARK: - Deduction

private final class Deduction {
    private struct Elimination {
        let strategy: HintStrategy
        let removals: [(cell: Int, mask: UInt16)]
        let support: Set<Int>
        let reason: String
    }

    private let g: Grid
    private let fixed: [Int]
    private var masks: [UInt16]
    // Which technique last narrowed a cell; a lone candidate is credited to it.
    private var cause: [HintStrategy]
    // Sum candidates per cage (a single value for classic killer cages).
    private var sums: [Int: Set<Int>]
    private var relationCages: Set<Int> = []
    private var chain: [String] = []
    private var noteRemovals: [Int: UInt16] = [:]
    private var support: Set<Int> = []

    init(grid: Grid, fixed: [Int]) {
        g = grid
        self.fixed = fixed
        let full = Deduction.fullMask(grid.n)
        masks = [UInt16](repeating: full, count: grid.count)
        cause = [HintStrategy](repeating: .nakedSingle, count: grid.count)
        for i in 0..<grid.count where fixed[i] != 0 { masks[i] = Deduction.bit(fixed[i]) }
        for i in 0..<grid.count where fixed[i] == 0 {
            var m = full
            for j in grid.peers(i) where fixed[j] != 0 { m &= ~Deduction.bit(fixed[j]) }
            masks[i] = m
        }
        sums = [:]
        for cage in grid.cages {
            let size = grid.cageCells[cage]?.count ?? 0
            if let known = grid.sums[cage], known > 0 {
                sums[cage] = [known]
            } else {
                // Greater-than puzzles hide some sums: any total a set of
                // `size` distinct digits can reach is still possible.
                sums[cage] = Set(Deduction.allCombos(size: size, maxDigit: grid.n).map { $0.reduce(0, +) })
            }
        }
        propagate()
    }

    // MARK: driver

    func next(focus: Set<Int>, answer: (Int) -> Int) -> HintStep? {
        for _ in 0..<16 {
            if let step = placement(answer: answer) { return step }
            guard let elimination = elimination() else { break }
            apply(elimination)
            propagate()
        }
        return fallback(focus: focus, answer: answer)
    }

    // MARK: propagation

    private func propagate() {
        var changed = true
        var rounds = 0
        while changed, rounds < 24 {
            changed = false
            rounds += 1
            if !g.relations.isEmpty, narrowSums() { changed = true }
            for cage in g.cages {
                guard let cells = g.cageCells[cage], let allowed = sums[cage] else { continue }
                let unions = Deduction.cageUnions(cells: cells, masks: masks, allowed: allowed, n: g.n)
                let strategy: HintStrategy = relationCages.contains(cage) ? .cageCompare : .uniqueCombination
                for (k, cell) in cells.enumerated() where fixed[cell] == 0 {
                    let merged = masks[cell] & unions[k]
                    // A zero union would mean the board contradicts itself;
                    // keep the old mask rather than blanking the cell.
                    guard merged != 0, merged != masks[cell] else { continue }
                    masks[cell] = merged
                    cause[cell] = strategy
                    changed = true
                }
            }
        }
    }

    // Cage sums compared by the > / < signs: drop totals no partner can satisfy.
    private func narrowSums() -> Bool {
        var anyChange = false
        var again = true
        var rounds = 0
        while again, rounds < 16 {
            again = false
            rounds += 1
            for r in g.relations {
                guard let sa = sums[r.a], let sb = sums[r.b] else { continue }
                guard sa.count > 1 || sb.count > 1 else { continue }
                let na = sa.filter { s in sb.contains { r.matches(s, $0) } }
                let nb = sb.filter { t in sa.contains { s in r.matches(s, t) } }
                if !na.isEmpty, na.count != sa.count {
                    sums[r.a] = na; relationCages.insert(r.a); anyChange = true; again = true
                }
                if !nb.isEmpty, nb.count != sb.count {
                    sums[r.b] = nb; relationCages.insert(r.b); anyChange = true; again = true
                }
            }
        }
        return anyChange
    }

    // MARK: placements

    private func placement(answer: (Int) -> Int) -> HintStep? {
        if let step = nakedSingle(answer: answer) { return step }
        if let step = hiddenSingle(answer: answer) { return step }
        if let step = cageSingle(answer: answer) { return step }
        if let step = innieOutie(answer: answer) { return step }
        return nil
    }

    private func step(_ strategy: HintStrategy, cell: Int, digit: Int,
                      support extra: Set<Int>, reason: String,
                      answer: (Int) -> Int) -> HintStep? {
        // Defensive: never hand back a digit the solution disagrees with.
        guard digit >= 1, digit <= g.n, answer(cell) == digit else { return nil }
        return HintStep(strategy: strategy,
                        cell: cell,
                        digit: digit,
                        support: support.union(extra),
                        reason: reason,
                        chain: chain,
                        noteRemovals: noteRemovals)
    }

    private func nakedSingle(answer: (Int) -> Int) -> HintStep? {
        for i in 0..<g.count where fixed[i] == 0 {
            let m = masks[i]
            guard m != 0, m & (m - 1) == 0 else { continue }
            let digit = Deduction.digit(m)
            switch cause[i] {
            case .uniqueCombination, .cageCompare:
                let cage = g.cageOf[i]
                let cells = g.cageCells[cage] ?? [i]
                let known = g.sums[cage] ?? 0
                let combos = assignableCombos(cage: cage)
                let name = g.cageName(cage)
                if cause[i] == .cageCompare {
                    let reason = Loc.format("hint.reason.cageCompare", name, digit, g.coord(i))
                    if let s = step(.cageCompare, cell: i, digit: digit,
                                    support: Set(cells), reason: reason, answer: answer) { return s }
                } else if combos.count == 1, known > 0 {
                    let reason = Loc.format("hint.reason.uniqueCombination", name, known, cells.count,
                                            Deduction.comboText(combos[0]), g.coord(i), digit)
                    if let s = step(.uniqueCombination, cell: i, digit: digit,
                                    support: Set(cells), reason: reason, answer: answer) { return s }
                } else {
                    let reason = known > 0
                        ? Loc.format("hint.reason.cageArithmetic", name, known, cells.count, digit, g.coord(i))
                        : Loc.format("hint.reason.cageArithmeticHidden", name, cells.count, digit, g.coord(i))
                    if let s = step(.cageArithmetic, cell: i, digit: digit,
                                    support: Set(cells), reason: reason, answer: answer) { return s }
                }
            default:
                let blockers = g.peers(i).filter { fixed[$0] != 0 }
                let reason = Loc.format("hint.reason.nakedSingle", g.coord(i), digit)
                if let s = step(.nakedSingle, cell: i, digit: digit,
                                support: Set([i] + blockers), reason: reason, answer: answer) { return s }
            }
        }
        return nil
    }

    private func hiddenSingle(answer: (Int) -> Int) -> HintStep? {
        for unit in g.units {
            for d in 1...g.n {
                if unit.cells.contains(where: { fixed[$0] == d }) { continue }
                let spots = unit.cells.filter { fixed[$0] == 0 && masks[$0] & Deduction.bit(d) != 0 }
                guard spots.count == 1 else { continue }
                let cell = spots[0]
                let reason = Loc.format("hint.reason.hiddenSingle", g.coord(cell), d, unit.name)
                if let s = step(.hiddenSingle, cell: cell, digit: d,
                                support: Set(unit.cells), reason: reason, answer: answer) { return s }
            }
        }
        return nil
    }

    private func cageSingle(answer: (Int) -> Int) -> HintStep? {
        guard g.hasCages else { return nil }
        for cage in g.cages {
            guard let cells = g.cageCells[cage] else { continue }
            for d in 1...g.n {
                if cells.contains(where: { fixed[$0] == d }) { continue }
                let spots = cells.filter { fixed[$0] == 0 && masks[$0] & Deduction.bit(d) != 0 }
                guard spots.count == 1 else { continue }
                let cell = spots[0]
                let reason = Loc.format("hint.reason.cageSingle", g.coord(cell), g.cageName(cage), d)
                if let s = step(.cageSingle, cell: cell, digit: d,
                                support: Set(cells), reason: reason, answer: answer) { return s }
            }
        }
        return nil
    }

    // Rule of 45: a house always totals n(n+1)/2, so a single cell left over
    // (innie) or sticking out (outie) is forced by the cage sums.
    private func innieOutie(answer: (Int) -> Int) -> HintStep? {
        guard g.hasCages else { return nil }
        let total = g.n * (g.n + 1) / 2
        for unit in g.units {
            let house = Set(unit.cells)
            var inside: [Int] = []
            var crossing: [Int] = []
            for cage in Set(unit.cells.map { g.cageOf[$0] }) {
                let cells = g.cageCells[cage] ?? []
                if cells.allSatisfy({ house.contains($0) }) { inside.append(cage) }
                else { crossing.append(cage) }
            }
            let innies = unit.cells.filter { crossing.contains(g.cageOf[$0]) }
            var outies: [Int] = []
            for cage in crossing {
                for c in g.cageCells[cage] ?? [] where !house.contains(c) { outies.append(c) }
            }
            if innies.count == 1, inside.allSatisfy({ singleSum($0) != nil }) {
                let known = inside.reduce(0) { $0 + (singleSum($1) ?? 0) }
                let digit = total - known
                let cell = innies[0]
                if digit >= 1, digit <= g.n, fixed[cell] == 0,
                   masks[cell] & Deduction.bit(digit) != 0 {
                    let reason = Loc.format("hint.reason.innieSingle", g.coord(cell), unit.name, total, digit)
                    if let s = step(.innieSingle, cell: cell, digit: digit,
                                    support: house, reason: reason, answer: answer) { return s }
                }
            }
            if outies.count == 1, (inside + crossing).allSatisfy({ singleSum($0) != nil }) {
                let known = (inside + crossing).reduce(0) { $0 + (singleSum($1) ?? 0) }
                let digit = known - total
                let cell = outies[0]
                if digit >= 1, digit <= g.n, fixed[cell] == 0,
                   masks[cell] & Deduction.bit(digit) != 0 {
                    let reason = Loc.format("hint.reason.outieSingle", g.coord(cell), unit.name, digit)
                    if let s = step(.outieSingle, cell: cell, digit: digit,
                                    support: house.union([cell]), reason: reason, answer: answer) { return s }
                }
            }
        }
        return nil
    }

    private func fallback(focus: Set<Int>, answer: (Int) -> Int) -> HintStep? {
        let empties = (0..<g.count).filter { fixed[$0] == 0 }
        guard !empties.isEmpty else { return nil }
        let tightest = empties.sorted {
            let a = masks[$0].nonzeroBitCount, b = masks[$1].nonzeroBitCount
            return a == b ? $0 < $1 : a < b
        }
        let cell = focus.sorted().first { empties.contains($0) } ?? tightest[0]
        let digit = answer(cell)
        let reason = Loc.format("hint.reason.reveal", g.coord(cell), digit)
        return HintStep(strategy: .reveal, cell: cell, digit: digit,
                        support: support.union([cell]), reason: reason,
                        chain: chain, noteRemovals: noteRemovals)
    }

    // MARK: eliminations

    private func elimination() -> Elimination? {
        if let e = nakedPair() { return e }
        if let e = hiddenPair() { return e }
        if let e = pointingPair() { return e }
        if let e = boxLine() { return e }
        return nil
    }

    private func apply(_ e: Elimination) {
        for r in e.removals {
            masks[r.cell] &= ~r.mask
            noteRemovals[r.cell, default: 0] |= r.mask
        }
        support.formUnion(e.support)
        chain.append(e.reason)
    }

    private func nakedPair() -> Elimination? {
        for unit in g.units {
            let empties = unit.cells.filter { fixed[$0] == 0 }
            guard empties.count > 2 else { continue }
            for a in empties.indices {
                for b in (a + 1)..<empties.count {
                    let ca = empties[a], cb = empties[b]
                    let m = masks[ca]
                    guard m == masks[cb], m.nonzeroBitCount == 2 else { continue }
                    let victims = empties.filter { $0 != ca && $0 != cb && masks[$0] & m != 0 }
                    guard !victims.isEmpty else { continue }
                    let text = Deduction.digitsText(m)
                    let reason = Loc.format("hint.reason.nakedPair", g.coord(ca), g.coord(cb),
                                            text, text, unit.name)
                    return Elimination(strategy: .nakedPair,
                                       removals: victims.map { (cell: $0, mask: masks[$0] & m) },
                                       support: Set([ca, cb] + victims),
                                       reason: reason)
                }
            }
        }
        return nil
    }

    private func hiddenPair() -> Elimination? {
        for unit in g.units {
            let empties = unit.cells.filter { fixed[$0] == 0 }
            var spots: [Int: [Int]] = [:]
            for d in 1...g.n {
                let s = empties.filter { masks[$0] & Deduction.bit(d) != 0 }
                if s.count == 2 { spots[d] = s }
            }
            let digits = spots.keys.sorted()
            guard digits.count > 1 else { continue }
            for a in digits.indices {
                for b in (a + 1)..<digits.count {
                    let d1 = digits[a], d2 = digits[b]
                    guard spots[d1] == spots[d2], let cells = spots[d1] else { continue }
                    let keep = Deduction.bit(d1) | Deduction.bit(d2)
                    var removals: [(cell: Int, mask: UInt16)] = []
                    for c in cells where masks[c] & ~keep != 0 {
                        removals.append((cell: c, mask: masks[c] & ~keep))
                    }
                    guard !removals.isEmpty else { continue }
                    let reason = Loc.format("hint.reason.hiddenPair", unit.name,
                                            Deduction.digitsText(keep),
                                            Deduction.digitsText(keep),
                                            cells.map { g.coord($0) }.joined(separator: ", "))
                    return Elimination(strategy: .hiddenPair, removals: removals,
                                       support: Set(cells), reason: reason)
                }
            }
        }
        return nil
    }

    // Every candidate for d inside a box sits on one line: clear d from the
    // rest of that line.
    private func pointingPair() -> Elimination? {
        for (index, box) in g.boxes.enumerated() {
            let name = Loc.format("hint.unit.box", index + 1)
            for d in 1...g.n {
                let spots = box.filter { fixed[$0] == 0 && masks[$0] & Deduction.bit(d) != 0 }
                guard spots.count >= 2 else { continue }
                let rows = Set(spots.map { $0 / g.n })
                if rows.count == 1, let r = rows.first {
                    let victims = g.rows[r].filter {
                        !box.contains($0) && fixed[$0] == 0 && masks[$0] & Deduction.bit(d) != 0
                    }
                    if !victims.isEmpty {
                        let line = Loc.format("hint.unit.row", r + 1)
                        let reason = Loc.format("hint.reason.pointingPair", name, d, line)
                        return Elimination(strategy: .pointingPair,
                                           removals: victims.map { (cell: $0, mask: Deduction.bit(d)) },
                                           support: Set(spots + victims), reason: reason)
                    }
                }
                let cols = Set(spots.map { $0 % g.n })
                if cols.count == 1, let c = cols.first {
                    let victims = g.cols[c].filter {
                        !box.contains($0) && fixed[$0] == 0 && masks[$0] & Deduction.bit(d) != 0
                    }
                    if !victims.isEmpty {
                        let line = Loc.format("hint.unit.col", c + 1)
                        let reason = Loc.format("hint.reason.pointingPair", name, d, line)
                        return Elimination(strategy: .pointingPair,
                                           removals: victims.map { (cell: $0, mask: Deduction.bit(d)) },
                                           support: Set(spots + victims), reason: reason)
                    }
                }
            }
        }
        return nil
    }

    // Every candidate for d on a line sits in one box: clear d from the rest
    // of that box.
    private func boxLine() -> Elimination? {
        let lines: [(name: String, cells: [Int])] =
            (0..<g.n).map { (Loc.format("hint.unit.row", $0 + 1), g.rows[$0]) }
            + (0..<g.n).map { (Loc.format("hint.unit.col", $0 + 1), g.cols[$0]) }
        for line in lines {
            for d in 1...g.n {
                let spots = line.cells.filter { fixed[$0] == 0 && masks[$0] & Deduction.bit(d) != 0 }
                guard spots.count >= 2 else { continue }
                let boxes = Set(spots.map { g.boxOf($0) })
                guard boxes.count == 1, let b = boxes.first, b < g.boxes.count else { continue }
                let victims = g.boxes[b].filter {
                    !line.cells.contains($0) && fixed[$0] == 0 && masks[$0] & Deduction.bit(d) != 0
                }
                guard !victims.isEmpty else { continue }
                let name = Loc.format("hint.unit.box", b + 1)
                let reason = Loc.format("hint.reason.boxLine", line.name, d, name)
                return Elimination(strategy: .boxLine,
                                   removals: victims.map { (cell: $0, mask: Deduction.bit(d)) },
                                   support: Set(spots + victims), reason: reason)
            }
        }
        return nil
    }

    // MARK: helpers

    private func singleSum(_ cage: Int) -> Int? {
        guard let set = sums[cage], set.count == 1 else { return nil }
        return set.first
    }

    // Digit sets that can still fill a cage under the current candidates.
    private func assignableCombos(cage: Int) -> [[Int]] {
        guard let cells = g.cageCells[cage], let allowed = sums[cage] else { return [] }
        return Deduction.allCombos(size: cells.count, maxDigit: g.n)
            .filter { allowed.contains($0.reduce(0, +)) }
            .filter { Deduction.matching(cells: cells, digits: $0, masks: masks, pin: nil) }
    }

    static func fullMask(_ n: Int) -> UInt16 { n >= 16 ? UInt16.max : UInt16((1 << n) - 1) }
    static func bit(_ d: Int) -> UInt16 { UInt16(1) << UInt16(d - 1) }
    static func digit(_ mask: UInt16) -> Int { mask.trailingZeroBitCount + 1 }

    static func digitsText(_ mask: UInt16) -> String {
        (1...9).filter { mask & bit($0) != 0 }.map(String.init).joined(separator: ", ")
    }
    static func comboText(_ combo: [Int]) -> String { combo.map(String.init).joined(separator: "+") }

    static func allCombos(size: Int, maxDigit: Int) -> [[Int]] {
        guard size > 0, size <= maxDigit else { return [] }
        var result: [[Int]] = []
        var picked: [Int] = []
        func recurse(_ start: Int) {
            if picked.count == size { result.append(picked); return }
            guard start <= maxDigit else { return }
            for d in start...maxDigit {
                picked.append(d)
                recurse(d + 1)
                picked.removeLast()
            }
        }
        recurse(1)
        return result
    }

    // Per-cell union of the digits that survive every still-assignable combo.
    static func cageUnions(cells: [Int], masks: [UInt16], allowed: Set<Int>, n: Int) -> [UInt16] {
        var unions = [UInt16](repeating: 0, count: cells.count)
        let combos = allCombos(size: cells.count, maxDigit: n).filter { allowed.contains($0.reduce(0, +)) }
        // Pathological cages are skipped rather than stalling the hint.
        guard combos.count <= 240 else { return unions }
        for combo in combos {
            guard matching(cells: cells, digits: combo, masks: masks, pin: nil) else { continue }
            for k in cells.indices {
                for d in combo where masks[cells[k]] & bit(d) != 0 && unions[k] & bit(d) == 0 {
                    if matching(cells: cells, digits: combo, masks: masks, pin: (k, d)) {
                        unions[k] |= bit(d)
                    }
                }
            }
        }
        return unions
    }

    // Bipartite matching: can `digits` be spread one-per-cell over `cells`?
    static func matching(cells: [Int], digits: [Int], masks: [UInt16], pin: (Int, Int)?) -> Bool {
        var assigned = [Int?](repeating: nil, count: 10)
        if let pin { assigned[pin.1] = pin.0 }
        func augment(_ k: Int, _ seen: inout Set<Int>) -> Bool {
            for d in digits where masks[cells[k]] & bit(d) != 0 {
                if seen.contains(d) { continue }
                seen.insert(d)
                if let other = assigned[d] {
                    if let pin, other == pin.0 { continue }
                    if augment(other, &seen) { assigned[d] = k; return true }
                } else {
                    assigned[d] = k
                    return true
                }
            }
            return false
        }
        for k in cells.indices {
            if let pin, pin.0 == k { continue }
            var seen = Set<Int>()
            if !augment(k, &seen) { return false }
        }
        return true
    }
}
