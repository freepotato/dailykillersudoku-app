import SwiftUI
import UIKit

// Dedicated observable for the puzzle clock label. Keeping the per-second tick
// out of Library's @Published surface prevents PuzzleScreen and its Canvas
// board from re-rendering every second.
final class PuzzleClock: ObservableObject {
    @Published var seconds = 0

    var text: String {
        let h = seconds / 3600, m = (seconds % 3600) / 60, s = seconds % 60
        return h > 0
            ? String(format: "%d:%02d:%02d", h, m, s)
            : String(format: "%02d:%02d", m, s)
    }
}

// Consistent, lightweight tactile feedback for game controls. Generators are
// reused statically; each call is a no-op when the device has no Taptic Engine.
enum Haptics {
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let soft = UIImpactFeedbackGenerator(style: .soft)
    private static let medium = UIImpactFeedbackGenerator(style: .medium)
    private static let selection = UISelectionFeedbackGenerator()
    private static let notification = UINotificationFeedbackGenerator()

    static func digit() { light.impactOccurred(intensity: 0.8) }
    static func erase() { soft.impactOccurred(intensity: 0.9) }
    static func undo() { soft.impactOccurred(intensity: 0.7) }
    static func hint() { medium.impactOccurred(intensity: 0.8) }
    static func tap() { selection.selectionChanged() }
    static func check(wrong: Bool) {
        notification.notificationOccurred(wrong ? .warning : .success)
    }
    static func solved() { notification.notificationOccurred(.success) }
}

@MainActor
final class Library: ObservableObject {
    enum DownloadState {
        case idle
        case running(Int, Int)
        case paused(String)
        case done
    }

    @Published var current: Puzzle?
    // Set once during start() when the most recently touched puzzle is still
    // unfinished; RootView consumes it to restore that screen on cold launch.
    @Published private(set) var launchResumeID: Int?
    @Published var progress = Progress(count: 0)
    @Published var rows: [PuzzleRow] = []
    @Published var search = ""
    @Published var difficultyFilter: Int?
    @Published var kindFilter: Int?
    @Published var statusFilter: PuzzleStatusFilter?
    var hasActiveFilters: Bool { difficultyFilter != nil || kindFilter != nil || statusFilter != nil }
    var hasLibraryQuery: Bool { !search.trimmingCharacters(in: .whitespaces).isEmpty || hasActiveFilters }
    // Home feed: today's website puzzles and the paginated recent list.
    @Published var today: DayFeed?
    @Published var todayFailed = false
    @Published var todayLoading = false
    @Published var recent: [PuzzleRow] = []
    @Published var recentHasMore = false
    @Published var loadingRecent = false
    // Sheets presented from the home toolbar menu. `settings` used to be a
    // bare Bool; the menu now hosts several destinations behind one button.
    enum HomeSheet: String, Identifiable {
        case statistics, strategies, settings, about
        var id: String { rawValue }
    }
    @Published var sheet: HomeSheet?
    @Published var solveStats = SolveStats(completed: 0, attempted: 0, averageSeconds: [:])
    // Handedness controls both the home toolbar gear and the puzzle dock:
    // right-handed keeps the rail + content on the left and the pad on the
    // right; left-handed swaps those two halves so the rail sits in the middle.
    // Migrates the older "settingsOnLeft" preference on first launch.
    @Published var handedness: String = {
        if let saved = UserDefaults.standard.string(forKey: "handedness") { return saved }
        return UserDefaults.standard.bool(forKey: "settingsOnLeft") ? "left" : "right"
    }() {
        didSet { UserDefaults.standard.set(handedness, forKey: "handedness") }
    }
    var leftHanded: Bool { handedness == "left" }
    @Published var appearance = UserDefaults.standard.string(forKey: "appearance") ?? "system" {
        didSet { UserDefaults.standard.set(appearance, forKey: "appearance") }
    }
    @Published var language = UserDefaults.standard.string(forKey: "language") ?? Loc.system {
        didSet { UserDefaults.standard.set(language, forKey: "language") }
    }
    @Published var downloading = false
    @Published var backgroundSyncing = false
    @Published var state = DownloadState.idle
    @Published var error: String?
    @Published var total = 0
    @Published var selected: Set<Int> = []
    @Published var message: String?
    // Last hint shown on the puzzle screen: the technique card plus the cells
    // it reasons about. Cleared by the next edit or by dismissing the card.
    @Published var hintStep: HintStep?
    @Published var hintCells: Set<Int> = []
    // Per-cage disabled combinations for the active puzzle, matching the
    // website's cage-scoped combination toggles. All combinations start enabled
    // (empty set); tapping one dims it for that cage only, and the state is
    // remembered whenever any cell or all cells of that cage are selected.
    @Published var disabledCombinations: [Int: Set<[Int]>] = [:]
    private func combinationKey(_ id: Int) -> String { "combos.\(id)" }
    // Tick bookkeeping stays private: per-second changes are published through
    // `clock`, so only the toolbar time label re-renders instead of the whole
    // PuzzleScreen (whose Canvas board would otherwise redraw every second).
    private var elapsedSeconds = 0
    let clock = PuzzleClock()
    @Published var timerPaused = false
    private var store: Store?
    private let site = Website()
    private var undoStack: [Progress] = []
    private var offset = 0
    private var initialized = false
    private var downloadTask: Task<Void, Never>?
    private var backgroundSyncCancelled = false
    private var timerTask: Task<Void, Never>?
    // Monotonic token invalidating in-flight open(_:) calls after home() or a
    // newer open, preventing a stale network response from replacing current.
    private var openGeneration = 0
    // Debounces full-table search while the user is typing.
    private var searchTask: Task<Void, Never>?

