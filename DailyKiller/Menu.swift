import SwiftUI
import UIKit

// MARK: - Bundled strategy articles

// Localized text shipped inside strategies.json. The app resolves the language
// once per article instead of going through Localizable.strings, so the whole
// article (title, body, captions) stays in one file.
struct LocalizedText: Decodable, Hashable {
    let zh: String
    let en: String

    var value: String { Loc.code.hasPrefix("zh") ? zh : en }
}

struct StrategyCategory: Decodable, Identifiable {
    let id: String
    let title: LocalizedText
    let subtitle: LocalizedText
    let strategies: [Strategy]
}

struct Strategy: Decodable, Identifiable {
    let id: String
    let title: LocalizedText
    let summary: LocalizedText
    // Distinguishes a property of the puzzle itself (the rule of 45) from a
    // reasoning step. Optional so older bundled JSON still decodes.
    let badge: LocalizedText?
    let blocks: [StrategyBlock]
}

enum StrategyBlock: Decodable, Identifiable {
    case heading(LocalizedText)
    case text(LocalizedText)
    case tip(LocalizedText)
    case image(file: String, caption: LocalizedText?)

    var id: String {
        switch self {
        case .heading(let t): return "h:" + t.zh
        case .text(let t): return "t:" + t.zh
        case .tip(let t): return "p:" + t.zh
        case .image(let file, _): return "i:" + file
        }
    }

    private struct Payload: Decodable {
        let type: String
        let zh: String?
        let en: String?
        let file: String?
        let caption: LocalizedText?
    }

    // Blocks are flattened JSON objects: { "type": "text", "zh": "...", "en": "..." }.
    init(from decoder: Decoder) throws {
        let p = try Payload(from: decoder)
        func text() throws -> LocalizedText {
            guard let zh = p.zh, let en = p.en else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                        debugDescription: "block \(p.type) is missing zh/en"))
            }
            return LocalizedText(zh: zh, en: en)
        }
        switch p.type {
        case "heading": self = .heading(try text())
        case "tip": self = .tip(try text())
        case "text": self = .text(try text())
        case "image":
            guard let file = p.file else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                        debugDescription: "image block is missing file"))
            }
            self = .image(file: file, caption: p.caption)
        default:
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "unknown block type \(p.type)"))
        }
    }
}

struct StrategyLibrary: Decodable {
    let categories: [StrategyCategory]
}

enum StrategyStore {
    // The folder reference ships as Strategies/ inside the bundle.
    static let library: StrategyLibrary? = {
        guard let url = Bundle.main.url(forResource: "strategies", withExtension: "json", subdirectory: "Strategies"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(StrategyLibrary.self, from: data)
    }()

    static let byID: [String: Strategy] = {
        guard let library else { return [:] }
        var map: [String: Strategy] = [:]
        for category in library.categories {
            for strategy in category.strategies { map[strategy.id] = strategy }
        }
        return map
    }()

    static func image(_ file: String) -> UIImage? {
        guard let url = Bundle.main.url(forResource: file, withExtension: nil, subdirectory: "Strategies") else { return nil }
        return UIImage(contentsOfFile: url.path)
    }
}

// MARK: - Shared chrome

private struct SheetScaffold<Content: View>: View {
    let title: String
    let palette: Palette
    let onClose: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        NavigationStack {
            content
                .background(palette.paper.ignoresSafeArea())
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(Loc.string("Done")) { onClose() }
                    }
                }
        }
    }
}

private func durationText(_ seconds: Int) -> String {
    let h = seconds / 3600, m = (seconds % 3600) / 60, s = seconds % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
}

// MARK: - Statistics

struct StatisticsView: View {
    @ObservedObject var lib: Library
    @Environment(\.colorScheme) private var systemScheme

    private var palette: Palette { Palette.of(lib.preferredScheme ?? systemScheme) }

    private static let bands: [(band: DifficultyBand, title: String)] = [
        (.easy, "Difficulty 1–4"),
        (.medium, "Difficulty 5–6"),
        (.hard, "Difficulty 7–9"),
        (.expert, "Difficulty 10")
    ]

    var body: some View {
        SheetScaffold(title: Loc.string("Statistics"), palette: palette, onClose: { lib.sheet = nil }) {
            ScrollView {
                VStack(spacing: 14) {
                    summaryCard
                    bandCard
                }
                .padding(16)
            }
        }
        .onAppear { lib.refreshStatistics() }
    }

