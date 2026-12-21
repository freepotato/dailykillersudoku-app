import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct Website {
    enum Failure: LocalizedError {
        case missing, response(Int), format
        var errorDescription: String? {
            switch self {
            case .missing: return "Puzzle not found on the website."
            case .response(let code): return "Website returned HTTP \(code)."
            case .format: return "The website puzzle format could not be read."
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
    func fetch(_ id: Int) async throws -> Puzzle {
        let html = try await page("/puzzle/\(id)")
        guard let marker = html.range(of: #"new\s+DKS\.Puzzle\s*\(\s*"#, options: .regularExpression) else { throw Failure.format }
        // JSONDecoder needs only the balanced JSON object, excluding the JavaScript wrapper.
        let tail = html[marker.upperBound...]
        guard let end = tail.range(of: #"\}\s*\)"#, options: .regularExpression) else { throw Failure.format }
        let json = String(tail[..<end.lowerBound]) + "}"
        guard let config = try? JSONDecoder().decode(SitePuzzle.self, from: Data(json.utf8)),
              config.id == id, let board = Data(siteBase64: config.board_base64),
              let solution = Data(siteBase64: config.solution_base64),
              Puzzle.validate(board, solution) else { throw Failure.format }
        return Puzzle(id: id, date: config.date, difficulty: config.difficulty, board: board, solution: solution)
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
