import SwiftUI

struct SudokuBoard: View {
    let puzzle: Puzzle
    let progress: Progress
    let selected: Set<Int>
    let select: (Int, Bool) -> Void
    @State private var dragging = false
    @State private var lastCell: Int? = nil

    private let line = Color(red: 0.27, green: 0.29, blue: 0.31)
    private let cageLine = Color(red: 0.45, green: 0.48, blue: 0.50)
    private func cell(at point: CGPoint, side: CGFloat) -> Int? {
        guard side > 0, point.x >= 0, point.y >= 0, point.x < side, point.y < side else { return nil }
        let step = side / CGFloat(puzzle.size)
        return Int(point.y / step) * puzzle.size + Int(point.x / step)
    }
    var body: some View {
        GeometryReader { geo in
            Canvas { ctx, size in
                draw(ctx, side: min(size.width, size.height))
            }
            .background(Color.white)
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
        .accessibilityLabel("Sudoku board. Select cells to enter numbers.")
    }
    private func draw(_ ctx: GraphicsContext, side: CGFloat) {
        let n = puzzle.size
        guard n > 0 else { return }
        let w = side / CGFloat(n)
        let sums = puzzle.sums
        var first: [Int: Int] = [:]
        if puzzle.kind != 0 {
            for i in 0..<puzzle.count where first[puzzle.cage(i)] == nil { first[puzzle.cage(i)] = i }
        }
        func rect(_ i: Int) -> CGRect {
            CGRect(x: CGFloat(i % n)*w, y: CGFloat(i / n)*w, width: w, height: w)
        }
        func label(_ text: String, _ point: CGPoint, _ size: CGFloat, _ color: Color, _ weight: Font.Weight = .regular) {
            ctx.draw(Text(text).font(.system(size: size, weight: weight)).foregroundColor(color), at: point)
        }
        func segment(_ a: CGPoint, _ b: CGPoint, color: Color, width: CGFloat, dash: [CGFloat] = []) {
            var path = Path()
            path.move(to: a); path.addLine(to: b)
            ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, dash: dash))
        }
        func value(_ i: Int) -> Int {
            let given = puzzle.given(i)
            return given == 0 ? Int(progress.values[i]) : given
        }
        let selectedValue = selected.count == 1 ? value(selected.first!) : 0
        for i in 0..<puzzle.count {
            let r = rect(i)
            if selected.contains(i) {
                ctx.fill(Path(r), with: .color(Color(red: 0.73, green: 0.84, blue: 0.96)))
            } else if selectedValue != 0 && value(i) == selectedValue {
                ctx.fill(Path(r), with: .color(Color(red: 0.89, green: 0.93, blue: 0.98)))
            }
        }
        for k in 0...n {
            let x = CGFloat(k)*w
            let verticalMajor = k % puzzle.boxCols == 0
            let horizontalMajor = k % puzzle.boxRows == 0
            segment(CGPoint(x: x, y: 0), CGPoint(x: x, y: side), color: verticalMajor ? line : .gray.opacity(0.42), width: verticalMajor ? 1.5 : 0.6)
            segment(CGPoint(x: 0, y: x), CGPoint(x: side, y: x), color: horizontalMajor ? line : .gray.opacity(0.42), width: horizontalMajor ? 1.5 : 0.6)
        }
        if puzzle.kind != 0 {
            let inset = w * 0.085
            for i in 0..<puzzle.count {
                let r = rect(i), row = i/n, col = i%n, cage = puzzle.cage(i)
                let l = r.minX + inset, t = r.minY + inset, right = r.maxX - inset, bottom = r.maxY - inset
                if row == 0 || puzzle.cage(i-n) != cage {
                    segment(CGPoint(x: l, y: t), CGPoint(x: right, y: t), color: cageLine, width: 0.9, dash: [3, 2])
                }
                if row == n-1 || puzzle.cage(i+n) != cage {
                    segment(CGPoint(x: l, y: bottom), CGPoint(x: right, y: bottom), color: cageLine, width: 0.9, dash: [3, 2])
                }
                if col == 0 || puzzle.cage(i-1) != cage {
                    segment(CGPoint(x: l, y: t), CGPoint(x: l, y: bottom), color: cageLine, width: 0.9, dash: [3, 2])
                }
                if col == n-1 || puzzle.cage(i+1) != cage {
                    segment(CGPoint(x: right, y: t), CGPoint(x: right, y: bottom), color: cageLine, width: 0.9, dash: [3, 2])
                }
                if first[cage] == i {
                    let title = puzzle.kind == 2 ? "\(cage+1):\(sums[cage] == 0 ? "–" : String(sums[cage]))" : String(sums[cage])
                    if sums[cage] != 0 || puzzle.kind == 2 {
                        label(title, CGPoint(x: r.minX + w*0.30, y: r.minY + w*0.22), w * (puzzle.kind == 2 ? 0.19 : 0.23), line)
                    }
                }
            }
        }
        if puzzle.kind == 2 {
            for relation in puzzle.relations {
                guard let (a, b) = puzzle.relationshipCells(relation) else { continue }
                let ra = rect(a), rb = rect(b)
                let forward = a / n == b / n ? a % n < b % n : a / n < b / n
                let reversed = [">", "=", "<", "≥", "≤"]
                var sign = forward ? relation.symbol : reversed[relation.op]
                if a % n == b % n {
                    switch sign {
                    case "<": sign = "∧"
                    case ">": sign = "∨"
                    case "≤": sign = "≤"
                    case "≥": sign = "≥"
                    default: break
                    }
                }
                let point = CGPoint(x: (ra.midX + rb.midX)/2, y: (ra.midY + rb.midY)/2)
                ctx.fill(Path(ellipseIn: CGRect(x: point.x-w*0.19, y: point.y-w*0.19, width: w*0.38, height: w*0.38)), with: .color(.white))
                label(sign, point, w*0.30, line, .medium)
            }
        }
        for i in 0..<puzzle.count {
            let r = rect(i), v = value(i)
            if v != 0 {
                label(String(v), CGPoint(x: r.midX, y: r.midY + w*0.08), w*0.54,
                      puzzle.given(i) != 0 ? line : Color(red: 0.12, green: 0.34, blue: 0.55),
                      puzzle.given(i) != 0 ? .semibold : .regular)
            } else {
                let mask = progress.notes[i]
                for d in 1...n where mask & UInt16(1 << (d-1)) != 0 {
                    let x = r.minX + w * (CGFloat((d-1)%3) + 0.5)/3
                    let y = r.minY + w * (CGFloat((d-1)/3) + 0.65)/3
                    label(String(d), CGPoint(x: x, y: y), w*0.20, cageLine)
                }
            }
        }
    }
}
