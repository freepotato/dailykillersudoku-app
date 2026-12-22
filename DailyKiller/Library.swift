import SwiftUI

@MainActor
final class Library: ObservableObject {
    enum DownloadState {
        case idle
        case running(Int, Int)
        case paused(String)
        case done
    }

    @Published var current: Puzzle?
    @Published var progress = Progress(count: 0)
    @Published var rows: [PuzzleRow] = []
    @Published var search = ""
    @Published var settings = false
    @Published var settingsOnLeft = UserDefaults.standard.bool(forKey: "settingsOnLeft") {
        didSet { UserDefaults.standard.set(settingsOnLeft, forKey: "settingsOnLeft") }
    }
    @Published var appearance = UserDefaults.standard.string(forKey: "appearance") ?? "system" {
        didSet { UserDefaults.standard.set(appearance, forKey: "appearance") }
    }
    @Published var language = UserDefaults.standard.string(forKey: "language") ?? Loc.system {
        didSet { UserDefaults.standard.set(language, forKey: "language") }
    }
    @Published var downloading = false
    @Published var state = DownloadState.idle
    @Published var error: String?
    @Published var loading = false
    @Published var total = 0
    @Published var selected: Set<Int> = []
    @Published var message: String?
    // Automatic pencil mode: after the first digit entered into an unchanged
    // selection, further digits toggle pencil marks instead of replacing it.
    private var draft = false
    @Published var elapsedSeconds = 0
    @Published var timerPaused = false
    private var store: Store?
    private let site = Website()
    private var undoStack: [Progress] = []
    private var offset = 0
    private var initialized = false
    private var downloadTask: Task<Void, Never>?
    private var timerTask: Task<Void, Never>?

    // Cages covered by the current selection, in selection order, used by the
    // combinations panel. One cell, part of a cage, or several cages all work.
    var focusedCages: [(index: Int, sum: Int, size: Int, combinations: [[Int]])] {
        guard let p = current, p.kind != 0, !selected.isEmpty else { return [] }
        var seen = Set<Int>()
        var cages: [Int] = []
        for cell in selected.sorted() where cell >= 0 && cell < p.count {
            let cage = p.cage(cell)
            if seen.insert(cage).inserted { cages.append(cage) }
        }
        return cages.map { cage in
            let size = (0..<p.count).filter { p.cage($0) == cage }.count
            let combos = Combinations.generate(sum: p.sums[cage], size: size, maxDigit: p.size)
            return (cage, p.sums[cage], size, combos)
        }
    }

    var timeText: String {
        let h = elapsedSeconds / 3600, m = (elapsedSeconds % 3600) / 60, s = elapsedSeconds % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }

