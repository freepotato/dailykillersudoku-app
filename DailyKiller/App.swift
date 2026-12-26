import SwiftUI
import CoreText
import UIKit

// Tactile press feedback for home/feed cards: a slight shrink + dim that makes
// the whole card feel like one pressable surface.
struct CardPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.982 : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(.easeOut(duration: 0.16), value: configuration.isPressed)
    }
}

// Dim style for dense dock rows and small text buttons.
struct DockPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.5 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// Number-pad keys light up with a transient fill under their label.
struct PadKeyPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color.white.opacity(configuration.isPressed ? 0.12 : 0))
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

@main
struct DailyKillerApp: App {
    @StateObject private var library: Library

    init() {
        // The Delius face is used for player-entered digits and pencil marks.
        // Runtime registration avoids maintaining the UIAppFonts Info.plist list.
        if let url = Bundle.main.url(forResource: "Delius-Regular", withExtension: "ttf") {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
        // Create the single Library instance up front and hand the same object
        // to both StateObject and BackgroundSync. Reading `library` in init()
        // before SwiftUI installs the StateObject would instantiate a second,
        // throwaway Library and leave background sync pointing at it.
        let lib = Library()
        _library = StateObject(wrappedValue: lib)
        BackgroundSync.register(lib: lib)
        BackgroundSync.schedule()
    }

    var body: some Scene {
        WindowGroup {
            RootView(lib: library)
        }
    }
}

struct RootView: View {
    @ObservedObject var lib: Library
    @State private var path: [Int] = []
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack(path: $path) {
            HomeView(lib: lib, path: $path)
                .navigationDestination(for: Int.self) { id in
                    PuzzleScreen(lib: lib, id: id)
                }
        }
        .task {
            lib.start()
            // Cold-launch restore: start() has synchronously opened the store
            // and resolved the unfinished puzzle, so push it once. This task
            // lives for the RootView lifetime and never re-runs on navigation.
            if path.isEmpty, let resumeID = lib.launchResumeID { path = [resumeID] }
        }
        .onChange(of: scenePhase) { _, phase in
            // An app left open across midnight keeps its old feed otherwise:
            // re-check on every foreground return so the daily puzzles roll
            // over without a cold launch.
            if phase == .active {
                Task { await lib.refreshTodayIfNeeded() }
            } else if phase == .background {
                BackgroundSync.schedule()
            }
        }
        .preferredColorScheme(lib.preferredScheme)
        .sheet(item: $lib.sheet) { route in
            switch route {
            case .statistics: StatisticsView(lib: lib)
            case .strategies: StrategiesView()
            case .settings: SettingsView(lib: lib)
            case .about: AboutView()
            }
        }
        .alert("Daily Killer Sudoku",
               isPresented: Binding(get: { lib.error != nil || lib.message != nil },
                                    set: { if !$0 { lib.error = nil; lib.message = nil } })) {
            Button(Loc.string("OK")) { lib.error = nil; lib.message = nil }
        } message: {
            Text(lib.error ?? lib.message ?? "")
        }
    }
}

// MARK: - Home

struct HomeView: View {
    @ObservedObject var lib: Library
    @Binding var path: [Int]
    @Environment(\.colorScheme) private var systemScheme
    @FocusState private var searchFocused: Bool
    @State private var showBackToTop = false
    @State private var showFilters = false
    @State private var showDatePicker = false
    @State private var pickerDate = Date()

    private var palette: Palette { Palette.of(lib.preferredScheme ?? systemScheme) }
    private var trimmedQuery: String { lib.search.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    Color.clear.frame(height: 0).id("homeTop")

                    if lib.hasLibraryQuery {
                        searchContent
                    } else {
                        todayHeader
                        todayCards
                        recentHeader
                        recentContent
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 16)
                // The content stack's global top slides up as the list scrolls;
                // reveal the back-to-top button once the first cards pass under
                // the navigation bar (resting minY is ~168 on a big-title bar).
                .onGeometryChange(for: CGFloat.self) { geo in
                    geo.frame(in: .global).minY
                } action: { minY in
                    let shouldShow = minY < -80
                    if shouldShow != showBackToTop {
                        withAnimation(.easeInOut(duration: 0.2)) { showBackToTop = shouldShow }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await lib.loadToday() }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                bottomBar(scrollProxy: proxy)
            }
        }
        .background(palette.paper.ignoresSafeArea())
        .sheet(isPresented: $showDatePicker) { datePickerSheet }
        .navigationTitle("Daily Killer Sudoku")
        .task {
            await lib.activateHome()
        }
        .toolbar {
            ToolbarItem(placement: lib.leftHanded ? .topBarLeading : .topBarTrailing) {
                Menu {
                    Button { lib.sheet = .statistics } label: {
                        Label(Loc.string("Statistics"), systemImage: "chart.bar.xaxis")
                    }
                    Button { lib.sheet = .strategies } label: {
                        Label(Loc.string("Strategies"), systemImage: "lightbulb.max")
                    }
                    Divider()
                    Button { lib.sheet = .settings } label: {
                        Label(Loc.string("Settings"), systemImage: "gearshape")
                    }
                    Button { lib.sheet = .about } label: {
                        Label(Loc.string("About"), systemImage: "info.circle")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel(Loc.string("Menu"))
            }
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button(Loc.string("Done")) { searchFocused = false }
            }
        }
    }

    // MARK: today