    // Cages covered by the current selection, in selection order, used by the
    // combinations panel. One cell, part of a cage, or several cages all work.
    var focusedCages: [(index: Int, sum: Int, size: Int, combinations: [[Int]])] {
        guard let p = current, p.kind != 0, !selected.isEmpty else { return [] }
        // Both sums and cage sizes come from the puzzle's thread-safe cache,
        // so switching selection never rescans the board.
        let sums = p.sums
        let sizeByCage = p.cache.cellsByCage(for: p).mapValues(\.count)
        var seen = Set<Int>()
        var cages: [Int] = []
        for cell in selected.sorted() where cell >= 0 && cell < p.count {
            let cage = p.cage(cell)
            if seen.insert(cage).inserted { cages.append(cage) }
        }
        return cages.map { cage in
            let size = sizeByCage[cage] ?? 0
            let sum = sums[cage]
            let combos = Combinations.generate(sum: sum, size: size, maxDigit: p.size)
            return (cage, sum, size, combos)
        }
    }

    // Combined sum for a selection that spans more than one cage: the sums of
    // the cages selected in full, plus the values of any extra selected cells
    // that already hold a big number. Nil when the selection is not a valid sum
    // selection — a partially selected cage, an empty extra cell, or no
    // complete cage at all — in which case the panel shows nothing.
    var focusedCombinedSum: (sum: Int, includesCells: Bool)? {
        guard let p = current, p.kind != 0, !selected.isEmpty else { return nil }
        let sums = p.sums
        let cellsByCage = p.cache.cellsByCage(for: p)
        var selectedByCage: [Int: [Int]] = [:]
        for cell in selected.sorted() where cell >= 0 && cell < p.count {
            selectedByCage[p.cage(cell), default: []].append(cell)
        }
        guard selectedByCage.count > 1 else { return nil }
        var total = 0
        var complete: Set<Int> = []
        for (cage, cells) in selectedByCage {
            let size = cellsByCage[cage]?.count ?? 0
            let sum = sums[cage]
            // A cage with a hidden sum (greater-than puzzles) cannot contribute.
            if size > 0, sum > 0, cells.count == size {
                total += sum
                complete.insert(cage)
            }
        }
        guard !complete.isEmpty else { return nil }
        var includesCells = false
        for cell in selected.sorted() where cell >= 0 && cell < p.count {
            if complete.contains(p.cage(cell)) { continue }
            let value = p.given(cell) != 0 ? p.given(cell) : Int(progress.values[cell])
            guard value != 0 else { return nil }
            total += value
            includesCells = true
        }
        return (total, includesCells)
    }

    func toggleCombination(_ combo: [Int], cage: Int) {
        guard let p = current, p.kind != 0, cage >= 0, cage < p.sums.count else { return }
        var disabled = disabledCombinations[cage] ?? []
        if disabled.contains(combo) { disabled.remove(combo) } else { disabled.insert(combo) }
        disabledCombinations[cage] = disabled
        saveDisabledCombinations(p.id)
        Haptics.tap()
    }