    private var summaryCard: some View {
        HStack(spacing: 0) {
            counter(value: lib.solveStats.completed,
                    label: Loc.string("Completed"),
                    tint: .green)
            Divider().frame(height: 46)
            counter(value: lib.solveStats.attempted,
                    label: Loc.string("Attempted"),
                    tint: palette.accent)
        }
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity)
        .background(card)
    }

    private func counter(value: Int, label: String, tint: Color) -> some View {
        VStack(spacing: 4) {
            Text(value.formatted())
                .font(.system(size: 34, weight: .heavy, design: .rounded))
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(label)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private var bandCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(Loc.string("Average finishing time"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 6)
            ForEach(Array(Self.bands.enumerated()), id: \.element.band.id) { index, item in
                if index > 0 { Divider().padding(.leading, 16) }
                HStack {
                    Text(Loc.string(item.title))
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(palette.ink)
                    Spacer(minLength: 8)
                    if let seconds = lib.solveStats.averageSeconds[item.band] ?? nil {
                        Text(durationText(seconds))
                            .font(.system(size: 17, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(palette.ink)
                    } else {
                        Text(Loc.string("No record yet"))
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 16)
                .frame(height: 52)
            }
        }
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(card)
    }

    private var card: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(palette.surface)
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(palette.ink.opacity(0.07), lineWidth: 1)
            }
    }
}

// MARK: - Strategies

struct StrategiesView: View {
    @Environment(\.colorScheme) private var systemScheme
    @Environment(\.dismiss) private var dismiss
    @AppStorage("appearance") private var appearance = "system"

    private var palette: Palette { Palette.of(appearance == "dark" ? .dark : (appearance == "light" ? .light : systemScheme)) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    if let library = StrategyStore.library {
                        ForEach(library.categories) { category in
                            NavigationLink {
                                StrategyListView(category: category, palette: palette)
                            } label: {
                                categoryRow(category)
                            }
                            .buttonStyle(CardPressStyle())
                        }
                    } else {
                        Text(Loc.string("Strategies could not be loaded."))
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 40)
                    }
                }
                .padding(16)
            }
            .background(palette.paper.ignoresSafeArea())
            .navigationTitle(Loc.string("Strategies"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(Loc.string("Done")) { dismiss() }
                }
            }
        }
    }

    private func categoryRow(_ category: StrategyCategory) -> some View {
        HStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(palette.accent.opacity(0.12))
                    .frame(width: 46, height: 46)
                Image(systemName: category.id == "basic" ? "book.fill" : "brain.head.profile")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(palette.accent)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(category.title.value)
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                    .foregroundStyle(palette.ink)
                Text(category.subtitle.value)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(palette.surface)
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(palette.ink.opacity(0.07), lineWidth: 1)
                }
        )
    }
}

struct StrategyListView: View {
    let category: StrategyCategory
    let palette: Palette

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                ForEach(category.strategies) { strategy in
                    NavigationLink {
                        StrategyDetailView(strategy: strategy, palette: palette)
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(strategy.title.value)
                                        .font(.system(size: 16, weight: .bold, design: .rounded))
                                        .foregroundStyle(palette.ink)
                                        .multilineTextAlignment(.leading)
                                    if let badge = strategy.badge {
                                        Text(badge.value)
                                            .font(.system(size: 10.5, weight: .bold))
                                            .foregroundStyle(palette.accent)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(
                                                Capsule().fill(palette.accent.opacity(0.12))
                                            )
                                    }
                                }
                                Text(strategy.summary.value)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.leading)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(palette.surface)
                                .overlay {
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .stroke(palette.ink.opacity(0.07), lineWidth: 1)
                                }
                        )
                    }
                    .buttonStyle(CardPressStyle())
                }
            }
            .padding(16)
        }
        .background(palette.paper.ignoresSafeArea())
        .navigationTitle(category.title.value)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct StrategyDetailView: View {
    let strategy: Strategy
    let palette: Palette

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(strategy.title.value)
                    .font(.system(size: 24, weight: .heavy, design: .rounded))
                    .foregroundStyle(palette.ink)
                if let badge = strategy.badge {
                    Text(badge.value)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(palette.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(palette.accent.opacity(0.12)))
                }
                Text(strategy.summary.value)
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)

                ForEach(strategy.blocks) { block in
                    switch block {
                    case .heading(let text):
                        Text(text.value)
                            .font(.system(size: 17, weight: .bold, design: .rounded))
                            .foregroundStyle(palette.ink)
                            .padding(.top, 4)
                    case .text(let text):
                        Text(text.value)
                            .font(.system(size: 15))
                            .foregroundStyle(palette.ink.opacity(0.9))
                            .lineSpacing(4)
                    case .tip(let text):
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "lightbulb.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(palette.accent)
                                .padding(.top, 2)
                            Text(text.value)
                                .font(.system(size: 14))
                                .foregroundStyle(palette.ink.opacity(0.9))
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(palette.accent.opacity(0.10))
                        )
                    case .image(let file, let caption):
                        VStack(alignment: .leading, spacing: 6) {
                            if let image = StrategyStore.image(file) {
                                Image(uiImage: image)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(maxWidth: .infinity)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .stroke(palette.ink.opacity(0.10), lineWidth: 1)
                                    }
                            }
                            if let caption {
                                Text(caption.value)
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(palette.paper.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - About

struct AboutView: View {
    @Environment(\.colorScheme) private var systemScheme
    @Environment(\.dismiss) private var dismiss
    @AppStorage("appearance") private var appearance = "system"

    private var palette: Palette { Palette.of(appearance == "dark" ? .dark : (appearance == "light" ? .light : systemScheme)) }

    private var versionText: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        return Loc.format("Version %@", version)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    VStack(spacing: 10) {
                        Image(systemName: "square.grid.3x3.fill")
                            .font(.system(size: 44, weight: .semibold))
                            .foregroundStyle(palette.accent)
                        Text("Daily Killer Sudoku")
                            .font(.system(size: 20, weight: .heavy, design: .rounded))
                            .foregroundStyle(palette.ink)
                        Text(versionText)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 24)
                    .frame(maxWidth: .infinity)
                    .background(card)

                    VStack(alignment: .leading, spacing: 10) {
                        Text(Loc.string("Puzzle content belongs to dailykillersudoku.com."))
                            .font(.system(size: 14))
                            .foregroundStyle(palette.ink.opacity(0.9))
                        Link("dailykillersudoku.com",
                             destination: URL(string: "https://www.dailykillersudoku.com")!)
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(card)
                }
                .padding(16)
            }
            .background(palette.paper.ignoresSafeArea())
            .navigationTitle(Loc.string("About"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(Loc.string("Done")) { dismiss() }
                }
            }
        }
    }

    private var card: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(palette.surface)
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(palette.ink.opacity(0.07), lineWidth: 1)
            }
    }
}

