import SwiftUI
import UIKit

// Procedural rough-paper grain. Speckle tiles are cached and drawn on top of a
// warm base color so the board and the app share the same paper feel.
enum Paper {
    // NSCache is thread-safe and purges under memory pressure, unlike a plain
    // Swift dictionary which is unsafe if Canvas rendering touches it off the
    // main actor.
    private static let cache = NSCache<NSString, UIImage>()

    static func grain(dark: Bool) -> UIImage {
        let key = dark ? "dark" : "light"
        if let image = cache.object(forKey: key as NSString) { return image }
        let side = 160
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { renderer in
            let cg = renderer.cgContext
            cg.clear(CGRect(x: 0, y: 0, width: side, height: side))
            let count = dark ? 2600 : 3400
            for _ in 0..<count {
                let x = Int.random(in: 0..<side)
                let y = Int.random(in: 0..<side)
                if dark {
                    UIColor(white: CGFloat.random(in: 0.65...1), alpha: CGFloat.random(in: 0.02...0.07)).setFill()
                } else {
                    UIColor(white: CGFloat.random(in: 0...0.35), alpha: CGFloat.random(in: 0.015...0.055)).setFill()
                }
                cg.fill(CGRect(x: x, y: y, width: 1, height: 1))
            }
            // A few longer fibers break the uniform dot pattern.
            for _ in 0..<26 {
                let x = CGFloat.random(in: 0..<CGFloat(side))
                let y = CGFloat.random(in: 0..<CGFloat(side))
                let len = CGFloat.random(in: 3...14)
                let path = UIBezierPath()
                path.move(to: CGPoint(x: x, y: y))
                path.addLine(to: CGPoint(x: x + len, y: y + CGFloat.random(in: -1...1)))
                (dark ? UIColor(white: 1, alpha: 0.05) : UIColor(white: 0.2, alpha: 0.04)).setStroke()
                path.lineWidth = 0.6
                path.stroke()
            }
        }
        cache.setObject(image, forKey: key as NSString)
        return image
    }
}

// Light and dark palettes. The app follows the system setting unless the user picks a theme.
struct Palette {
    let dark: Bool
    let ink: Color
    let paper: Color
    let boardPaper: Color
    let surface: Color
    let accent: Color
    let valueInk: Color
    let sumInk: Color
    let selection: Color
    let match: Color
    let errorFill: Color
    let errorInk: Color
    let grid: Color
    let cage: Color
    let draft: Color
    let comboTint: Color
    let comboInk: Color
    let hintFill: Color
    let hintStroke: Color

    static func of(_ scheme: ColorScheme) -> Palette {
        scheme == .dark ? .dark : .light
    }

    // Opaque result of painting a translucent cell overlay (selection / error /
    // match) over the board paper. The sum-label masking patch must fill with
    // this single opaque color: filling paper then a translucent overlay leaves
    // an antialiased dark seam along the patch's fractional edges.
    func cellOverlayColor(_ overlay: Color) -> Color {
        let base = UIColor(boardPaper)
        let top = UIColor(overlay)
        var br: CGFloat = 0, bg: CGFloat = 0, bb: CGFloat = 0, ba: CGFloat = 0
        var tr: CGFloat = 0, tg: CGFloat = 0, tb: CGFloat = 0, ta: CGFloat = 0
        base.getRed(&br, green: &bg, blue: &bb, alpha: &ba)
        top.getRed(&tr, green: &tg, blue: &tb, alpha: &ta)
        let a = ta
        return Color(red: Double(tr * a + br * (1 - a)),
                     green: Double(tg * a + bg * (1 - a)),
                     blue: Double(tb * a + bb * (1 - a)))
    }