    private var todayHeader: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(lib.viewingOtherDay ? Loc.format("Puzzles for %@", lib.today?.date ?? "") : Loc.string("Today's Puzzles"))
                .font(.system(size: lib.viewingOtherDay ? 17 : 21, weight: .heavy, design: .rounded))
                .foregroundStyle(palette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 0)
            if let date = lib.today?.date {
                // Tapping the date badge opens a calendar to browse any past
                // day's puzzles. The website publishes by UTC day, so the badge
                // is also the answer to "which day am I actually looking at?".
                Button {
                    pickerDate = Library.dateFromString(date) ?? Date()
                    showDatePicker = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "calendar")
                            .font(.system(size: 10, weight: .bold))
                        Text(date)
                            .font(.system(size: 12, weight: .bold, design: .rounded))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                    }
                    .foregroundStyle(palette.accent)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(palette.accent.opacity(0.12)))
                }
                .buttonStyle(DockPressStyle())
                .accessibilityLabel(Loc.format("Puzzles for %@", date))
            }
        }
        .padding(.top, 8)
    }

    private var datePickerSheet: some View {
        NavigationStack {
            VStack(spacing: 16) {
                DatePicker(Loc.string("Choose a date"),
                           selection: $pickerDate,
                           in: ...Date(),
                           displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .tint(palette.accent)
                Spacer(minLength: 0)
                HStack(spacing: 12) {
                    Button(Loc.string("Back to Today")) {
                        showDatePicker = false
                        Task { await lib.loadToday() }
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(palette.accent.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .foregroundStyle(palette.accent)

                    Button(Loc.string("View Day")) {
                        let key = Library.localDateString(pickerDate)
                        showDatePicker = false
                        Task { await lib.loadDay(key) }
                    }
                    .font(.system(size: 14, weight: .bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(palette.accent)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .foregroundStyle(.white)
                }
            }
            .padding(16)
            .background(palette.paper.ignoresSafeArea())
            .navigationTitle(Loc.string("Choose a date"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(Loc.string("Cancel")) { showDatePicker = false }
                }
            }
        }
        .presentationDetents([.large])
    }

    @ViewBuilder private var todayCards: some View {
        if lib.todayLoading && lib.today == nil {
            HStack {
                Spacer(); ProgressView(); Spacer()
            }
            .padding(.vertical, 20)
        } else if let feed = lib.today {
            ForEach(feed.puzzles) { day in
                let local = lib.recent.first { $0.id == day.id }
                PuzzleCard(palette: palette,
                           id: day.id,
                           date: day.date,
                           difficulty: day.difficulty,
                           kind: day.kind,
                           completed: local?.completed ?? false,
                           started: local?.started ?? false,
                           paused: UserDefaults.standard.bool(forKey: "paused.\(day.id)"),
                           stats: day.stats)
            }
        } else if lib.todayFailed {
            HStack(spacing: 8) {
                Text(Loc.string("Today's puzzles could not be loaded."))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Button(Loc.string("Retry")) { Task { await lib.loadToday() } }
                    .font(.system(size: 12, weight: .bold))
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: recent

    private var recentHeader: some View {
        Text(Loc.string("Recent"))
            .font(.system(size: 21, weight: .heavy, design: .rounded))
            .foregroundStyle(palette.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 10)
            .id("recentHeader")
    }

    @ViewBuilder private var recentContent: some View {
        if lib.recent.isEmpty {
            VStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(palette.accent.opacity(0.10))
                        .frame(width: 52, height: 52)
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(palette.accent)
                }
                Text(Loc.string("No recent puzzles yet"))
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundStyle(palette.ink)
                Text(Loc.string("Puzzles you start or modify will appear here."))
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
            .padding(.vertical, 28)
            .background(cardBackground)
        } else {
            ForEach(lib.recent) { row in
                RecentPreviewCard(palette: palette,
                                  row: row,
                                  paused: UserDefaults.standard.bool(forKey: "paused.\(row.id)"))
            }
            if lib.loadingRecent {
                ProgressView().frame(maxWidth: .infinity).padding(.vertical, 10)
            }
            if lib.recentHasMore {
                Button(Loc.string("Load more")) { lib.loadMoreRecent() }
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                // Re-keyed sentinel re-fires when a page appends, so the list
                // keeps loading while the bottom stays reachable.
                Color.clear
                    .frame(height: 1)
                    .id("recent-sentinel-\(lib.recent.count)")
                    .onAppear { lib.loadMoreRecent() }
            }
        }
    }

    // MARK: search

    @ViewBuilder private var searchContent: some View {
        if let directID = Int(trimmedQuery), directID > 0 {
            NavigationLink(value: directID) {
                HStack(spacing: 12) {
                    Image(systemName: "globe")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(palette.accent)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(palette.accent.opacity(0.12)))
                    Text(Loc.format("Open Puzzle %ld", directID))
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .foregroundStyle(palette.ink)
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(cardBackground)
            }
            .buttonStyle(.plain)
        }

        if lib.rows.isEmpty {
            Text(Loc.string(lib.hasActiveFilters ? "No puzzles match these filters." : "No puzzles match your search."))
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
        } else {
            ForEach(lib.rows) { row in
                PuzzleCard(palette: palette,
                           id: row.id,
                           date: row.date,
                           difficulty: row.difficulty,
                           kind: row.kind,
                           completed: row.completed,
                           started: row.started,
                           paused: UserDefaults.standard.bool(forKey: "paused.\(row.id)"),
                           stats: row.stats)
            }
            if lib.rows.count >= 100 {
                Button(Loc.string("Load more")) { lib.more() }
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
        }
    }

    // MARK: bottom search bar + back to top

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(palette.surface)
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(palette.ink.opacity(0.07), lineWidth: 1)
            }
    }

    private func bottomBar(scrollProxy: ScrollViewProxy) -> some View {
        VStack(spacing: 8) {
            if showFilters { filterPanel }
            HStack(spacing: 9) {
                Button {
                    withAnimation(.easeOut(duration: 0.2)) { showFilters.toggle() }
                } label: {
                    Image(systemName: lib.hasActiveFilters
                          ? "line.3.horizontal.decrease.circle.fill"
                          : "line.3.horizontal.decrease.circle")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(lib.hasActiveFilters ? palette.accent : .secondary)
                        .frame(width: 26, height: 36)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(Loc.string("Filters"))
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.secondary)
                TextField(Loc.string("Search puzzles or enter a number"), text: $lib.search)
                    .font(.system(size: 16))
                    .keyboardType(.numbersAndPunctuation)
                    .submitLabel(.search)
                    .focused($searchFocused)
                    .onChange(of: lib.search) { lib.scheduleSearchRefresh() }
                if !lib.search.isEmpty {
                    Button {
                        lib.clearSearch()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 17))
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityLabel(Loc.string("Clear"))
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 46)
            .background(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(palette.surface)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .stroke(palette.ink.opacity(0.10), lineWidth: 1)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .background(palette.paper.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .topTrailing) {
            let backVisible = showBackToTop && !showFilters
            Button {
                withAnimation(.easeOut(duration: 0.25)) {
                    scrollProxy.scrollTo("homeTop", anchor: .top)
                }
            } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 18, weight: .heavy))
                    .foregroundStyle(palette.accent)
                    .frame(width: 46, height: 46)
                    .background(Circle().fill(palette.surface))
                    .shadow(color: .black.opacity(0.20), radius: 10, y: 3)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Loc.string("Back to top"))
            .padding(.trailing, 18)
            .offset(y: -58)
            .opacity(backVisible ? 1 : 0)
            .allowsHitTesting(backVisible)
            .animation(.easeInOut(duration: 0.2), value: backVisible)
        }
    }

    // MARK: filters

    private var filterPanel: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(Loc.string("Filters"))
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundStyle(palette.ink)
                Spacer(minLength: 0)
                if lib.hasActiveFilters {
                    Button(Loc.string("Reset filters")) { lib.resetFilters() }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.accent)
                }
            }
            filterRow(title: Loc.string("Difficulty")) {
                filterChip(Loc.string("Any difficulty"), active: lib.difficultyFilter == nil) {
                    lib.difficultyFilter = nil; lib.refreshRows()
                }
                ForEach(1...10, id: \.self) { value in
                    filterChip("\(value)", active: lib.difficultyFilter == value) {
                        lib.difficultyFilter = value; lib.refreshRows()
                    }
                }
            }
            filterRow(title: Loc.string("Puzzle type")) {
                filterChip(Loc.string("All"), active: lib.kindFilter == nil) {
                    lib.kindFilter = nil; lib.refreshRows()
                }
                filterChip(Loc.string("Killer"), active: lib.kindFilter == 1) {
                    lib.kindFilter = 1; lib.refreshRows()
                }
                filterChip(Loc.string("Greater"), active: lib.kindFilter == 2) {
                    lib.kindFilter = 2; lib.refreshRows()
                }
            }
            filterRow(title: Loc.string("Status")) {
                filterChip(Loc.string("All"), active: lib.statusFilter == nil) {
                    lib.statusFilter = nil; lib.refreshRows()
                }
                ForEach(PuzzleStatusFilter.allCases) { status in
                    filterChip(Loc.string(status.titleKey), active: lib.statusFilter == status) {
                        lib.statusFilter = status; lib.refreshRows()
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
    }

    private func filterRow<Content: View>(title: String, @ViewBuilder chips: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) { chips() }
                    .padding(.vertical, 1)
            }
        }
    }

    private func filterChip(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: active ? .bold : .medium))
                .foregroundStyle(active ? palette.surface : palette.ink.opacity(0.8))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Capsule().fill(active ? palette.accent : palette.ink.opacity(0.055)))
                .contentShape(Capsule())
        }
        .buttonStyle(DockPressStyle())
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

