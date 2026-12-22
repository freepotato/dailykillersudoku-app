import SwiftUI
import CoreText

@main
struct DailyKillerApp: App {
    @StateObject private var library = Library()

    init() {
        // The Delius face is used for player-entered digits and pencil marks.
        // Runtime registration avoids maintaining the UIAppFonts Info.plist list.
        if let url = Bundle.main.url(forResource: "Delius-Regular", withExtension: "ttf") {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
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

    var body: some View {
        NavigationStack(path: $path) {
            HomeView(lib: lib, path: $path)
                .navigationDestination(for: Int.self) { id in
                    PuzzleScreen(lib: lib, id: id)
                }
        }
        .task { lib.start() }
        .preferredColorScheme(lib.preferredScheme)
        .sheet(isPresented: $lib.settings) { SettingsView(lib: lib) }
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
    @State private var number = ""
    @FocusState private var inputFocused: Bool

    private var palette: Palette { Palette.of(lib.preferredScheme ?? systemScheme) }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                TextField(Loc.string("Puzzle number"), text: $number)
                    .keyboardType(.numberPad)
                    .textFieldStyle(.roundedBorder)
                    .focused($inputFocused)
                Button(Loc.string("Open")) {
                    if let id = Int(number), id > 0 {
                        inputFocused = false
                        number = ""
                        path.append(id)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.accent)
                .disabled(Int(number) ?? 0 <= 0)
            }
            .padding(.horizontal)

            TextField(Loc.string("Search stored puzzles by number or date"), text: $lib.search)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal)
                .onChange(of: lib.search) { _ in lib.refreshRows() }

            HStack {
                Text(Loc.format("%ld stored", lib.total))
                Spacer()
                Text(lib.status).lineLimit(2).multilineTextAlignment(.trailing)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal)

            if lib.loading {
                ProgressView(Loc.string("Loading puzzle…")).padding(.vertical, 4)
            }

            List {
                ForEach(lib.rows) { row in
                    NavigationLink(value: row.id) {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(Loc.format("Puzzle %ld", row.id)).font(.headline)
                                Text(Loc.format("%@ · Difficulty %ld/10", row.date, row.difficulty))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if row.completed {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            } else if row.started {
                                Image(systemName: "pencil.circle").foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if lib.rows.count >= 100 {
                    Button(Loc.string("Load more")) { lib.more() }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
        .padding(.top, 8)
        .background(palette.paper.ignoresSafeArea())
        .navigationTitle("Daily Killer")
        .toolbar {
            ToolbarItem(placement: lib.settingsOnLeft ? .topBarLeading : .topBarTrailing) {
                Button { lib.settings = true } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel(Loc.string("Settings"))
            }
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button(Loc.string("Done")) { inputFocused = false }
            }
        }
    }
}

// MARK: - Puzzle screen

enum DockTab {
    case comb
    case menu
}

struct PuzzleScreen: View {
    @ObservedObject var lib: Library
    @Environment(\.colorScheme) private var systemScheme
    let id: Int
    @State private var confirmReset = false
    @State private var confirmHint = false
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
        .task { await lib.open(id) }
        // Returning via the native back button or the left-edge swipe gesture
        // stops the timer and unloads the puzzle.
        .onDisappear { lib.home() }
        .confirmationDialog(Loc.string("Clear this puzzle's progress?"),
                           isPresented: $confirmReset, titleVisibility: .visible) {
            Button(Loc.string("Start again"), role: .destructive) { lib.reset() }
            Button(Loc.string("Cancel"), role: .cancel) {}
        }
        .alert(Loc.string("Hint"), isPresented: $confirmHint) {
            Button(Loc.string("Cancel"), role: .cancel) {}
            Button(Loc.string("Show answer")) { lib.hint() }
        } message: {
            Text(Loc.string("The next unsolved cell will be filled in."))
        }
    }

    private func content(_ puzzle: Puzzle) -> some View {
        GeometryReader { geo in
            let dockHeight = min(max(geo.size.width * 0.60, 196), geo.size.height * 0.52)
            let topHeight = geo.size.height - dockHeight
            let side = max(160, min(geo.size.width - 24, 640, topHeight - 12))
            VStack(spacing: 0) {
                ZStack {
                    SudokuBoard(puzzle: puzzle,
                                progress: lib.progress,
                                selected: lib.selected,
                                palette: palette) { i, extend in
                        lib.select(i, extending: extend)
                    }
                    .frame(width: side, height: side)

                    if lib.timerPaused {
                        pausedOverlay.frame(width: side, height: side)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(!lib.timerPaused)

                InputDock(lib: lib,
                          puzzle: puzzle,
                          tab: $tab,
                          enabled: !lib.progress.completed && !lib.timerPaused,
                          onHint: { confirmHint = true },
                          onReset: { confirmReset = true })
                    .frame(height: dockHeight)
            }
        }
        .background(palette.paper.ignoresSafeArea())
    }

    private var timerControl: some View {
        HStack(spacing: 10) {
            if lib.progress.completed {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
            Text(lib.timeText)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .monospacedDigit()
            Button {
                lib.togglePause()
            } label: {
                Image(systemName: lib.timerPaused ? "play.fill" : "pause.fill")
                    .font(.system(size: 15, weight: .semibold))
            }
            .disabled(lib.progress.completed)
            .accessibilityLabel(lib.timerPaused ? Loc.string("Resume") : Loc.string("Pause"))
        }
        .foregroundStyle(palette.accent)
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

// A fixed-height dark dock: tabs on the left rail, tab content in the middle and
// an always-visible 3x3 number pad on the right. Nothing moves when the
// selection or the tab changes.
struct InputDock: View {
    @ObservedObject var lib: Library
    let puzzle: Puzzle
    @Binding var tab: DockTab
    let enabled: Bool
    let onHint: () -> Void
    let onReset: () -> Void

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
            HStack(spacing: 0) {
                rail(height: geo.size.height, width: railWidth)
                Group {
                    if tab == .comb { combinations } else { menu }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                numberPad(width: padWidth, height: geo.size.height)
                    .frame(width: padWidth)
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
        .overlay(alignment: .trailing) { Rectangle().fill(divider).frame(width: 1) }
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
        .buttonStyle(.plain)
        .foregroundStyle(tab == value ? Color.white : railInk)
        .overlay(alignment: .bottom) { Rectangle().fill(divider).frame(height: 1) }
    }

    // MARK: combinations

    private var combinations: some View {
        let cages = lib.focusedCages
        return VStack(alignment: .leading, spacing: 0) {
            Group {
                if cages.count == 1 {
                    let info = cages[0]
                    Text(Loc.format("Cage %ld · Sum %ld · %ld cells", info.index + 1, info.sum, info.size))
                } else {
                    Text(Loc.string("Combinations"))
                }
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(dim)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .frame(height: 34)

            if cages.isEmpty {
                message(Loc.string("Select a cell to see possible combinations."))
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
                                        Text(combo.map(String.init).joined())
                                            .font(.system(size: 19, weight: .medium, design: .monospaced))
                                            .foregroundStyle(amber)
                                            .frame(maxWidth: .infinity)
                                            .frame(height: rowHeight)
                                            .overlay(alignment: .bottom) {
                                                Rectangle().fill(divider).frame(height: 1).padding(.horizontal, 10)
                                            }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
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
                menuRow("arrow.uturn.backward", Loc.string("Undo")) { lib.undo() }
                menuRow("eraser", Loc.string("Clear")) { lib.clearSelected() }
                menuRow("lightbulb", Loc.string("Hint")) { onHint() }
                menuRow("arrow.counterclockwise", Loc.string("Start again")) { onReset() }
                if puzzle.kind == 2 {
                    menuRow("arrow.left.and.right", Loc.string("Cage relationships")) {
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

    private func menuRow(_ icon: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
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
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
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
            toolButton(Loc.string("Clear"), active: false) { lib.clearSelected() }
            toolButton(Loc.string("Undo"), active: false) { lib.undo() }
            toolButton(Loc.string("Hint"), active: false) { onHint() }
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
        .buttonStyle(.plain)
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
        .buttonStyle(.plain)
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
                    Toggle(Loc.string("Settings button on the left"), isOn: $lib.settingsOnLeft)
                }
                Section(Loc.string("Puzzle library")) {
                    Text(Loc.format("%ld puzzles stored", lib.total))
                    Text(lib.status).font(.footnote).foregroundStyle(.secondary)
                    if lib.downloading {
                        Button(Loc.string("Stop downloading")) { lib.stopDownload() }
                    } else {
                        Button(Loc.string("Download puzzle library")) { lib.startDownload() }
                    }
                }
                Section(Loc.string("Source")) {
                    Link("dailykillersudoku.com", destination: URL(string: "https://www.dailykillersudoku.com")!)
                    Text(Loc.string("Puzzle content belongs to dailykillersudoku.com."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle(Loc.string("Settings"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(Loc.string("Done")) { lib.settings = false }
                }
            }
        }
    }
}