    static let light = Palette(
        dark: false,
        ink: Color(red: 0.10, green: 0.10, blue: 0.12),
        paper: Color(red: 0.937, green: 0.925, blue: 0.894),
        boardPaper: Color(red: 0.992, green: 0.988, blue: 0.976),
        surface: .white,
        accent: Color(red: 0.212, green: 0.212, blue: 0.525),
        valueInk: Color(red: 0.212, green: 0.212, blue: 0.525),
        sumInk: .black,
        selection: Color(red: 0.831, green: 0.416, blue: 0.831).opacity(0.72),
        match: Color(red: 0.941, green: 0.471, blue: 0.941).opacity(0.16),
        errorFill: Color(red: 0.90, green: 0.20, blue: 0.20).opacity(0.18),
        errorInk: Color(red: 0.82, green: 0.16, blue: 0.16),
        grid: Color(white: 0.05),
        cage: Color(white: 0.08),
        draft: Color(red: 0.212, green: 0.212, blue: 0.525),
        comboTint: Color(red: 0.212, green: 0.212, blue: 0.525).opacity(0.10),
        comboInk: Color(red: 0.212, green: 0.212, blue: 0.525),
        hintFill: Color(red: 0.96, green: 0.72, blue: 0.16).opacity(0.26),
        hintStroke: Color(red: 0.80, green: 0.50, blue: 0.02)
    )

    static let dark = Palette(
        dark: true,
        ink: Color(red: 0.93, green: 0.94, blue: 0.96),
        paper: Color(red: 0.078, green: 0.086, blue: 0.106),
        boardPaper: Color(red: 0.129, green: 0.149, blue: 0.196),
        surface: Color(red: 0.16, green: 0.18, blue: 0.23),
        accent: Color(red: 0.78, green: 0.80, blue: 1.0),
        valueInk: Color(red: 0.933, green: 0.933, blue: 1.0),
        sumInk: .white,
        selection: Color(red: 0.627, green: 0.0, blue: 0.627).opacity(0.85),
        match: Color(red: 0.627, green: 0.0, blue: 0.627).opacity(0.28),
        errorFill: Color(red: 1.0, green: 0.28, blue: 0.28).opacity(0.30),
        errorInk: Color(red: 1.0, green: 0.48, blue: 0.48),
        grid: Color(white: 0.87),
        cage: Color(white: 0.93),
        draft: Color(red: 0.933, green: 0.933, blue: 1.0),
        comboTint: Color.white.opacity(0.12),
        comboInk: Color(red: 0.933, green: 0.933, blue: 1.0),
        hintFill: Color(red: 1.0, green: 0.80, blue: 0.30).opacity(0.24),
        hintStroke: Color(red: 1.0, green: 0.82, blue: 0.42)
    )
}

// Edge keys identify one straight side of a cage. `sign` is the inset
// direction: +1 moves a top/left edge inward, -1 moves a bottom/right edge.
private struct HKey: Hashable { let y: Int; let sign: Int }
private struct VKey: Hashable { let x: Int; let sign: Int }

// Pure cage topology (independent of cell size, theme and selection) is built
// once per puzzle and reused across every Canvas redraw and every home card.
// Label metrics are measured once at a reference cell width of 1pt and scaled
// linearly, since all label fonts are fixed fractions of the cell width.
private final class BoardRenderCache {
    let first: [Int: Int]
    let sizeByCage: [Int: Int]
    let hEdges: [Int: [HKey: [Range<Int>]]]
    let vEdges: [Int: [VKey: [Range<Int>]]]
    private let lock = NSLock()
    private var labelUnitSize: [Int: CGSize] = [:]

    init(puzzle: Puzzle) {
        let n = puzzle.size
        var first: [Int: Int] = [:]
        var sizeByCage: [Int: Int] = [:]
        for i in 0..<puzzle.count {
            let cage = puzzle.cage(i)
            if first[cage] == nil { first[cage] = i }
            sizeByCage[cage, default: 0] += 1
        }
        var hRaw: [Int: [HKey: [Range<Int>]]] = [:]
        var vRaw: [Int: [VKey: [Range<Int>]]] = [:]
        if puzzle.kind != 0 {
            for i in 0..<puzzle.count {
                let row = i / n, col = i % n, cage = puzzle.cage(i)
                if row == 0 || puzzle.cage(i - n) != cage {
                    hRaw[cage, default: [:]][HKey(y: row, sign: 1), default: []].append(col..<col + 1)
                }
                if row == n - 1 || puzzle.cage(i + n) != cage {
                    hRaw[cage, default: [:]][HKey(y: row + 1, sign: -1), default: []].append(col..<col + 1)
                }
                if col == 0 || puzzle.cage(i - 1) != cage {
                    vRaw[cage, default: [:]][VKey(x: col, sign: 1), default: []].append(row..<row + 1)
                }
                if col == n - 1 || puzzle.cage(i + 1) != cage {
                    vRaw[cage, default: [:]][VKey(x: col + 1, sign: -1), default: []].append(row..<row + 1)
                }
            }
        }
        func merge(_ intervals: [Range<Int>]) -> [Range<Int>] {
            let sorted = intervals.sorted { $0.lowerBound < $1.lowerBound }
            var merged: [Range<Int>] = []
            for range in sorted {
                if let last = merged.last, range.lowerBound <= last.upperBound {
                    merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
                } else {
                    merged.append(range)
                }
            }
            return merged
        }
        var hEdges: [Int: [HKey: [Range<Int>]]] = [:]
        for (cage, keys) in hRaw {
            hEdges[cage] = keys.mapValues(merge)
        }
        var vEdges: [Int: [VKey: [Range<Int>]]] = [:]
        for (cage, keys) in vRaw {
            vEdges[cage] = keys.mapValues(merge)
        }
        self.first = first
        self.sizeByCage = sizeByCage
        self.hEdges = hEdges
        self.vEdges = vEdges
    }

