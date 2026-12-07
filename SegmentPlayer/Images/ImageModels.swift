import Foundation

/// The gallery follows the browser's displayed order and excludes non-image files.
struct ImageGallery: Identifiable {
    let id = UUID()
    let items: [MediaItem]
    let initialIndex: Int
    let localURL: URL?

    init?(items: [MediaItem], startingAt reference: MediaReference, localURL: URL? = nil) {
        var seen = Set<MediaReference>()
        let images = items.filter { $0.kind == .image && seen.insert($0.reference).inserted }
        guard let index = images.firstIndex(where: { $0.reference == reference }) else { return nil }
        self.items = images
        self.initialIndex = index
        self.localURL = localURL
    }

    func adjacent(to index: Int) -> [Int] {
        guard items.indices.contains(index) else { return [] }
        return [index - 1, index + 1].filter { items.indices.contains($0) }
    }

    func strip(around index: Int, count: Int = 5) -> Range<Int> {
        guard items.indices.contains(index), count > 0 else { return 0..<0 }
        let length = min(count, items.count)
        let start = min(max(0, index - length / 2), items.count - length)
        return start..<(start + length)
    }
}

enum ImageRendition: Hashable {
    case thumbnail, display
    var maxPixels: Int { self == .thumbnail ? 320 : 3072 }
}

/// File metadata participates in the cache identity, so replacing an image invalidates its preview.
struct ImageCacheKey: Hashable {
    let item: MediaItem
    let rendition: ImageRendition
}

/// GIF delays are variable; UIKit animated images use equal-duration slots. Group very
/// long animations and approximate their timing with a bounded number of shared frame references.
struct GIFTimeline {
    struct Frame: Equatable { let index: Int; let duration: Double; let slots: Int }
    let frames: [Frame]
    let duration: Double

    init(delays: [Double], maxFrames: Int = 120, maxSlots: Int = 600) {
        guard !delays.isEmpty else { frames = []; duration = 0; return }
        let count = min(delays.count, max(1, min(maxFrames, maxSlots)))
        let sanitized = delays.map { $0.isFinite && $0 >= 0.02 ? min($0, 60) : 0.1 }
        let total = sanitized.reduce(0, +)
        var groups: [(index: Int, duration: Double)] = []
        for i in 0..<count {
            let first = i * delays.count / count
            let last = (i + 1) * delays.count / count
            groups.append((first, sanitized[first..<last].reduce(0, +)))
        }
        let tick = max(0.02, total / Double(max(1, maxSlots)))
        var cumulative = 0.0
        var emitted = 0
        frames = groups.map { group in
            cumulative += group.duration
            let target = Int((cumulative / tick).rounded())
            let slots = max(1, target - emitted)
            emitted += slots
            return Frame(index: group.index, duration: group.duration, slots: slots)
        }
        duration = total
    }
}