// MARK: - Puzzle card (home feed entry button with website stats)

struct PuzzleCard: View {
    let palette: Palette
    let id: Int
    let date: String
    let difficulty: Int
    var kind: Int = 1
    var completed: Bool = false
    var started: Bool = false
    var paused: Bool = false
    var stats: PuzzleStats?

    var body: some View {
        NavigationLink(value: id) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(Loc.format("Puzzle %ld", id))
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                    if kind == 2 {
                        HStack(spacing: 3) {
                            Image(systemName: "greaterthan")
                                .font(.system(size: 9, weight: .black))
                            Text(Loc.string("Greater"))
                                .font(.system(size: 10, weight: .heavy))
                                .tracking(0.3)
                        }
                        .foregroundStyle(.purple)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.purple.opacity(0.15)))
                    }
                    Spacer(minLength: 0)
                    statusIcon
                }

                Text(Loc.format("%@ · Difficulty %ld/10", date, difficulty))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                if let stats {
                    HStack(spacing: 10) {
                        statItem("dot.circle",
                                 value: stats.attempted,
                                 label: Loc.format("Attempted %ld times", stats.attempted),
                                 tint: .secondary)
                        statItem("checkmark.circle.fill",
                                 value: stats.solved,
                                 label: Loc.format("Solved %ld times", stats.solved),
                                 tint: .green)
                        statItem("star.fill",
                                 value: stats.noHints,
                                 label: Loc.format("Solved %ld times without using hints", stats.noHints),
                                 tint: Color(red: 0.95, green: 0.75, blue: 0.20))
                        if let minutes = stats.averageMinutes {
                            timeItem(minutes)
                        }
                    }
                    .padding(.top, 2)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(palette.surface)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(palette.ink.opacity(0.07), lineWidth: 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(CardPressStyle())
    }

    @ViewBuilder private var statusIcon: some View {
        if completed {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 18))
                .foregroundStyle(.green)
                .accessibilityLabel(Loc.string("Completed"))
        } else if paused {
            Image(systemName: "pause.circle.fill")
                .font(.system(size: 18))
                .foregroundStyle(.orange)
                .accessibilityLabel(Loc.string("Paused"))
        } else if started {
            Image(systemName: "pencil.circle.fill")
                .font(.system(size: 18))
                .foregroundStyle(palette.accent.opacity(0.75))
        }
    }

    private func statItem(_ icon: String, value: Int, label: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(tint)
            Text(value.formatted())
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(palette.ink.opacity(0.78))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .accessibilityLabel(label)
    }

    // Website average solving time, shown as a compact "48 min" pill-less item
    // matching the other stat row entries.
    private func timeItem(_ minutes: Int) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "clock")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.secondary)
            Text(Loc.format("Estimated %ld min", minutes))
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(palette.ink.opacity(0.78))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .accessibilityLabel(Loc.format("Estimated solving time %ld minutes", minutes))
    }
}