// MARK: - Per-puzzle strategy guide

// Presented as a sheet over the puzzle screen: the player can look up the
// techniques this puzzle actually uses and close it straight back to the
// board, without navigating back to the home feed.
struct PuzzleStrategySheet: View {
    let puzzle: Puzzle
    let palette: Palette
    @Environment(\.dismiss) private var dismiss
    @State private var report: PuzzleStrategyReport?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    summaryCard
                    if let report {
                        if report.uses.isEmpty {
                            Text(Loc.string("No advanced strategies are needed for this puzzle."))
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(16)
                                .background(card)
                        } else {
                            ForEach(report.uses) { use in
                                if let strategy = StrategyStore.byID[use.id] {
                                    NavigationLink {
                                        StrategyDetailView(strategy: strategy, palette: palette)
                                    } label: {
                                        useRow(strategy, use: use)
                                    }
                                    .buttonStyle(CardPressStyle())
                                }
                            }
                        }
                        if !report.solved {
                            Text(Loc.string("The replay stopped before finishing this puzzle; the list above shows the strategies confirmed so far."))
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(card)
                        }
                    } else {
                        ProgressView(Loc.string("Analyzing puzzle…"))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 40)
                    }
                }
                .padding(16)
            }
            .background(palette.paper.ignoresSafeArea())
            .navigationTitle(Loc.string("Strategies for This Puzzle"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(Loc.string("Done")) { dismiss() }
                }
            }
        }
        .task(id: puzzle.id) {
            report = PuzzleStrategyAnalyzer.report(for: puzzle)
        }
    }

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "brain.head.profile")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(palette.accent)
                Text(Loc.format("guide.header.puzzle", puzzle.id, puzzle.difficulty))
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundStyle(palette.ink)
                Spacer(minLength: 0)
            }
            Text(Loc.string("Advanced techniques this puzzle uses in a simulated solve, in the order they first appear. Open one for the illustrated guide; close this sheet to return to the board."))
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .lineSpacing(3)
            if let report, !report.uses.isEmpty {
                Text(Loc.format("%ld strategies · %ld steps", report.uses.count, report.steps))
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(palette.accent)
                    .padding(.top, 2)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(card)
    }

    private func useRow(_ strategy: Strategy, use: PuzzleStrategyUse) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(strategy.title.value)
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .foregroundStyle(palette.ink)
                        .multilineTextAlignment(.leading)
                    if let badge = strategy.badge {
                        Text(badge.value)
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(palette.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(palette.accent.opacity(0.12)))
                    }
                }
                Text(strategy.summary.value)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                Text(Loc.format("First used at step %ld", use.firstStep))
                    .font(.system(size: 11))
                    .foregroundStyle(palette.accent)
            }
            Spacer(minLength: 0)
            VStack(spacing: 6) {
                Text(Loc.format("×%ld", use.count))
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(palette.accent)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(palette.accent.opacity(0.12)))
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(card)
    }

    private var card: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(palette.surface)
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(palette.ink.opacity(0.07), lineWidth: 1)
            }
    }
}
