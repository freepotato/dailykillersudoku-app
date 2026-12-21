import SwiftUI

@MainActor
final class Library: ObservableObject {
    @Published var current: Puzzle?
    @Published var progress = Progress(count: 0)
    @Published var rows: [PuzzleRow] = []
    @Published var search = ""
    @Published var settings = false
    @Published var settingsOnLeft = UserDefaults.standard.bool(forKey: "settingsOnLeft") {
        didSet { UserDefaults.standard.set(settingsOnLeft, forKey: "settingsOnLeft") }
    }
    @Published var syncing = false
    @Published var status = "Waiting to sync"
    @Published var error: String?
    @Published var loading = false
    @Published var total = 0
    @Published var notesMode = false
    @Published var selected: Set<Int> = []
    @Published var message: String?
    private var store: Store?
    private let site = Website()
    private var undoStack: [Progress] = []
    private var offset = 0
    private var initialized = false
    private var syncGeneration = UUID()

    func start() {
        guard !initialized else { return }
        initialized = true
        do {
            store = try Store()
            if let id = try store?.lastModified(), let p = try store?.puzzle(id) {
                try display(p)
            }
            refreshRows()
        } catch { self.error = "Local storage: " + error.localizedDescription }
    }
    func refreshRows() {
        do {
            rows = try store?.rows(search: search, offset: 0) ?? []
            offset = rows.count
            total = try store?.count() ?? 0
        } catch { self.error = "Local storage: " + error.localizedDescription }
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
        selected = []; undoStack = []; notesMode = false
    }
    func open(_ id: Int) async {
        guard !loading, let store, id > 0 else { return }
        loading = true
        defer { loading = false }
        do {
            if let p = try store.puzzle(id) { try display(p); return }
            let p = try await site.fetch(id)
            try store.put(p); try display(p); refreshRows()
        } catch { self.error = error.localizedDescription }
    }
    func home() {
        current = nil; selected = []; refreshRows()
    }
    private func persist() {
        guard let p = current else { return }
        do { try store?.save(progress, id: p.id) }
        catch { self.error = "Could not save progress: " + error.localizedDescription }
    }
    func select(_ i: Int, extending: Bool) {
        if extending { selected.insert(i) } else { selected = [i] }
    }
    func enter(_ digit: Int) {
        guard let p = current, !progress.completed, (0...p.size).contains(digit) else { return }
        let editable = selected.filter { p.given($0) == 0 }
        guard !editable.isEmpty else { return }
        undoStack.append(progress)
        if undoStack.count > 200 { undoStack.removeFirst() }
        for i in editable {
            if notesMode && digit > 0 {
                progress.values[i] = 0
                progress.notes[i] ^= UInt16(1 << (digit-1))
            } else {
                progress.values[i] = UInt8(digit); progress.notes[i] = 0
            }
        }
        updateCompletion()
        persist()
    }
    private func updateCompletion() {
        guard let p = current else { return }
        progress.completed = (0..<p.count).allSatisfy { i in
            (p.given(i) == 0 ? Int(progress.values[i]) : p.given(i)) == p.answer(i)
        }
        if progress.completed { message = "Puzzle solved!" }
    }
    func undo() {
        guard let previous = undoStack.popLast() else { return }
        progress = previous; persist()
    }
    func reset() {
        guard let p = current else { return }
        undoStack.append(progress)
        progress = Progress(count: p.count); persist()
    }
    func check() {
        guard let p = current else { return }
        let wrong = (0..<p.count).filter { progress.values[$0] != 0 && Int(progress.values[$0]) != p.answer($0) }.count
        message = wrong == 0 ? "All entered values are correct." : "\(wrong) incorrect value(s)."
    }
    func hint() {
        guard let p = current, !progress.completed else { return }
        let candidates = selected.sorted() + Array(0..<p.count)
        guard let i = candidates.first(where: { p.given($0) == 0 && Int(progress.values[$0]) != p.answer($0) }) else { return }
        undoStack.append(progress); progress.values[i] = UInt8(p.answer(i)); progress.notes[i] = 0
        selected = [i]; updateCompletion(); persist()
    }

    // One request at a time. Cursor advances only after a successful save or an HTTP 404.
    func sync() async {
        guard let store else { return }
        let generation = UUID()
        syncGeneration = generation
        syncing = true
        defer { if syncGeneration == generation { syncing = false } }
        while !Task.isCancelled && syncGeneration == generation {
            do {
                let latest = try await site.latest()
                if try store.puzzle(latest) == nil {
                    try store.put(try await site.fetch(latest))
                    refreshRows()
                }
                var cursor = max(1, UserDefaults.standard.integer(forKey: "syncCursor"))
                while cursor <= latest && !Task.isCancelled && syncGeneration == generation {
                    status = "Syncing \(cursor) / \(latest)"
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
                status = "Up to date · \(total) stored"
                try await Task.sleep(nanoseconds: 300_000_000_000)
            } catch {
                if Task.isCancelled { break }
                status = "Sync paused: " + error.localizedDescription
                refreshRows()
                try? await Task.sleep(nanoseconds: 30_000_000_000)
            }
        }
    }
    func retry() {
        // Restart the foreground sync task through the view's task identity.
        retryID += 1
    }
    @Published var retryID = 0
}
