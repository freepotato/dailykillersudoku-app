import SwiftUI
import UIKit

// Offscreen, disk-backed snapshots of Recent board cards.
//
// SwiftUI defers Canvas drawing until the view is fully visible, which made
// partially revealed Recent cards stay blank until scrolled into full view.
// Rendering the board to a UIImage up front (and caching it by puzzle id +
// exact progress) makes every card appear immediately, including on cold
// launch when the PNG is already on disk.
enum BoardThumbnail {
    private static let memory = NSCache<NSString, UIImage>()
    private static let side: CGFloat = 360
    private static let maxFiles = 300

    private static var directory: URL? {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        return base?.appendingPathComponent("BoardPreviews", isDirectory: true)
    }

    // Stable across launches (unlike Swift's randomized hashValue) so a PNG
    // written before termination is still a hit on the next launch.
    static func key(puzzle: Puzzle, progress: Progress, dark: Bool) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        func mix(_ byte: UInt8) {
            h ^= UInt64(byte)
            h = h &* 0x100000001b3
        }
        for byte in String(puzzle.id).utf8 { mix(byte) }
        mix(dark ? 1 : 0)
        for v in progress.values { mix(v) }
        for n in progress.notes {
            mix(UInt8(truncatingIfNeeded: n))
            mix(UInt8(truncatingIfNeeded: n >> 8))
        }
        return "p\(puzzle.id)_\(dark ? "d" : "l")_\(String(h, radix: 16)).png"
    }

    static func cached(puzzle: Puzzle, progress: Progress, dark: Bool) -> UIImage? {
        let name = key(puzzle: puzzle, progress: progress, dark: dark)
        if let image = memory.object(forKey: name as NSString) { return image }
        guard let dir = directory,
              let data = try? Data(contentsOf: dir.appendingPathComponent(name)) else { return nil }
        guard let image = UIImage(data: data) else { return nil }
        memory.setObject(image, forKey: name as NSString)
        return image
    }

    @MainActor static func image(puzzle: Puzzle, progress: Progress, dark: Bool) -> UIImage {
        let name = key(puzzle: puzzle, progress: progress, dark: dark)
        if let hit = cached(puzzle: puzzle, progress: progress, dark: dark) { return hit }
        let view = BoardCanvas(puzzle: puzzle,
                               progress: progress,
                               selected: [],
                               palette: dark ? .dark : .light)
            .frame(width: side, height: side)
        let renderer = ImageRenderer(content: view)
        renderer.scale = UIScreen.main.scale
        let image = renderer.uiImage ?? UIImage()
        memory.setObject(image, forKey: name as NSString)
        if let dir = directory, let data = image.pngData() {
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try data.write(to: dir.appendingPathComponent(name), options: .atomic)
                prune(directory: dir, keeping: maxFiles)
            } catch {
                // A full or restricted cache must never break the UI.
            }
        }
        return image
    }

    private static func prune(directory: URL, keeping limit: Int) {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.creationDateKey]
        ), files.count > limit else { return }
        let sorted = files.sorted {
            let a = (try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            return a < b
        }
        for url in sorted.prefix(files.count - limit) {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