    func labelSize(_ cage: Int, title: String, fontFactor: CGFloat, cellWidth: CGFloat, ctx: GraphicsContext) -> CGSize {
        lock.lock()
        if let unit = labelUnitSize[cage] {
            lock.unlock()
            return CGSize(width: unit.width * cellWidth, height: unit.height * cellWidth)
        }
        lock.unlock()
        // Measure at 100pt for stable CoreText metrics, then normalize to 1pt.
        let text = Text(title).font(.system(size: 100 * fontFactor, weight: .regular))
        let measured = ctx.resolve(text).measure(in: CGSize(width: 300, height: 200))
        let unit = CGSize(width: measured.width / 100, height: measured.height / 100)
        lock.lock()
        labelUnitSize[cage] = unit
        lock.unlock()
        return CGSize(width: unit.width * cellWidth, height: unit.height * cellWidth)
    }
}

// Pure board painting shared by the interactive board and offscreen thumbnail
// snapshots. Keeping one implementation guarantees cached Recent previews look
// identical to the puzzle screen.
struct BoardCanvas: View {
    let puzzle: Puzzle
    let progress: Progress
    let selected: Set<Int>
    var wrongCells: Set<Int> = []
    // Cells the current hint reasons about, and the cell it fills.
    var hintCells: Set<Int> = []
    var hintTarget: Int? = nil
    let palette: Palette

    private static let renderCache = NSCache<NSString, BoardRenderCache>()

    private func renderCache() -> BoardRenderCache {
        let key = "\(puzzle.id)|\(puzzle.kind)|\(puzzle.board.count)|\(puzzle.board.hashValue)" as NSString
        if let cached = Self.renderCache.object(forKey: key) { return cached }
        let created = BoardRenderCache(puzzle: puzzle)
        Self.renderCache.setObject(created, forKey: key)
        return created
    }

    var body: some View {
        Canvas { ctx, size in
            draw(ctx, side: min(size.width, size.height))
        }
    }

