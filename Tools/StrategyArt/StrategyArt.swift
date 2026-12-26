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

// The solver core (Cage, Finding, KillerSolver) lives in
// DailyKiller/PuzzleSolver.swift so the app and this generator share one ladder.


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
