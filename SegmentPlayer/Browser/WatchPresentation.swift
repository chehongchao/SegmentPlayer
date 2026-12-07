import Foundation

enum WatchFilter: String, Codable, CaseIterable, Identifiable {
    case all, unwatched, watched
    var id: Self { self }
    var title: String {
        switch self {
        case .all: return "全部视频"
        case .unwatched: return "未观看"
        case .watched: return "已观看"
        }
    }
    func includes(_ record: VideoRecord?) -> Bool {
        switch self {
        case .all: return true
        case .unwatched: return record?.isWatched != true
        case .watched: return record?.isWatched == true
        }
    }
}

enum WatchAppearance: Equatable {
    case unwatched, watched, completed, lastWatched
}

enum WatchPresentation {
    static func latest(in items: [MediaItem], records: [MediaReference: VideoRecord]) -> MediaReference? {
        items.filter { $0.kind == .video && records[$0.reference]?.isWatched == true && records[$0.reference]?.lastPlayed != nil }
            .max { a, b in
                let da = records[a.reference]?.lastPlayed ?? .distantPast
                let db = records[b.reference]?.lastPlayed ?? .distantPast
                return da == db ? a.name.localizedStandardCompare(b.name) == .orderedAscending : da < db
            }?.reference
    }
    /// Never reorder the input. Search/sort belong to the browser, not watching history.
    static func filtered(_ items: [MediaItem], records: [MediaReference: VideoRecord], filter: WatchFilter) -> [MediaItem] {
        items.filter { $0.kind != .video || filter.includes(records[$0.reference]) }
    }
    static func appearance(for reference: MediaReference, record: VideoRecord?, latest: MediaReference?) -> WatchAppearance {
        if reference == latest { return .lastWatched }
        if record?.isCompleted == true { return .completed }
        return record?.isWatched == true ? .watched : .unwatched
    }
}