    private func loadDisabledCombinations(_ id: Int) {
        guard let data = UserDefaults.standard.data(forKey: combinationKey(id)),
              let raw = try? JSONDecoder().decode([String: [[Int]]].self, from: data) else {
            disabledCombinations = [:]
            return
        }
        var loaded: [Int: Set<[Int]>] = [:]
        for (key, combos) in raw {
            if let cage = Int(key) { loaded[cage] = Set(combos) }
        }
        disabledCombinations = loaded
    }

    private func saveDisabledCombinations(_ id: Int) {
        var raw: [String: [[Int]]] = [:]
        for (cage, combos) in disabledCombinations {
            raw[String(cage)] = combos.sorted { $0.lexicographicallyPrecedes($1) }
        }
        if let data = try? JSONEncoder().encode(raw) {
            UserDefaults.standard.set(data, forKey: combinationKey(id))
        }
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
        // Paint the cached today feed before any async work so a cold launch on
        // the same UTC day renders instantly without waiting for the network.
        // A feed dated anything but today is ignored here and replaced by
        // refreshTodayIfNeeded()'s live fetch.
        loadCachedToday()
        do {
            let db = try Store()
            store = db
            refreshRows()
            // Honor the README promise: the last-touched unfinished puzzle is
            // restored on cold launch. Require its puzzle row to exist so a
            // dangling progress row cannot push a screen stuck on Loading.
            if let id = try? db.lastModified(),
               (try? db.puzzleExists(id)) == true {
                launchResumeID = id
            }
        } catch { self.error = Loc.format("Local storage: %@", error.localizedDescription) }
    }