// MARK: - Recent preview card (read-only board snapshot)

// Home "Recent" entry: a large non-interactive rendering of the board exactly
// as it looked at the last saved modification. The whole card is a link to the
// puzzle screen; the board itself never accepts touches.
struct RecentPreviewCard: View {
    let palette: Palette
    let row: PuzzleRow
    let paused: Bool
    @State private var thumbnail: UIImage?

    private let cardShape = RoundedRectangle(cornerRadius: 16, style: .continuous)
    private let boardShape = RoundedRectangle(cornerRadius: 10, style: .continuous)

    private var cacheKey: String {
        guard let puzzle = row.puzzle, let progress = row.savedProgress else { return "" }
        return BoardThumbnail.key(puzzle: puzzle, progress: progress, dark: palette.dark)
    }

    var body: some View {
        NavigationLink(value: row.id) {
            VStack(alignment: .leading, spacing: 9) {
                header
                metadata
                boardPreview
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(cardShape.fill(palette.surface))
            .overlay { cardShape.stroke(palette.ink.opacity(0.07), lineWidth: 1) }
            .contentShape(cardShape)
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(CardPressStyle())
    }

    // Title (+ GT badge) on the left; difficulty, attempts and solves on the
    // right. The no-hint star is intentionally absent from the Recent feed.
    private var header: some View {
        HStack(alignment: .center, spacing: 8) {
            HStack(spacing: 6) {
                Text(Loc.format("Puzzle %ld", row.id))
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)
                if row.kind == 2 { gtBadge }
            }
            .layoutPriority(1)
            Spacer(minLength: 4)
            HStack(spacing: 8) {
                difficultyBadge
                if let stats = row.stats {
                    stat(icon: "dot.circle",
                         value: stats.attempted,
                         tint: .secondary,
                         label: Loc.format("Attempted %ld times", stats.attempted))
                    stat(icon: "checkmark.circle.fill",
                         value: stats.solved,
                         tint: .green,
                         label: Loc.format("Solved %ld times", stats.solved))
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.6)
        }
    }

    private var gtBadge: some View {
        HStack(spacing: 3) {
            Image(systemName: "greaterthan")
                .font(.system(size: 9, weight: .black))
            Text(Loc.string("Greater"))
                .font(.system(size: 10, weight: .heavy))
                .tracking(0.3)
        }
        .foregroundStyle(.purple)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Capsule().fill(Color.purple.opacity(0.15)))
        .lineLimit(1)
    }

    private var difficultyBadge: some View {
        HStack(spacing: 3) {
            Image(systemName: "gauge")
                .font(.system(size: 9, weight: .heavy))
            Text(Loc.format("Difficulty %ld/10", row.difficulty))
                .font(.system(size: 10, weight: .heavy))
                .tracking(0.2)
        }
        .foregroundStyle(palette.accent)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(palette.accent.opacity(0.12)))
        .lineLimit(1)
        .minimumScaleFactor(0.65)
    }

    private func stat(icon: String, value: Int, tint: Color, label: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(tint)
            Text(value.formatted())
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(palette.ink.opacity(0.78))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .accessibilityLabel(label)
    }