    fileprivate func draw(_ ctx: GraphicsContext, side: CGFloat) {
        let n = puzzle.size
        guard n > 0, side > 0 else { return }
        let w = side / CGFloat(n)
        let sums = puzzle.sums

        func cellRect(_ i: Int) -> CGRect {
            CGRect(x: CGFloat(i % n) * w, y: CGFloat(i / n) * w, width: w, height: w)
        }
        func value(_ i: Int) -> Int {
            let given = puzzle.given(i)
            return given == 0 ? Int(progress.values[i]) : given
        }
        func drawText(_ text: Text, at point: CGPoint, anchor: UnitPoint = .center) {
            ctx.draw(text, at: point, anchor: anchor)
        }

        // MARK: Paper
        let boardRect = CGRect(x: 0, y: 0, width: side, height: side)
        ctx.fill(Path(boardRect), with: .color(palette.boardPaper))
        let grain = Paper.grain(dark: palette.dark)
        let grainImage = Image(uiImage: grain)
        let tile = grain.size.width
        var gy: CGFloat = 0
        while gy < side {
            var gx: CGFloat = 0
            while gx < side {
                ctx.draw(grainImage, at: CGPoint(x: gx + tile / 2, y: gy + tile / 2))
                gx += tile
            }
            gy += tile
        }

        // MARK: Selection fills (under the grid)
        let selectedValue = selected.count == 1 ? value(selected.first!) : 0
        for i in 0..<puzzle.count {
            let r = cellRect(i)
            if selected.contains(i) {
                ctx.fill(Path(r), with: .color(palette.selection))
            } else if wrongCells.contains(i) {
                ctx.fill(Path(r), with: .color(palette.errorFill))
            } else if selectedValue != 0 && value(i) == selectedValue {
                ctx.fill(Path(r), with: .color(palette.match))
            } else if hintCells.contains(i) {
                ctx.fill(Path(r), with: .color(palette.hintFill))
            }
        }

        // A cage sum's masking patch sits on its cage's first cell. Return the
        // same overlay as that cell's fill so the patch never shows as a
        // foreign square on a selected / flagged / matching cell.
        func labelOverlay(_ i: Int) -> Color? {
            if selected.contains(i) { return palette.selection }
            if wrongCells.contains(i) { return palette.errorFill }
            if selectedValue != 0 && value(i) == selectedValue { return palette.match }
            if hintCells.contains(i) { return palette.hintFill }
            return nil
        }

        // MARK: Grid: thin inner lines, heavier box lines, heaviest outer frame
        let minorW = w * 0.016
        let majorW = w * 0.036
        let outerW = w * 0.062
        func line(_ a: CGPoint, _ b: CGPoint, width: CGFloat) {
            var p = Path()
            p.move(to: a); p.addLine(to: b)
            ctx.stroke(p, with: .color(palette.grid), style: StrokeStyle(lineWidth: width))
        }
        for k in 1..<n {
            let p = CGFloat(k) * w
            if k % puzzle.boxCols == 0 {
                line(CGPoint(x: p, y: 0), CGPoint(x: p, y: side), width: majorW)
            } else {
                line(CGPoint(x: p, y: 0), CGPoint(x: p, y: side), width: minorW)
            }
            if k % puzzle.boxRows == 0 {
                line(CGPoint(x: 0, y: p), CGPoint(x: side, y: p), width: majorW)
            } else {
                line(CGPoint(x: 0, y: p), CGPoint(x: side, y: p), width: minorW)
            }
        }
        ctx.stroke(Path(CGRect(x: outerW / 2, y: outerW / 2, width: side - outerW, height: side - outerW)),
                   with: .color(palette.grid), lineWidth: outerW)

        // MARK: Killer cages — one continuous dashed perimeter per cage
        if puzzle.kind != 0 {
            let margin = w * 5 / 76
            // Cage sides running along the board's outer frame sit a little
            // further in, so their gap to the thick frame matches the inner
            // dashed-to-major-line gap.
            let outerInset = w * 0.115
            let cageW = w * 0.022
            let dash: [CGFloat] = [w * 0.075, w * 0.07]
            let sumSize = w * 0.265
            let render = renderCache()
            let first = render.first

            // Cage label widths are measured once per puzzle and scaled by w.
            var labelSize: [Int: CGSize] = [:]
            var labelText: [Int: Text] = [:]
            for cage in first.keys {
                let title: String
                let font: Font
                let factor: CGFloat
                if puzzle.kind == 2 {
                    title = "\(cage + 1):\(sums[cage] == 0 ? "–" : String(sums[cage]))"
                    factor = 0.175
                    font = .system(size: w * factor, weight: .regular)
                } else {
                    title = String(sums[cage])
                    factor = 0.265
                    font = .system(size: sumSize, weight: .regular)
                }
                labelText[cage] = Text(title).font(font).foregroundColor(palette.sumInk)
                labelSize[cage] = render.labelSize(cage, title: title, fontFactor: factor,
                                                   cellWidth: w, ctx: ctx)
            }

            func dashLine(_ path: (inout Path) -> Void) {
                var p = Path()
                path(&p)
                ctx.stroke(p, with: .color(palette.cage),
                           style: StrokeStyle(lineWidth: cageW, lineCap: .butt, lineJoin: .miter, dash: dash))
            }

            // Dashed perimeters stay continuous; the sum labels mask the lines
            // afterwards with square board-paper patches.
            for cage in first.keys {
                for (key, intervals) in render.hEdges[cage] ?? [:] {
                    for range in intervals {
                        let onOuterEdge = (key.y == 0 && key.sign == 1) || (key.y == n && key.sign == -1)
                        let y = CGFloat(key.y) * w + CGFloat(key.sign) * (onOuterEdge ? outerInset : margin)
                        let x0 = CGFloat(range.lowerBound) * w + (range.lowerBound == 0 ? outerInset : margin)
                        let x1 = CGFloat(range.upperBound) * w - (range.upperBound == n ? outerInset : margin)
                        guard x1 > x0 + cageW else { continue }
                        dashLine { p in p.move(to: CGPoint(x: x0, y: y)); p.addLine(to: CGPoint(x: x1, y: y)) }
                    }
                }
                for (key, intervals) in render.vEdges[cage] ?? [:] {
                    for range in intervals {
                        let onOuterEdge = (key.x == 0 && key.sign == 1) || (key.x == n && key.sign == -1)
                        let x = CGFloat(key.x) * w + CGFloat(key.sign) * (onOuterEdge ? outerInset : margin)
                        let y0 = CGFloat(range.lowerBound) * w + (range.lowerBound == 0 ? outerInset : margin)
                        let y1 = CGFloat(range.upperBound) * w - (range.upperBound == n ? outerInset : margin)
                        guard y1 > y0 + cageW else { continue }
                        dashLine { p in p.move(to: CGPoint(x: x, y: y0)); p.addLine(to: CGPoint(x: x, y: y1)) }
                    }
                }
            }

            // Sum labels on near-square patches painted over the corner dashes.
            for cage in first.keys {
                guard let text = labelText[cage], let firstIndex = first[cage] else { continue }
                let sumRow = firstIndex / n, sumCol = firstIndex % n
                let cellX = CGFloat(sumCol) * w, cellY = CGFloat(sumRow) * w
                let measured = labelSize[cage] ?? CGSize(width: w * 0.3, height: sumSize)

                // Slight up-left nudge from the legacy leading-anchor position.
                var labelX = cellX + margin + w * 0.006
                let labelY = cellY + w * 0.208

                let padL = w * 0.040, padR = w * 0.034
                let padT = w * 0.016, padB = w * 0.016
                let topDashY = cellY + (sumRow == 0 ? outerInset : margin)
                let patchH = measured.height + padT + padB
                var patch = CGRect(x: labelX - padL,
                                   y: min(labelY - measured.height / 2 - padT, topDashY - cageW * 0.6),
                                   width: max(measured.width + padL + padR, patchH),
                                   height: patchH)
                if sumRow == 0 {
                    // Never paint over the thick outer frame.
                    patch.origin.y = max(patch.minY, outerW + w * 0.012)
                }
                if sumCol == 0 {
                    // Keep the patch and its glyphs at a clear distance from the left frame.
                    patch.origin.x = max(patch.minX, outerW + w * 0.014)
                    labelX = patch.minX + padL
                }

                // Mask the corner dash with one opaque fill. For a cell state
                // overlay, use its pre-composited opaque color so the patch
                // blends seamlessly into the owning cell.
                if let overlay = labelOverlay(firstIndex) {
                    ctx.fill(Path(patch), with: .color(palette.cellOverlayColor(overlay)))
                } else {
                    ctx.fill(Path(patch), with: .color(palette.boardPaper))
                }
                ctx.draw(text, at: CGPoint(x: labelX, y: labelY), anchor: .leading)
            }
        }

        // MARK: Greater-than killer relationship signs
        if puzzle.kind == 2 {
            for relation in puzzle.relations {
                guard let (a, b) = puzzle.relationshipCells(relation) else { continue }
                let ra = cellRect(a), rb = cellRect(b)
                let forward = a / n == b / n ? a % n < b % n : a / n < b / n
                let reversed = [">", "=", "<", "≥", "≤"]
                var sign = forward ? relation.symbol : reversed[relation.op]
                if a % n == b % n {
                    switch sign {
                    case "<": sign = "∧"
                    case ">": sign = "∨"
                    default: break
                    }
                }
                let point = CGPoint(x: (ra.midX + rb.midX) / 2, y: (ra.midY + rb.midY) / 2)
                ctx.fill(Path(ellipseIn: CGRect(x: point.x - w * 0.19, y: point.y - w * 0.19,
                                                width: w * 0.38, height: w * 0.38)),
                         with: .color(palette.boardPaper))
                drawText(Text(sign).font(.system(size: w * 0.30, weight: .medium)).foregroundColor(palette.cage),
                         at: point)
            }
        }

        // MARK: Hint outlines (support cells get a hairline, the filled cell a
        // heavier frame so the eye lands on the answer first)
        if !hintCells.isEmpty || hintTarget != nil {
            for i in hintCells.sorted() where i >= 0 && i < puzzle.count {
                let inset = w * 0.055
                let r = cellRect(i).insetBy(dx: inset, dy: inset)
                ctx.stroke(Path(r), with: .color(palette.hintStroke.opacity(0.55)),
                           style: StrokeStyle(lineWidth: w * 0.022, dash: [w * 0.09, w * 0.06]))
            }
            if let target = hintTarget, target >= 0, target < puzzle.count {
                let inset = w * 0.045
                let r = cellRect(target).insetBy(dx: inset, dy: inset)
                ctx.stroke(Path(r), with: .color(palette.hintStroke),
                           style: StrokeStyle(lineWidth: w * 0.05, lineJoin: .miter))
            }
        }

        // MARK: Cell values and pencil marks
        for i in 0..<puzzle.count {
            let r = cellRect(i)
            let v = value(i)
            if v != 0 {
                if puzzle.given(i) != 0 {
                    drawText(Text(String(v)).font(.system(size: w * 0.58, weight: .bold)).foregroundColor(palette.sumInk),
                             at: CGPoint(x: r.midX, y: r.midY + w * 0.02))
                } else {
                    let wrong = wrongCells.contains(i)
                    drawText(Text(String(v)).font(.custom("Delius", size: w * 0.60))
                        .foregroundColor(wrong ? palette.errorInk : palette.valueInk),
                             at: CGPoint(x: r.midX, y: r.midY + w * 0.03))
                }
            } else {
                let mask = progress.notes[i]
                let digits = (1...n).filter { mask & (UInt16(1) << UInt16($0 - 1)) != 0 }
                if !digits.isEmpty {
                    let all = String(digits.map(String.init).joined())
                    let cut = min(5, all.count)
                    let firstLine = String(all.prefix(cut))
                    let secondLine = String(all.dropFirst(cut))
                    let noteSize = w * 0.31
                    let topY = r.minY + w * 0.295
                    let noteFont = Font.custom("Delius", size: noteSize).weight(.bold)
                    drawText(Text(firstLine).font(noteFont).tracking(-w * 0.012).foregroundColor(palette.draft),
                             at: CGPoint(x: r.midX, y: topY), anchor: .top)
                    if !secondLine.isEmpty {
                        drawText(Text(secondLine).font(noteFont).tracking(-w * 0.012).foregroundColor(palette.draft),
                                 at: CGPoint(x: r.midX, y: topY + noteSize * 1.04), anchor: .top)
                    }
                }
            }
        }
    }
}

