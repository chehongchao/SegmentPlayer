import Foundation

enum SegmentQueueMode: String, CaseIterable, Identifiable, Equatable {
    case sequential, repeatAll, shuffle
    var id: Self { self }
    var title: String {
        switch self {
        case .sequential: return "顺序播放"
        case .repeatAll: return "顺序循环"
        case .shuffle: return "随机循环"
        }
    }
    var symbol: String {
        switch self {
        case .sequential: return "play.fill"
        case .repeatAll: return "repeat"
        case .shuffle: return "shuffle"
        }
    }
}

/// Finite per-segment repeats are handled by ABLoop; this value controls queue order only.
/// Each shuffle cycle visits every item exactly once, without immediate repeat across cycles.
struct SegmentQueue: Equatable {
    let mode: SegmentQueueMode
    private(set) var entries: [FavoriteEntry]
    private(set) var index = 0
    var current: FavoriteEntry { entries[index] }
    var count: Int { entries.count }

    init?(entries: [FavoriteEntry], mode: SegmentQueueMode) {
        guard !entries.isEmpty else { return nil }
        self.entries = mode == .shuffle ? entries.shuffled() : entries
        self.mode = mode
    }

    func shouldAdvance(completedPasses: Int) -> Bool { completedPasses >= current.segment.repeats }

    mutating func advance() -> FavoriteEntry? {
        if index + 1 < entries.count { index += 1; return current }
        guard mode != .sequential else { return nil }
        if mode == .shuffle, entries.count > 1 {
            let previous = current.id
            entries.shuffle()
            if entries.first?.id == previous { entries.swapAt(0, 1) }
        }
        index = 0
        return current
    }

    mutating func select(_ index: Int) -> FavoriteEntry? {
        guard entries.indices.contains(index) else { return nil }
        self.index = index
        return current
    }
}