    // Date and progress state live on a quiet second line, keeping the
    // trailing corner free for difficulty + the two website stats.
    private var metadata: some View {
        HStack(spacing: 7) {
            Text(row.date)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            statusChip
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private var statusChip: some View {
        if row.completed {
            Label(Loc.string("Completed"), systemImage: "checkmark.circle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.green)
                .lineLimit(1)
        } else if paused {
            Label(Loc.string("Paused"), systemImage: "pause.circle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.orange)
                .lineLimit(1)
        } else if row.started {
            Label(Loc.string("In Progress"), systemImage: "pencil.circle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(palette.accent.opacity(0.8))
                .lineLimit(1)
        }
    }

    @ViewBuilder private var boardPreview: some View {
        if let puzzle = row.puzzle, let progress = row.savedProgress {
            Group {
                if let thumbnail {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .scaledToFit()
                } else {
                    boardShape.fill(palette.boardPaper)
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .clipShape(boardShape)
            .overlay { boardShape.stroke(palette.ink.opacity(0.10), lineWidth: 1) }
            // Display only: every tap belongs to the enclosing card link.
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: cacheKey) {
                guard !cacheKey.isEmpty else { return }
                // Cached hits paint synchronously; a miss yields one frame so
                // the home list can settle before offscreen rendering.
                if let hit = BoardThumbnail.cached(puzzle: puzzle, progress: progress, dark: palette.dark) {
                    thumbnail = hit
                } else {
                    await Task.yield()
                    thumbnail = BoardThumbnail.image(puzzle: puzzle, progress: progress, dark: palette.dark)
                }
            }
        } else {
            boardShape
                .fill(palette.boardPaper)
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    Image(systemName: "square.grid.3x3")
                        .font(.system(size: 40, weight: .regular))
                        .foregroundStyle(palette.ink.opacity(0.25))
                }
        }
    }
}

// MARK: - Puzzle screen

enum DockTab {
    case comb
    case menu
}

// Clock label with its own ObservableObject: timer ticks re-render only this
// small text instead of the entire PuzzleScreen.
struct TimerText: View {
    @ObservedObject var clock: PuzzleClock

    var body: some View {
        Text(clock.text)
            .font(.system(size: 15, weight: .semibold, design: .rounded))
            .monospacedDigit()
    }
}

struct PuzzleScreen: View {
    @ObservedObject var lib: Library
    @Environment(\.colorScheme) private var systemScheme
    @Environment(\.scenePhase) private var scenePhase
    let id: Int
    @State private var confirmReset = false
    @State private var confirmHint = false
    @State private var showStrategyGuide = false
    @State private var tab: DockTab = .comb

    private var palette: Palette { Palette.of(lib.preferredScheme ?? systemScheme) }
    private var puzzle: Puzzle? { lib.current?.id == id ? lib.current : nil }

    var body: some View {
        Group {
            if let puzzle {
                content(puzzle)
            } else {
                VStack(spacing: 16) {
                    ProgressView(Loc.string("Loading puzzle…"))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.paper.ignoresSafeArea())
            }
        }
        .navigationTitle(Loc.format("Puzzle %ld", id))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { timerControl }
        }
        .task {
            await lib.open(id)
        }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        // Leaving via the native back button or the left-edge swipe restores
        // the idle timer. Library only tears down the session when this screen
        // owns the current puzzle; a stale in-flight load is just invalidated
        // so it cannot tear down a newer puzzle opened afterwards.
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            lib.screenDisappeared(id: id)
        }
        .onChange(of: scenePhase) { _, phase in
            // Leaving the app mid-puzzle pauses the clock and persists it, so
            // coming back shows the same paused puzzle instead of silently
            // counting time while the app was in the background.
            if phase != .active { lib.pauseForBackground() }
        }
        .confirmationDialog(Loc.string("Clear this puzzle's progress?"),
                           isPresented: $confirmReset, titleVisibility: .visible) {
            Button(Loc.string("Start again"), role: .destructive) { lib.reset() }
            Button(Loc.string("Cancel"), role: .cancel) {}
        }
        .alert(Loc.string("Hint"), isPresented: $confirmHint) {
            Button(Loc.string("Cancel"), role: .cancel) {}
            Button(Loc.string("Show hint")) { lib.hint() }
        } message: {
            Text(Loc.string("The next step is chosen the way a solver would, and the technique is explained."))
        }
        .sheet(isPresented: $showStrategyGuide) {
            if let puzzle = lib.current, puzzle.id == id {
                PuzzleStrategySheet(puzzle: puzzle, palette: palette)
            }
        }
    }

    private func content(_ puzzle: Puzzle) -> some View {
        GeometryReader { geo in
            let dockHeight = min(max(geo.size.width * 0.60, 196), geo.size.height * 0.52)
            let topHeight = geo.size.height - dockHeight
            // The hint card gets its own strip above the board instead of
            // covering it, so the cells it talks about stay visible.
            let cardHeight: CGFloat = lib.hintStep.map { $0.chain.isEmpty ? 92 : 132 } ?? 0
            let side = max(160, min(geo.size.width - 24, 640, topHeight - 12 - cardHeight))
            VStack(spacing: 0) {
                if let step = lib.hintStep {
                    hintCard(step)
                        .frame(height: cardHeight)
                        .padding(.horizontal, 12)
                        .padding(.top, 6)
                        .padding(.bottom, 6)
                }
                ZStack {
                    SudokuBoard(puzzle: puzzle,
                                progress: lib.progress,
                                selected: lib.selected,
                                hintCells: lib.hintCells,
                                hintTarget: lib.hintStep?.cell,
                                palette: palette) { i, extend in
                        lib.select(i, extending: extend)
                    }
                    .frame(width: side, height: side)
                    // The solved board is display-only, and pause hides it —
                    // but the overlay stacked on top keeps its own Resume
                    // button tappable, so the freeze applies to the board only.
                    .allowsHitTesting(!lib.timerPaused && !lib.progress.completed)

                    if lib.timerPaused {
                        pausedOverlay.frame(width: side, height: side)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                InputDock(lib: lib,
                          puzzle: puzzle,
                          tab: $tab,
                          enabled: !lib.progress.completed && !lib.timerPaused,
                          onHint: { confirmHint = true },
                          onReset: { confirmReset = true },
                          onStrategies: { showStrategyGuide = true })
                    .frame(height: dockHeight)
            }
            .animation(.spring(duration: 0.28), value: lib.hintStep?.cell)
        }
        .background(palette.paper.ignoresSafeArea())
    }

    private var timerControl: some View {
        HStack(spacing: 10) {
            if lib.progress.completed {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
            // Observes the isolated PuzzleClock so per-second ticks only
            // refresh this label, not the board canvas / whole screen.
            TimerText(clock: lib.clock)
            // The solved state already shows the green check; the pause
            // control is only meaningful while the puzzle is in progress.
            if !lib.progress.completed {
                Button {
                    lib.togglePause()
                } label: {
                    Image(systemName: lib.timerPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 15, weight: .semibold))
                }
                .accessibilityLabel(lib.timerPaused ? Loc.string("Resume") : Loc.string("Pause"))
            }
        }
        .foregroundStyle(palette.accent)
    }

    // Technique card for the last hint: the strategy name, why it applies, and
    // the eliminations that had to come first. Tapping it dismisses the card.
    private func hintCard(_ step: HintStep) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                Image(systemName: "lightbulb.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Color(red: 0.949, green: 0.808, blue: 0.443))
                Text(Loc.string("Strategy"))
                    .font(.system(size: 10, weight: .heavy))
                    .tracking(0.6)
                    .foregroundStyle(.secondary)
                Text(step.strategy.title)
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundStyle(palette.ink)
                Spacer(minLength: 4)
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(Loc.string("Dismiss hint"))
            }
            Text(step.reason)
                .font(.system(size: 13))
                .foregroundStyle(palette.ink.opacity(0.9))
                .fixedSize(horizontal: false, vertical: true)
            if !step.chain.isEmpty {
                Text(Loc.string("Before that"))
                    .font(.system(size: 10, weight: .heavy))
                    .tracking(0.6)
                    .foregroundStyle(.secondary)
                ForEach(step.chain, id: \.self) { line in
                    HStack(alignment: .top, spacing: 6) {
                        Text("•")
                        Text(line)
                            .font(.system(size: 12))
                            .foregroundStyle(palette.ink.opacity(0.75))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(palette.surface)
                .shadow(color: .black.opacity(0.10), radius: 8, y: 3)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(palette.ink.opacity(0.08), lineWidth: 1)
        }
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onTapGesture { lib.dismissHint() }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private var pausedOverlay: some View {
        ZStack {
            Rectangle().fill(palette.paper.opacity(0.94))
            VStack(spacing: 14) {
                Image(systemName: "pause.circle.fill")
                    .font(.system(size: 52))
                    .foregroundStyle(palette.accent)
                Text(Loc.string("Paused"))
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                Button {
                    lib.togglePause()
                } label: {
                    Label(Loc.string("Resume"), systemImage: "play.fill")
                        .font(.headline)
                        .padding(.horizontal, 10)
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.accent)
            }
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

// MARK: - Bottom dock

// A fixed-height dark dock: tabs on the rail, tab content beside them and an
// always-visible 3x3 number pad. Handedness swaps the rail+content half with
// the pad half without changing anything inside either half.
struct InputDock: View {
    @ObservedObject var lib: Library
    let puzzle: Puzzle
    @Binding var tab: DockTab
    let enabled: Bool
    let onHint: () -> Void
    let onReset: () -> Void
    let onStrategies: () -> Void

    @State private var showRelations = false

    private let slate = Color(red: 0.149, green: 0.176, blue: 0.235)
    private let railInk = Color(red: 0.63, green: 0.67, blue: 0.74)
    private let ink = Color(red: 0.82, green: 0.85, blue: 0.90)
    private let dim = Color(red: 0.55, green: 0.59, blue: 0.66)
    private let amber = Color(red: 0.949, green: 0.808, blue: 0.443)
    private let divider = Color.white.opacity(0.07)

    var body: some View {
        GeometryReader { geo in
            let railWidth = max(42, geo.size.width * 0.105)
            let padWidth = geo.size.width * 0.50
            // The rail + tab content form one half and the number pad the
            // other; left-handed mode moves the two halves as whole blocks so
            // the rail ends up on the dividing line in the middle.
            HStack(spacing: 0) {
                if lib.leftHanded {
                    numberPad(width: padWidth, height: geo.size.height)
                        .frame(width: padWidth)
                    rail(height: geo.size.height, width: railWidth)
                    Group {
                        if tab == .comb { combinations } else { menu }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    rail(height: geo.size.height, width: railWidth)
                    Group {
                        if tab == .comb { combinations } else { menu }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    numberPad(width: padWidth, height: geo.size.height)
                        .frame(width: padWidth)
                }
            }
            .background(slate)
            .overlay(alignment: .top) {
                Rectangle().fill(Color.black.opacity(0.35)).frame(height: 1)
            }
        }
    }

    // MARK: rail

    private func rail(height: CGFloat, width: CGFloat) -> some View {
        VStack(spacing: 0) {
            railTab(Loc.string("Comb"), .comb, width: width, height: height / 2)
            railTab(Loc.string("Menu"), .menu, width: width, height: height / 2)
        }
        .frame(width: width)
        .background(Color.black.opacity(0.16))
        .overlay(alignment: lib.leftHanded ? .leading : .trailing) {
            Rectangle().fill(divider).frame(width: 1)
        }
    }

    private func railTab(_ title: String, _ value: DockTab, width: CGFloat, height: CGFloat) -> some View {
        Button { tab = value } label: {
            ZStack {
                Rectangle().fill(tab == value ? Color.white.opacity(0.07) : Color.clear)
                // CJK reads top-to-bottom when stacked; Latin looks like the
                // reference when turned on its side.
                if title.unicodeScalars.contains(where: { $0.value > 0x2E80 }) {
                    VStack(spacing: 3) {
                        ForEach(Array(title).indices, id: \.self) { index in
                            Text(String(Array(title)[index]))
                        }
                    }
                    .font(.system(size: 13, weight: .semibold))
                } else {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .textCase(.uppercase)
                        .fixedSize()
                        .rotationEffect(.degrees(-90))
                }
            }
            .frame(width: width, height: height)
            .contentShape(Rectangle())
        }
        .buttonStyle(DockPressStyle())
        .foregroundStyle(tab == value ? Color.white : railInk)
        .overlay(alignment: .bottom) { Rectangle().fill(divider).frame(height: 1) }
    }

    // MARK: combinations

    private var combinations: some View {
        let cages = lib.focusedCages
        // A selection spanning several cages never lists combinations: it shows
        // the combined sum of the fully selected cages (plus any extra cells
        // that already hold a big number), or nothing at all.
        let combined = cages.count > 1 ? lib.focusedCombinedSum : nil
        let blank = cages.count > 1 && combined == nil
        return VStack(alignment: .leading, spacing: 0) {
            Group {
                if !blank {
                    if cages.count == 1 {
                        let info = cages[0]
                        Text(Loc.format("Cage %ld · Sum %ld · %ld cells", info.index + 1, info.sum, info.size))
                    } else if let combined {
                        Text(Loc.string(combined.includesCells
                                        ? "Combined sum of highlighted cages and cells"
                                        : "Combined sum of highlighted cages"))
                    } else {
                        Text(Loc.string("Combinations"))
                    }
                }
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(dim)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .frame(height: 34)

            if blank {
                Spacer(minLength: 0)
            } else if cages.isEmpty {
                message(Loc.string("Select a cell to see possible combinations."))
            } else if let combined {
                combinedSum(combined.sum)
            } else {
                GeometryReader { proxy in
                    let rows = CGFloat(max(cages.map { max($0.combinations.count, 1) }.reduce(0, +), 1))
                    let rowHeight = min(56, max(30, proxy.size.height / rows))
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            ForEach(Array(cages.enumerated()), id: \.offset) { _, info in
                                if cages.count > 1 {
                                    Text(Loc.format("Cage %ld · Sum %ld · %ld cells", info.index + 1, info.sum, info.size))
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(amber)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.7)
                                        .padding(.horizontal, 12)
                                        .padding(.top, 6)
                                }
                                if info.combinations.isEmpty {
                                    Text(Loc.string("No combination is possible for this cage."))
                                        .font(.system(size: 12))
                                        .foregroundStyle(dim)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 8)
                                } else {
                                    ForEach(info.combinations, id: \.self) { combo in
                                        let disabled = lib.disabledCombinations[info.index]?.contains(combo) ?? false
                                        Button {
                                            lib.toggleCombination(combo, cage: info.index)
                                        } label: {
                                            Text(combo.map(String.init).joined())
                                                .font(.system(size: 19, weight: .medium, design: .monospaced))
                                                .foregroundStyle(disabled ? dim : amber)
                                                .frame(maxWidth: .infinity)
                                                .frame(height: rowHeight)
                                                .overlay(alignment: .bottom) {
                                                    Rectangle().fill(divider).frame(height: 1).padding(.horizontal, 10)
                                                }
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(DockPressStyle())
                                        .disabled(!enabled)
                                        .opacity(disabled ? 0.28 : 1)
                                        .accessibilityAddTraits(disabled ? [] : .isSelected)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func combinedSum(_ value: Int) -> some View {
        VStack {
            Spacer(minLength: 0)
            Text(String(value))
                .font(.system(size: 46, weight: .medium, design: .rounded))
                .foregroundStyle(amber)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func message(_ text: String) -> some View {
        VStack {
            Spacer(minLength: 0)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(dim)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 14)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: menu

    private var menu: some View {
        ScrollView {
            VStack(spacing: 0) {
                menuRow("questionmark.circle", Loc.string("How am I doing?")) { lib.check() }
                // Undo lives in the pad's tool header; the menu keeps only the
                // bulk erase that the per-cell Clear key cannot perform.
                menuRow("lightbulb", Loc.string("Hint")) { onHint() }
                menuRow("eraser", Loc.string("Clear All")) { lib.clearAll() }
                menuRow("brain.head.profile", Loc.string("Strategies for This Puzzle"), alwaysEnabled: true) {
                    onStrategies()
                }
                // Reset stays reachable on a completed board: otherwise the
                // disabled entry pad would lock players out of replaying.
                menuRow("arrow.counterclockwise", Loc.string("Start again"), alwaysEnabled: true) { onReset() }
                if puzzle.kind == 2 {
                    menuRow("arrow.left.and.right", Loc.string("Cage relationships"), alwaysEnabled: true) {
                        showRelations.toggle()
                    }
                    if showRelations {
                        ForEach(Array(puzzle.relations.enumerated()), id: \.offset) { _, r in
                            Text(Loc.format("Cage %ld %@ Cage %ld", r.a + 1, r.symbol, r.b + 1))
                                .font(.system(size: 11))
                                .foregroundStyle(dim)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 14)
                                .padding(.bottom, 4)
                        }
                    }
                }
                HStack(spacing: 6) {
                    Text(puzzle.date)
                    Spacer(minLength: 0)
                    Text(Loc.format("Difficulty %ld/10", puzzle.difficulty))
                }
                .font(.system(size: 10))
                .foregroundStyle(dim)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
        }
    }

    private func menuRow(_ icon: String, _ title: String, alwaysEnabled: Bool = false, action: @escaping () -> Void) -> some View {
        let rowEnabled = enabled || alwaysEnabled
        return Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .medium))
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Spacer(minLength: 0)
            }
            .foregroundStyle(ink)
            .padding(.horizontal, 12)
            .frame(height: 42)
            .contentShape(Rectangle())
        }
        .buttonStyle(DockPressStyle())
        .disabled(!rowEnabled)
        .opacity(rowEnabled ? 1 : 0.45)
        .overlay(alignment: .bottom) { Rectangle().fill(divider).frame(height: 1) }
    }

    // MARK: number pad

    private func numberPad(width: CGFloat, height: CGFloat) -> some View {
        let headerHeight = height * 0.155
        let cellHeight = (height - headerHeight) / 3
        return VStack(spacing: 0) {
            toolHeader(height: headerHeight)
            ForEach(0..<3, id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(1...3, id: \.self) { column in
                        key(row * 3 + column, height: cellHeight)
                    }
                }
                .frame(height: cellHeight)
            }
        }
        .overlay(alignment: .leading) { Rectangle().fill(divider).frame(width: 1) }
        .background(Color.white.opacity(0.025))
    }

    private func toolHeader(height: CGFloat) -> some View {
        HStack(spacing: 0) {
            toolButton(Loc.string("Fill"), active: false) { lib.fillCandidates() }
            toolButton(Loc.string("Undo"), active: false) { lib.undo() }
            toolButton(Loc.string("Clear"), active: false) { lib.clearSelected() }
        }
        .frame(height: height)
        .overlay(alignment: .bottom) { Rectangle().fill(divider).frame(height: 1) }
    }

    private func toolButton(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .foregroundStyle(active ? amber : dim)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(DockPressStyle())
        .disabled(!enabled)
        .overlay(alignment: .trailing) { Rectangle().fill(divider).frame(width: 1) }
    }

    // A digit is active when any selected cell holds it as a value or a pencil
    // mark. Both cases use the same solid highlight on the keypad.
    private func digitActive(_ digit: Int) -> Bool {
        let bit = UInt16(1) << (digit - 1)
        for i in lib.selected where i < lib.progress.values.count {
            let raw = lib.progress.values[i]
            let shown = raw != 0 ? Int(raw) : puzzle.given(i)
            if shown == digit || lib.progress.notes[i] & bit != 0 { return true }
        }
        return false
    }

    private func key(_ digit: Int, height: CGFloat) -> some View {
        let available = digit <= puzzle.size
        let active = digitActive(digit)
        return Button {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { lib.enter(digit) }
        } label: {
            Text("\(digit)")
                .font(.system(size: 25, weight: .regular))
                .foregroundStyle(active ? slate : ink)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background {
                    // One stable shape whose color switches: no view insertion or
                    // cross-fade, so the highlight snaps on immediately.
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(active ? amber : Color.clear)
                        .padding(4)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(PadKeyPressStyle())
        .disabled(!available || !enabled)
        .opacity(available && enabled ? 1 : 0.3)
        .overlay(alignment: .trailing) { Rectangle().fill(divider).frame(width: 1) }
        .overlay(alignment: .bottom) { Rectangle().fill(divider).frame(height: 1) }
    }
}

// MARK: - Settings

struct SettingsView: View {
    @ObservedObject var lib: Library

    var body: some View {
        NavigationStack {
            Form {
                Section(Loc.string("Appearance")) {
                    Picker(Loc.string("Theme"), selection: $lib.appearance) {
                        Text(Loc.string("Follow system")).tag("system")
                        Text(Loc.string("Light")).tag("light")
                        Text(Loc.string("Dark")).tag("dark")
                    }
                    Picker(Loc.string("Language"), selection: $lib.language) {
                        Text(Loc.string("Follow system")).tag(Loc.system)
                        Text("中文").tag(Loc.chinese)
                        Text("English").tag(Loc.english)
                    }
                    Picker(Loc.string("Handedness"), selection: $lib.handedness) {
                        Text(Loc.string("Right-handed")).tag("right")
                        Text(Loc.string("Left-handed")).tag("left")
                    }
                }
                Section(Loc.string("Puzzle library")) {
                    Text(Loc.format("%ld puzzles stored", lib.total))
                    Text(lib.status).font(.footnote).foregroundStyle(.secondary)
                    if lib.backgroundSyncing {
                        Text(Loc.string("Background syncing…"))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Toggle(Loc.string("Background sync"), isOn: Binding(
                        get: { BackgroundSync.isEnabled },
                        set: { enabled in
                            BackgroundSync.isEnabled = enabled
                            if enabled { BackgroundSync.schedule() }
                        }
                    ))
                    Text(Loc.string("Keep today's puzzles ready offline in the background."))
                        .font(.footnote).foregroundStyle(.secondary)
                    if lib.downloading {
                        Button(Loc.string("Stop downloading")) { lib.stopDownload() }
                    } else {
                        Button(Loc.string("Download puzzle library")) { lib.startDownload() }
                    }
                }
                Section {
                    Link("dailykillersudoku.com", destination: URL(string: "https://www.dailykillersudoku.com")!)
                    Text(Loc.string("Puzzle content belongs to dailykillersudoku.com."))
                        .font(.footnote).foregroundStyle(.secondary)
                } header: {
                    Text(Loc.string("Source"))
                } footer: {
                    Text(versionText)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 4)
                }
            }
            .navigationTitle(Loc.string("Settings"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(Loc.string("Done")) { lib.sheet = nil }
                }
            }
        }
    }

    private var versionText: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        return Loc.format("Version %@", version)
    }
}