struct SudokuBoard: View {
    let puzzle: Puzzle
    let progress: Progress
    let selected: Set<Int>
    var wrongCells: Set<Int> = []
    var hintCells: Set<Int> = []
    var hintTarget: Int? = nil
    let palette: Palette
    let select: (Int, Bool) -> Void
    @State private var dragging = false
    @State private var lastCell: Int? = nil

    private func cell(at point: CGPoint, side: CGFloat) -> Int? {
        guard side > 0, point.x >= 0, point.y >= 0, point.x < side, point.y < side else { return nil }
        let step = side / CGFloat(puzzle.size)
        return Int(point.y / step) * puzzle.size + Int(point.x / step)
    }

    var body: some View {
        GeometryReader { geo in
            BoardCanvas(puzzle: puzzle,
                        progress: progress,
                        selected: selected,
                        wrongCells: wrongCells,
                        hintCells: hintCells,
                        hintTarget: hintTarget,
                        palette: palette)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let side = min(geo.size.width, geo.size.height)
                        if let i = cell(at: value.location, side: side), i != lastCell {
                            select(i, dragging)
                            dragging = true
                            lastCell = i
                        }
                    }
                    .onEnded { _ in dragging = false; lastCell = nil })
        }
        .accessibilityLabel(Loc.string("Sudoku board. Select cells to enter numbers."))
    }
}
