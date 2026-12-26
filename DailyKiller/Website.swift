import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct Website {
    enum Failure: LocalizedError {
        case missing, response(Int), format
        var errorDescription: String? {
            switch self {
            case .missing: return Loc.string("Puzzle not found on the website.")
            case .response(let code): return Loc.format("Website returned HTTP %ld.", code)
            case .format: return Loc.string("The website puzzle format could not be read.")
            }
        }
    }
    private func page(_ path: String) async throws -> String {
        let url = URL(string: "https://www.dailykillersudoku.com" + path)!
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw Failure.format }
        if http.statusCode == 404 { throw Failure.missing }
        guard (200..<300).contains(http.statusCode) else { throw Failure.response(http.statusCode) }
        guard let html = String(data: data, encoding: .utf8) else { throw Failure.format }
        return html
    }
    func fetch(_ id: Int) async throws -> FetchedPuzzle {
        let html = try await page("/puzzle/\(id)")
        guard let json = Self.extractPuzzleJSON(html) else { throw Failure.format }
        guard let config = try? JSONDecoder().decode(SitePuzzle.self, from: Data(json.utf8)),
              config.id == id, let board = Data(siteBase64: config.board_base64),
              let solution = Data(siteBase64: config.solution_base64),
              Puzzle.validate(board, solution) else { throw Failure.format }
        let puzzle = Puzzle(id: id, date: config.date, difficulty: config.difficulty, board: board, solution: solution)
        return FetchedPuzzle(puzzle: puzzle, stats: Self.parseStats(html))
    }

    // MARK: Stats and the by-date feed

    static func firstInt(_ pattern: String, in html: String) -> Int? {
        guard let text = firstString(pattern, in: html) else { return nil }
        return Int(text.replacingOccurrences(of: ",", with: ""))
    }

    static func firstString(_ pattern: String, in html: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let range = Range(match.range(at: 1), in: html) else { return nil }
        return String(html[range])
    }

    // The site reports "Average solving time" two ways: the by-date cards render
    // `<span class="puzzle-timing-value"> 16 min </span>`, while puzzle detail
    // pages expose `og:description` = "Difficulty 10/10, average solving time
    // 48 minutes." Tolerate hour variants (e.g. "1 h 5 min") just in case.
    static func parseDurationMinutes(_ raw: String) -> Int? {
        let t = raw.lowercased()
        var total = 0
        var found = false
        if let hours = firstInt(#"(\d+)\s*(?:hours?|hrs?|h)\b"#, in: t) {
            total += hours * 60
            found = true
        }
        if let minutes = firstInt(#"(\d+)\s*(?:minutes?|mins?|m)\b"#, in: t) {
            total += minutes
            found = true
        }
        if !found {
            let digits = t.filter { $0.isNumber }
            if let n = Int(digits) { total = n; found = true }
        }
        return found ? total : nil
    }

    static func parseAverageMinutes(_ html: String) -> Int? {
        if let raw = firstString(#"puzzle-timing-value">\s*([^<]+?)\s*<"#, in: html) {
            return parseDurationMinutes(raw)
        }
        if let raw = firstString(#"average solving time\s+([^"<.]+)"#, in: html) {
            return parseDurationMinutes(raw)
        }
        return nil
    }

    // The server-rendered stats block is identical on detail and by-date cards:
    // Attempted N times / Solved N times / Solved N times without using hints.
    static func parseStats(_ html: String) -> PuzzleStats? {
        guard let attempted = firstInt(#"title="Attempted ([0-9,]+) times""#, in: html),
              let solved = firstInt(#"title="Solved ([0-9,]+) times""#, in: html),
              let noHints = firstInt(#"title="Solved ([0-9,]+) times without using hints""#, in: html) else { return nil }
        return PuzzleStats(attempted: attempted,
                           solved: solved,
                           noHints: noHints,
                           averageMinutes: parseAverageMinutes(html))
    }

    // Parse one /puzzles/by_date page. The page lists classic Killer cards first
    // and Greater-Than cards after its dedicated <h3> heading.
    static func parseDayPage(_ html: String, date: String) -> [DayPuzzle] {
        let ns = html as NSString
        guard let idRegex = try? NSRegularExpression(pattern: #"puzzle-number">(\d+)<"#) else { return [] }
        let matches = idRegex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        let gtHeading = ns.range(of: "Greater-Than Killer Sudoku Puzzles")
        var result: [DayPuzzle] = []
        for (index, match) in matches.enumerated() {
            let idRange = match.range(at: 1)
            guard idRange.location != NSNotFound else { continue }
            let id = Int(ns.substring(with: idRange)) ?? 0
            let start = match.range.location
            let end = index + 1 < matches.count ? matches[index + 1].range.location : ns.length
            let chunk = ns.substring(with: NSRange(location: start, length: max(0, end - start)))
            let difficulty = firstInt(#"puzzle-difficulty-value">\s*(\d+)\s*<"#, in: chunk) ?? 0
            let stats = parseStats(chunk)
            let kind = (gtHeading.location != NSNotFound && start >= gtHeading.location) ? 2 : 1
            result.append(DayPuzzle(id: id, date: date, difficulty: difficulty, kind: kind, stats: stats))
        }
        return result
    }

    // The puzzles published on one specific yyyy-MM-dd date.
    func fetchDay(_ date: String) async throws -> DayFeed {
        let html = try await page("/puzzles/by_date?date=" + date)
        let puzzles = Self.parseDayPage(html, date: date)
        guard !puzzles.isEmpty else { throw Failure.missing }
        return DayFeed(date: date, puzzles: puzzles)
    }

    // Today's feed in UTC; early in the UTC day the freshest available date may
    // be yesterday, so fall back through the last few days like `latest()`.
    func fetchToday() async throws -> DayFeed {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        for days in 0...2 {
            let date = formatter.string(from: Date().addingTimeInterval(Double(-days) * 86400))
            let html = try await page("/puzzles/by_date?date=" + date)
            let puzzles = Self.parseDayPage(html, date: date)
            if !puzzles.isEmpty { return DayFeed(date: date, puzzles: puzzles) }
        }
        throw Failure.format
    }

    // The site embeds the puzzle either as `new DKS.Puzzle({...})` (current)
    // or in an older quoted form. Pull out the balanced JSON object.
    static func extractPuzzleJSON(_ html: String) -> String? {
        guard let call = html.range(of: "DKS.Puzzle(") else { return nil }
        var index = call.upperBound
        while index < html.endIndex, html[index].isWhitespace { index = html.index(after: index) }
        guard index < html.endIndex else { return nil }

        if html[index] == "{" {
            var depth = 0
            var inString = false
            var escaped = false
            let start = index
            while index < html.endIndex {
                let ch = html[index]
                if inString {
                    if escaped { escaped = false }
                    else if ch == "\\" { escaped = true }
                    else if ch == "\"" { inString = false }
                } else if ch == "\"" {
                    inString = true
                } else if ch == "{" {
                    depth += 1
                } else if ch == "}" {
                    depth -= 1
                    if depth == 0 { return String(html[start...index]) }
                }
                index = html.index(after: index)
            }
            return nil
        }

        // Legacy quoted payload: locate the opening quote, then the closing `})`.
        guard html[index] == "\"",
              let marker = html.range(of: #"new\s+DKS\.Puzzle\s*\(\s*"#, options: .regularExpression) else { return nil }
        let tail = html[marker.upperBound...]
        guard let end = tail.range(of: #"\}\s*\)"#, options: .regularExpression) else { return nil }
        return String(tail[..<end.lowerBound]) + "}"
    }
    func latest() async throws -> Int {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        for days in 0...2 {
            let date = Date().addingTimeInterval(Double(-days) * 86400)
            let html = try await page("/puzzles/by_date?date=" + formatter.string(from: date))
            let regex = try NSRegularExpression(pattern: #"/puzzle/(\d+)"#)
            let range = NSRange(html.startIndex..., in: html)
            let ids = regex.matches(in: html, range: range).compactMap { m -> Int? in
                guard let r = Range(m.range(at: 1), in: html) else { return nil }
                return Int(html[r])
            }
            if let id = ids.max() { return id }
        }
        throw Failure.format
    }
}