    // MARK: timer
    func startTimer() {
        timerTask?.cancel()
        // timerPaused is restored per puzzle in display(_:); do not reset it here.
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled else { return }
                if !self.timerPaused, !(self.progress.completed) {
                    self.elapsedSeconds += 1
                    self.clock.seconds = self.elapsedSeconds
                    // Checkpoint the clock periodically so a jetsam kill or
                    // termination while the screen is open loses at most 5s.
                    if self.elapsedSeconds % 5 == 0 { self.persistElapsed() }
                }
            }
        }
    }
    // The clock lives in SQLite so the statistics screen can average finished
    // times. The legacy UserDefaults key is still written for one release so a
    // downgrade does not throw away running timers.
    func persistElapsed() {
        guard let id = current?.id else { return }
        UserDefaults.standard.set(elapsedSeconds, forKey: "elapsed.\(id)")
        try? store?.setClock(elapsedSeconds, id: id)
    }
    func stopTimer() {
        persistElapsed()
        timerTask?.cancel()
        timerTask = nil
    }
    // Leaving the app (app switch, lock screen) or the puzzle screen (back
    // button, edge swipe, opening another puzzle) pauses the clock even without
    // touching the Pause button. The flag is persisted per puzzle, so returning
    // keeps it paused until explicit Resume.
    func pauseForBackground() {
        guard let id = current?.id, !progress.completed, !timerPaused else { return }
        timerPaused = true
        UserDefaults.standard.set(true, forKey: "paused.\(id)")
        persistElapsed()
    }
    // Pause is persisted per puzzle and survives leaving the screen; only an
    // explicit Resume (or completion/reset) clears the flag.
    func togglePause() {
        guard !progress.completed, let id = current?.id else { return }
        timerPaused.toggle()
        UserDefaults.standard.set(timerPaused, forKey: "paused.\(id)")
        Haptics.tap()
    }
    func refreshRows() {
        do {
            rows = try store?.rows(search: search.trimmingCharacters(in: .whitespaces),
                                   difficulty: difficultyFilter,
                                   kind: kindFilter,
                                   status: statusFilter,
                                   offset: 0) ?? []
            offset = rows.count
            total = try store?.count() ?? 0
        } catch { self.error = Loc.format("Local storage: %@", error.localizedDescription) }
    }
    func more() {
        do {
            let next = try store?.rows(search: search.trimmingCharacters(in: .whitespaces),
                                       difficulty: difficultyFilter,
                                       kind: kindFilter,
                                       status: statusFilter,
                                       offset: offset) ?? []
            rows.append(contentsOf: next); offset += next.count
        } catch { self.error = error.localizedDescription }
    }
    func resetFilters() {
        difficultyFilter = nil
        kindFilter = nil
        statusFilter = nil
        refreshRows()
    }

    // MARK: home feed
    private let recentPageSize = 50
    // Persisted DayFeed so repeated launches on the same day need no network.
    private let todayCacheKey = "dayFeed.cache.v1"
    // Timestamp of the last live attempt, used to throttle the "site has not
    // published today yet" case so returning to the foreground cannot turn
    // into a request per activation.
    private let todayAttemptKey = "dayFeed.lastAttempt.v1"
    private let todayRetryInterval: TimeInterval = 600

    private static let utcDayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    // The website publishes per UTC day, so "today" is the current UTC date.
    private var todayUTC: String { Self.utcDayFormatter.string(from: Date()) }

    // The date picker works in the device's local calendar; build the yyyy-MM-dd
    // key from the components the user actually saw, avoiding the UTC offset
    // shifting a midnight local selection to the previous day.
    static func localDateString(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04ld-%02ld-%02ld", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static func dateFromString(_ s: String) -> Date? {
        let c = s.split(separator: "-").compactMap { Int($0) }
        guard c.count == 3 else { return nil }
        var comps = DateComponents()
        comps.year = c[0]; comps.month = c[1]; comps.day = c[2]
        return Calendar.current.date(from: comps)
    }

    // True while the user is browsing a past day's feed via the date picker.
    // Suppresses the automatic "refresh to today" on foreground return.
    @Published var viewingOtherDay = false

    // A cached feed is only reused when it is dated today. Anything older has
    // to be replaced by a live fetch, which is what keeps the daily puzzles
    // rolling over on their own.
    private func isTodayFeed(_ date: String) -> Bool { date == todayUTC }

    @discardableResult
    func loadCachedToday(allowStale: Bool = false) -> Bool {
        guard today == nil,
              let data = UserDefaults.standard.data(forKey: todayCacheKey),
              let feed = try? JSONDecoder().decode(DayFeed.self, from: data),
              allowStale || isTodayFeed(feed.date) else { return false }
        today = feed
        return true
    }

    private func cacheToday(_ feed: DayFeed) {
        if let data = try? JSONEncoder().encode(feed) {
            UserDefaults.standard.set(data, forKey: todayCacheKey)
        }
    }

    // Runs on every home activation and on every return to the foreground:
    // keep the on-screen feed when it is dated today, otherwise go online.
    func refreshTodayIfNeeded() async {
        if viewingOtherDay { return }
        if let date = today?.date, isTodayFeed(date) { return }
        if today == nil, loadCachedToday() { return }
        let last = UserDefaults.standard.double(forKey: todayAttemptKey)
        guard Date().timeIntervalSince1970 - last > todayRetryInterval else { return }
        await loadToday()
    }

    func activateHome() async {
        start()
        reloadRecent()
        await refreshTodayIfNeeded()
    }

    func reloadRecent() {
        do {
            solveStats = try store?.solveStats() ?? SolveStats(completed: 0, attempted: 0, averageSeconds: [:])
            let page = try store?.recentRows(offset: 0, limit: recentPageSize) ?? []
            recent = page
            recentHasMore = page.count == recentPageSize
            loadingRecent = false
        } catch { self.error = Loc.format("Local storage: %@", error.localizedDescription) }
    }

    func refreshStatistics() {
        do {
            solveStats = try store?.solveStats() ?? SolveStats(completed: 0, attempted: 0, averageSeconds: [:])
        } catch { self.error = Loc.format("Local storage: %@", error.localizedDescription) }
    }

    func loadMoreRecent() {
        guard !loadingRecent, recentHasMore, let store else { return }
        loadingRecent = true
        let nextOffset = recent.count
        Task { [weak self] in
            guard let self else { return }
            do {
                let page = try store.recentRows(offset: nextOffset, limit: self.recentPageSize)
                self.recent.append(contentsOf: page)
                self.recentHasMore = page.count == self.recentPageSize
            } catch {
                self.error = error.localizedDescription
            }
            self.loadingRecent = false
        }
    }

    func loadToday() async {
        guard !todayLoading else { return }
        todayLoading = true
        todayFailed = false
        viewingOtherDay = false
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: todayAttemptKey)
        do {
            let feed = try await site.fetchToday()
            if let store {
                for puzzle in feed.puzzles {
                    if let stats = puzzle.stats { try? store.saveStats(stats, id: puzzle.id) }
                }
            }
            today = feed
            cacheToday(feed)
        } catch {
            // Offline / site error: keep the last known feed on screen even if
            // its date has aged out of "today".
            if today == nil, !loadCachedToday(allowStale: true) { todayFailed = true }
        }
        todayLoading = false
    }

    // Loads the puzzles published on a specific day chosen from the calendar.
    // Deliberately does not overwrite the cached "today" feed so a restart
    // still opens on the current day.
    func loadDay(_ date: String) async {
        guard !todayLoading else { return }
        todayLoading = true
        todayFailed = false
        do {
            let feed = try await site.fetchDay(date)
            if let store {
                for puzzle in feed.puzzles {
                    if let stats = puzzle.stats { try? store.saveStats(stats, id: puzzle.id) }
                }
            }
            today = feed
            viewingOtherDay = (date != todayUTC)
        } catch {
            self.error = error.localizedDescription
        }
        todayLoading = false
    }

    private func display(_ p: Puzzle) throws {
        guard let store else { return }
        progress = try store.progress(p.id, count: p.count)
        current = p
        selected = []; undoStack = []
        loadDisabledCombinations(p.id)
        hintStep = nil; hintCells = []
        // Prefer the database clock; fall back to the legacy UserDefaults value
        // once so upgrades keep the time already spent on a puzzle.
        let stored = (try? store.clock(p.id)) ?? nil
        let legacy = UserDefaults.standard.integer(forKey: "elapsed.\(p.id)")
        elapsedSeconds = max(0, stored ?? legacy)
        if stored == nil, legacy > 0 { try? store.setClock(legacy, id: p.id) }
        clock.seconds = elapsedSeconds
        timerPaused = UserDefaults.standard.bool(forKey: "paused.\(p.id)")
    }
    // Opening a puzzle that is not stored yet downloads just that puzzle.
    // Every call gets a generation token: tapping another puzzle (or leaving
    // the screen) invalidates an in-flight download so its response can never
    // replace the newer puzzle's state. There is no global loading guard, so a
    // second puzzle can always start loading while the first request is away.
    func open(_ id: Int) async {
        openGeneration += 1
        let generation = openGeneration
        guard let store, id > 0 else { return }
        do {
            if let p = try store.puzzle(id) {
                try display(p)
            } else {
                let fetched = try await site.fetch(id)
                guard generation == openGeneration, !Task.isCancelled else { return }
                try store.put(fetched.puzzle)
                if let stats = fetched.stats { try? store.saveStats(stats, id: id) }
                try display(fetched.puzzle)
                refreshRows()
            }
            guard generation == openGeneration, !Task.isCancelled else { return }
            startTimer()
        } catch {
            guard generation == openGeneration else { return }
            self.error = error.localizedDescription
        }
    }
    // PuzzleScreen.onDisappear entry point. Only tear down the session when
    // the disappearing screen actually owns `current`; otherwise (a download
    // still in flight, or a newer puzzle already pushed) just invalidate the
    // stale open without touching the active puzzle's timer/state.
    func screenDisappeared(id: Int) {
        if current?.id == id {
            // Leaving the puzzle screen by any route (back button, edge swipe,
            // switching to another puzzle) pauses the clock the same way as
            // backgrounding the app, so reopening it never silently resumes.
            pauseForBackground()
            home()
        } else {
            openGeneration += 1
        }
    }
    func home() {
        openGeneration += 1
        stopTimer()
        current = nil; selected = []
        refreshRows()
        reloadRecent()
    }
    // Debounced search: the full-table LIKE query runs at most once per typing
    // pause instead of on every keystroke.
    func scheduleSearchRefresh() {
        searchTask?.cancel()
        searchTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else { return }
            self?.refreshRows()
        }
    }
    func clearSearch() {
        searchTask?.cancel()
        search = ""
        refreshRows()
    }
    private func persist() {
        guard let p = current else { return }
        do { try store?.save(progress, id: p.id) }
        catch { self.error = Loc.format("Could not save progress: %@", error.localizedDescription) }
    }
    func select(_ i: Int, extending: Bool) {
        selected = extending ? selected.union([i]) : [i]
    }
    // Every digit key toggles that candidate on all editable selected cells:
    // press 5 to add 5 to 1234, press 4 to remove 4 from 1234. A lone candidate
    // is stored as a full-size value and rendered big; two or more stay small.
    func enter(_ digit: Int) {
        guard let p = current, !progress.completed, !timerPaused, (1...p.size).contains(digit) else { return }
        let editable = selected.filter { p.given($0) == 0 }
        guard !editable.isEmpty else { return }
        var next = progress
        guard DigitInput.apply(digit, to: &next, editable: editable) else { return }
        pushUndo()
        progress = next
        dismissHint()
        updateCompletion()
        persist()
        if progress.completed { Haptics.solved() } else { Haptics.digit() }
    }
    // Fill the selected editable cells with every candidate allowed by the
    // puzzle's own clues (row/column/box givens and cage sum). Other cells and
    // their player-entered values/notes are never consulted or modified.
    func fillCandidates() {
        guard let p = current, !progress.completed, !timerPaused else { return }
        let editable = selected.filter { p.given($0) == 0 }
        guard !editable.isEmpty else { return }
        var next = progress
        var changed = false
        for i in editable {
            let mask = CandidateFill.mask(for: i, in: p)
            let single = mask.nonzeroBitCount == 1
            let value: UInt8 = single ? UInt8(mask.trailingZeroBitCount + 1) : 0
            if next.values[i] != value || next.notes[i] != mask {
                next.values[i] = value
                next.notes[i] = mask
                changed = true
            }
        }
        guard changed else { return }
        pushUndo()
        progress = next
        dismissHint()
        updateCompletion()
        persist()
        Haptics.digit()
    }
    // Snapshots are capped so a long session cannot grow memory without bound.
    private func pushUndo() {
        undoStack.append(progress)
        if undoStack.count > 200 { undoStack.removeFirst() }
    }
    // Clear every selected editable cell (value and pencil marks).
    func clearSelected() {
        guard let p = current, !progress.completed, !timerPaused else { return }
        let editable = selected.filter { p.given($0) == 0 }
        guard editable.contains(where: { progress.values[$0] != 0 || progress.notes[$0] != 0 }) else { return }
        pushUndo()
        for i in editable {
            progress.values[i] = 0
            progress.notes[i] = 0
        }
        dismissHint()
        persist()
        Haptics.erase()
    }
    // Menu-only bulk action: erase every user-entered value and pencil mark on
    // the board. The clock keeps running and the snapshot stays undoable via
    // the pad's Undo key, unlike reset()/Start again which also restarts time.
    func clearAll() {
        guard let p = current, !progress.completed, !timerPaused else { return }
        let editable = (0..<p.count).filter { p.given($0) == 0 }
        guard editable.contains(where: { progress.values[$0] != 0 || progress.notes[$0] != 0 }) else { return }
        pushUndo()
        for i in editable {
            progress.values[i] = 0
            progress.notes[i] = 0
        }
        dismissHint()
        persist()
        Haptics.erase()
    }
    private func updateCompletion() {
        guard let p = current else { return }
        progress.completed = (0..<p.count).allSatisfy { i in
            (p.given(i) == 0 ? Int(progress.values[i]) : p.given(i)) == p.answer(i)
        }
        if progress.completed {
            message = Loc.string("Puzzle solved!")
            timerPaused = false
            UserDefaults.standard.set(false, forKey: "paused.\(p.id)")
            persistElapsed()
        }
    }
    func undo() {
        // A completed board is terminal: undoing into a solved state would
        // leave elapsed/paused UserDefaults inconsistent with progress. Use
        // reset() ("Start again") to replay a finished puzzle.
        guard !progress.completed, let previous = undoStack.popLast() else { return }
        progress = previous; dismissHint(); persist()
        Haptics.undo()
    }
    func reset() {
        guard let p = current else { return }
        pushUndo()
        progress = Progress(count: p.count)
        // "Start again" re-enables every cage's combinations, like the website.
        disabledCombinations = [:]
        saveDisabledCombinations(p.id)
        elapsedSeconds = 0
        clock.seconds = 0
        UserDefaults.standard.set(0, forKey: "elapsed.\(p.id)")
        try? store?.setClock(0, id: p.id)
        UserDefaults.standard.set(false, forKey: "paused.\(p.id)")
        timerPaused = false
        dismissHint()
        persist()
        Haptics.erase()
    }
    func check() {
        guard let p = current else { return }
        let wrong = (0..<p.count).filter { progress.values[$0] != 0 && Int(progress.values[$0]) != p.answer($0) }
        message = wrong.isEmpty
            ? Loc.string("All entered values are correct.")
            : Loc.format("%ld incorrect value(s).", wrong.count)
        Haptics.check(wrong: !wrong.isEmpty)
    }
    // Hints walk the same ladder of techniques a solver uses instead of filling
    // the next cell in board order: a wrong entry is corrected first, then the
    // cheapest technique that makes progress wins. The step carries the
    // technique name, the cells it reasons about and the candidate eliminations
    // that had to be applied first.
    func hint() {
        guard let p = current, !progress.completed, !timerPaused else { return }
        guard let step = HintEngine.next(puzzle: p, progress: progress, focus: selected) else { return }
        pushUndo()
        for (cell, mask) in step.noteRemovals where cell < progress.notes.count {
            progress.notes[cell] &= ~mask
        }
        if step.digit > 0 {
            progress.values[step.cell] = UInt8(step.digit)
            progress.notes[step.cell] = 0
        } else {
            // Correction: drop the wrong value but keep the pencil marks.
            progress.values[step.cell] = 0
        }
        selected = [step.cell]
        hintStep = step
        hintCells = step.support
        updateCompletion()
        persist()
        Haptics.hint()
    }
    func dismissHint() {
        hintStep = nil
        hintCells = []
    }

    // Bounded incremental sync for BGProcessingTask: make today's feed
    // available offline, then advance the historical cursor by a few puzzles.
    // Silent by design — background runs never surface alerts.
    func runIncrementalSync(limit: Int = 8, timeBudget: TimeInterval = 20) async {
        guard let store, !downloading, !backgroundSyncing else { return }
        backgroundSyncing = true
        backgroundSyncCancelled = false
        defer { backgroundSyncing = false }
        let deadline = Date().addingTimeInterval(timeBudget)
        do {
            let feed = try await site.fetchToday()
            today = feed
            cacheToday(feed)
            for day in feed.puzzles {
                if backgroundSyncCancelled || Task.isCancelled || Date() > deadline { break }
                if let stats = day.stats { try? store.saveStats(stats, id: day.id) }
                if try !store.puzzleExists(day.id) {
                    let fetched = try await site.fetch(day.id)
                    try store.put(fetched.puzzle)
                    try await Task.sleep(nanoseconds: 350_000_000)
                }
            }
            // Only advance the historical backlog if the user started it.
            let cursor = max(1, UserDefaults.standard.integer(forKey: "syncCursor"))
            if cursor > 1 {
                let latest = try await site.latest()
                var c = cursor
                var downloaded = 0
                while c <= latest, downloaded < limit, !backgroundSyncCancelled,
                      !Task.isCancelled, Date() < deadline {
                    if try !store.puzzleExists(c) {
                        do {
                            let fetched = try await site.fetch(c)
                            try store.put(fetched.puzzle)
                            if let stats = fetched.stats { try? store.saveStats(stats, id: c) }
                            downloaded += 1
                        } catch Website.Failure.missing {
                        }
                        try await Task.sleep(nanoseconds: 350_000_000)
                    }
                    c += 1
                    UserDefaults.standard.set(c, forKey: "syncCursor")
                }
            }
            refreshRows()
            reloadRecent()
        } catch {
            // Silent: a failed background run is retried on the next launch.
        }
    }

    func cancelBackgroundSync() {
        backgroundSyncCancelled = true
    }

    // Downloads only run when the user asks for them from Settings.
    func startDownload() {
        guard !downloading else { return }
        if backgroundSyncing { cancelBackgroundSync() }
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
            if try !store.puzzleExists(latest) {
                let fetched = try await site.fetch(latest)
                try store.put(fetched.puzzle)
                if let stats = fetched.stats { try? store.saveStats(stats, id: latest) }
                refreshRows()
            }
            var cursor = max(1, UserDefaults.standard.integer(forKey: "syncCursor"))
            while cursor <= latest && !Task.isCancelled {
                state = .running(cursor, latest)
                if try !store.puzzleExists(cursor) {
                    do {
                        let fetched = try await site.fetch(cursor)
                        try store.put(fetched.puzzle)
                        if let stats = fetched.stats { try? store.saveStats(stats, id: cursor) }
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