    var preferredScheme: ColorScheme? {
        switch appearance {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    var status: String {
        switch state {
        case .idle: return Loc.string("Download not started")
        case .running(let cursor, let latest): return Loc.format("Downloading %ld / %ld", cursor, latest)
        case .paused(let reason): return Loc.format("Download paused: %@", reason)
        case .done: return Loc.format("Up to date · %ld stored", total)
        }
    }

    func start() {
        guard !initialized else { return }
        initialized = true
        do {
            store = try Store()
            refreshRows()
        } catch { self.error = Loc.format("Local storage: %@", error.localizedDescription) }
    }

    // MARK: timer
    func startTimer() {
        timerTask?.cancel()
        timerPaused = false
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled else { return }
                if !self.timerPaused, !(self.progress.completed) { self.elapsedSeconds += 1 }
            }
        }
    }
    func stopTimer() {
        if let id = current?.id { UserDefaults.standard.set(elapsedSeconds, forKey: "elapsed.\(id)") }
        timerTask?.cancel()
        timerTask = nil
        timerPaused = false
    }
    func togglePause() {
        guard !progress.completed else { return }
        timerPaused.toggle()
    }
    func refreshRows() {
        do {
            rows = try store?.rows(search: search, offset: 0) ?? []
            offset = rows.count
            total = try store?.count() ?? 0
        } catch { self.error = Loc.format("Local storage: %@", error.localizedDescription) }
    }
    func more() {
        do {
            let next = try store?.rows(search: search, offset: offset) ?? []
            rows.append(contentsOf: next); offset += next.count
        } catch { self.error = error.localizedDescription }
    }
    private func display(_ p: Puzzle) throws {
        guard let store else { return }
        progress = try store.progress(p.id, count: p.count)
        current = p
        selected = []; undoStack = []; draft = false
        elapsedSeconds = max(0, UserDefaults.standard.integer(forKey: "elapsed.\(p.id)"))
        timerPaused = false
    }
    // Opening a puzzle that is not stored yet downloads just that puzzle.
    func open(_ id: Int) async {
        guard !loading, let store, id > 0 else { return }
        loading = true
        defer { loading = false }
        do {
            if let p = try store.puzzle(id) {
                try display(p)
            } else {
                let p = try await site.fetch(id)
                try store.put(p); try display(p); refreshRows()
            }
            startTimer()
        } catch { self.error = error.localizedDescription }
    }
    func home() {
        stopTimer()
        current = nil; selected = []; refreshRows()
    }
    private func persist() {
        guard let p = current else { return }
        do { try store?.save(progress, id: p.id) }
        catch { self.error = Loc.format("Could not save progress: %@", error.localizedDescription) }
    }
    func select(_ i: Int, extending: Bool) {
        let next = extending ? selected.union([i]) : [i]
        // Moving the focus (or changing the multi-selection) leaves auto-draft.
        if next != selected { draft = false }
        selected = next
    }
    // Digit entry is automatic: the first digit on a fresh selection sets
    // values; consecutive digits without changing the selection become pencil
    // marks (the first value is demoted into the notes as well).
    func enter(_ digit: Int) {
        guard let p = current, !progress.completed, !timerPaused, (1...p.size).contains(digit) else { return }
        let editable = selected.filter { p.given($0) == 0 }
        guard !editable.isEmpty else { return }
        undoStack.append(progress)
        if undoStack.count > 200 { undoStack.removeFirst() }
        let bit = UInt16(1) << UInt16(digit - 1)
        if draft {
            for i in editable {
                if progress.values[i] != 0 {
                    progress.notes[i] |= UInt16(1) << UInt16(progress.values[i] - 1)
                    progress.values[i] = 0
                }
                progress.notes[i] ^= bit
            }
        } else {
            for i in editable {
                progress.values[i] = UInt8(digit)
                progress.notes[i] = 0
            }
            draft = true
        }
        updateCompletion()
        persist()
    }
    // Clear every selected editable cell (value and pencil marks).
    func clearSelected() {
        guard let p = current, !progress.completed, !timerPaused else { return }
        let editable = selected.filter { p.given($0) == 0 }
        guard editable.contains(where: { progress.values[$0] != 0 || progress.notes[$0] != 0 }) else { return }
        undoStack.append(progress)
        if undoStack.count > 200 { undoStack.removeFirst() }
        for i in editable {
            progress.values[i] = 0
            progress.notes[i] = 0
        }
        draft = false
        persist()
    }
    private func updateCompletion() {
        guard let p = current else { return }
        progress.completed = (0..<p.count).allSatisfy { i in
            (p.given(i) == 0 ? Int(progress.values[i]) : p.given(i)) == p.answer(i)
        }
        if progress.completed {
            message = Loc.string("Puzzle solved!")
            timerPaused = false
            UserDefaults.standard.set(elapsedSeconds, forKey: "elapsed.\(p.id)")
        }
    }
    func undo() {
        guard let previous = undoStack.popLast() else { return }
        progress = previous; draft = false; persist()
    }
    func reset() {
        guard let p = current else { return }
        undoStack.append(progress)
        progress = Progress(count: p.count)
        elapsedSeconds = 0
        UserDefaults.standard.set(0, forKey: "elapsed.\(p.id)")
        timerPaused = false
        draft = false
        persist()
    }
    func check() {
        guard let p = current else { return }
        let wrong = (0..<p.count).filter { progress.values[$0] != 0 && Int(progress.values[$0]) != p.answer($0) }.count
        message = wrong == 0
            ? Loc.string("All entered values are correct.")
            : Loc.format("%ld incorrect value(s).", wrong)
    }
    func hint() {
        guard let p = current, !progress.completed else { return }
        let candidates = selected.sorted() + Array(0..<p.count)
        guard let i = candidates.first(where: { p.given($0) == 0 && Int(progress.values[$0]) != p.answer($0) }) else { return }
        undoStack.append(progress); progress.values[i] = UInt8(p.answer(i)); progress.notes[i] = 0
        selected = [i]; draft = false; updateCompletion(); persist()
    }

    // Downloads only run when the user asks for them from Settings.
    func startDownload() {
        guard !downloading else { return }
        downloading = true
        downloadTask = Task { [weak self] in await self?.download() }
    }
    func stopDownload() {
        downloadTask?.cancel()
        downloadTask = nil
        downloading = false
        state = .idle
    }
    // One request at a time. Cursor advances only after a successful save or an HTTP 404.
    private func download() async {
        guard let store else { downloading = false; return }
        defer { downloading = false; downloadTask = nil }
        do {
            let latest = try await site.latest()
            if try store.puzzle(latest) == nil {
                try store.put(try await site.fetch(latest))
                refreshRows()
            }
            var cursor = max(1, UserDefaults.standard.integer(forKey: "syncCursor"))
            while cursor <= latest && !Task.isCancelled {
                state = .running(cursor, latest)
                if try store.puzzle(cursor) == nil {
                    do {
                        let puzzle = try await site.fetch(cursor)
                        try store.put(puzzle)
                    } catch Website.Failure.missing {
                        // A missing ID is a gap in the published catalog.
                    }
                    try await Task.sleep(nanoseconds: 800_000_000)
                }
                cursor += 1
                UserDefaults.standard.set(cursor, forKey: "syncCursor")
                if cursor % 25 == 0 { refreshRows() }
            }
            refreshRows()
            state = Task.isCancelled ? .idle : .done
        } catch {
            state = Task.isCancelled ? .idle : .paused(error.localizedDescription)
        }
    }
}
