import SwiftUI

private let ink = Color(red: 0.18, green: 0.20, blue: 0.23)
private let blue = Color(red: 0.12, green: 0.34, blue: 0.55)
private let paper = Color(red: 0.98, green: 0.98, blue: 0.97)

@main
struct DailyKillerApp: App {
    @StateObject private var library = Library()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            RootView(lib: library)
                .onAppear { library.start() }
                .task(id: "\(phase)-\(library.retryID)") {
                    if phase == .active { await library.sync() }
                }
        }
    }
}

struct RootView: View {
    @ObservedObject var lib: Library
    @State private var number = ""
    @State private var confirmReset = false
    @FocusState private var inputFocused: Bool
    var body: some View {
        VStack(spacing: 0) {
            header
            if let puzzle = lib.current {
                ScrollView {
                    VStack(spacing: 16) {
                        SudokuBoard(puzzle: puzzle, progress: lib.progress, selected: lib.selected) { i, extend in
                            lib.select(i, extending: extend)
                        }
                        .aspectRatio(1, contentMode: .fit)
                        .padding(.horizontal, 12)
                        HStack {
                            Text(puzzle.date)
                            Spacer()
                            Text("Difficulty \(puzzle.difficulty)/10")
                        }.font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 16)
                        if puzzle.kind == 2 {
                            DisclosureGroup("Cage relationships") {
                                ForEach(Array(puzzle.relations.enumerated()), id: \.offset) { _, r in
                                    Text("Cage \(r.a+1) \(r.symbol) Cage \(r.b+1)")
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }.font(.footnote).padding(.horizontal, 16)
                        }
                        keypad(puzzle)
                        HStack {
                            Button { lib.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                            Spacer()
                            Button { lib.check() } label: { Label("Check", systemImage: "checkmark.circle") }
                            Spacer()
                            Button { lib.hint() } label: { Label("Hint", systemImage: "lightbulb") }
                        }.padding(.horizontal, 20)
                        Button("Start again", role: .destructive) { confirmReset = true }.font(.footnote)
                    }.padding(.top, 12).padding(.bottom, 24)
                }
            } else {
                home
            }
        }
        .foregroundStyle(ink)
        .background(paper)
        .sheet(isPresented: $lib.settings) { settings }
        .alert("Daily Killer Sudoku", isPresented: Binding(get: { lib.error != nil || lib.message != nil }, set: { if !$0 { lib.error = nil; lib.message = nil } })) {
            Button("OK") { lib.error = nil; lib.message = nil }
        } message: { Text(lib.error ?? lib.message ?? "") }
        .confirmationDialog("Clear this puzzle's progress?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Start again", role: .destructive) { lib.reset() }
            Button("Cancel", role: .cancel) {}
        }
    }
    private var header: some View {
        ZStack {
            Text(lib.current.map { "Puzzle \($0.id)" } ?? "dailykillersudoku")
                .font(.system(size: 21, weight: .bold))
            HStack {
                if lib.settingsOnLeft { settingsButton }
                else if lib.current != nil {
                    Button { lib.home() } label: { Image(systemName: "chevron.left").font(.title3) }
                        .accessibilityLabel("Home")
                }
                Spacer()
                if !lib.settingsOnLeft { settingsButton }
                else if lib.current != nil {
                    Button { lib.home() } label: { Image(systemName: "house").font(.title3) }
                        .accessibilityLabel("Home")
                }
            }.padding(.horizontal, 18)
        }
        .frame(height: 52)
        .background(.white)
        .overlay(alignment: .bottom) { Divider() }
    }
    private var settingsButton: some View {
        Button { lib.settings = true } label: {
            Image(systemName: "gearshape").font(.system(size: 22)).frame(width: 36, height: 44)
        }.accessibilityLabel("Settings")
    }
    private var home: some View {
        VStack(spacing: 12) {
            HStack {
                TextField("Puzzle number", text: $number)
                    .keyboardType(.numberPad).textFieldStyle(.roundedBorder)
                    .focused($inputFocused)
                Button("Open") {
                    if let id = Int(number), id > 0 {
                        inputFocused = false
                        Task { await lib.open(id) }
                    }
                }.buttonStyle(.borderedProminent).tint(blue)
            }.padding(.horizontal)
            TextField("Search stored puzzles by number or date", text: $lib.search)
                .textFieldStyle(.roundedBorder).padding(.horizontal)
                .onChange(of: lib.search) { _ in lib.refreshRows() }
            HStack {
                Text("\(lib.total) stored")
                Spacer()
                Text(lib.status).lineLimit(2)
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal)
            if lib.loading { ProgressView("Loading puzzle…") }
            List {
                ForEach(lib.rows) { row in
                    Button {
                        Task { await lib.open(row.id) }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Puzzle \(row.id)").font(.headline)
                                Text("\(row.date) · Difficulty \(row.difficulty)/10")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if row.completed { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                            else if row.started { Image(systemName: "pencil.circle") }
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }
                    }.foregroundStyle(ink)
                }
                if lib.rows.count >= 100 {
                    Button("Load more") { lib.more() }
                }
            }.listStyle(.plain)
        }.padding(.top, 16)
    }
    private func keypad(_ p: Puzzle) -> some View {
        VStack(spacing: 12) {
            HStack(spacing: 5) {
                ForEach(1...p.size, id: \.self) { digit in
                    Button { lib.enter(digit) } label: {
                        Text("\(digit)").font(.system(size: 22, weight: .medium))
                            .frame(maxWidth: .infinity).frame(height: 44)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 6))
                            .overlay { RoundedRectangle(cornerRadius: 6).stroke(Color.gray.opacity(0.35)) }
                    }.disabled(lib.progress.completed)
                }
            }
            HStack {
                Button { lib.notesMode.toggle() } label: {
                    Label("Pencil", systemImage: lib.notesMode ? "pencil.circle.fill" : "pencil.circle")
                }.tint(lib.notesMode ? blue : .gray)
                Spacer()
                Button { lib.enter(0) } label: { Label("Erase", systemImage: "eraser") }
            }.padding(.horizontal, 4)
        }.padding(.horizontal, 12).foregroundStyle(blue)
    }
    private var settings: some View {
        NavigationStack {
            Form {
                Section("Appearance") {
                    Toggle("Settings button on the left", isOn: $lib.settingsOnLeft)
                }
                Section("Puzzle library") {
                    Text("\(lib.total) puzzles stored")
                    Text(lib.status).font(.footnote).foregroundStyle(.secondary)
                    Button("Retry sync") { lib.retry(); lib.settings = false }
                }
                Section("Source") {
                    Link("dailykillersudoku.com", destination: URL(string: "https://www.dailykillersudoku.com")!)
                    Text("Puzzle content belongs to dailykillersudoku.com.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }.navigationTitle("Settings")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { lib.settings = false } } }
        }
    }
}
