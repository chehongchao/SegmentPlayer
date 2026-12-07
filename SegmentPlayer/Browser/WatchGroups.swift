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

struct BrowserSection: Identifiable {
    enum Kind: String, CaseIterable {
        case folders, lastWatched, unwatched, watched, images, other
        var title: String {
            switch self {
            case .folders: return "文件夹"
            case .lastWatched: return "上次观看"
            case .unwatched: return "未观看"
            case .watched: return "已观看"
            case .images: return "图片"
            case .other: return "其他文件"
            }
        }
    }
    let kind: Kind
    let items: [MediaItem]
    var id: Kind { kind }
}

enum WatchGroups {
    /// Calculate the last played item from the whole directory before applying search/filter.
    /// A hidden last-played file never causes another file to get a false "last" label.
    static func sections(all: [MediaItem], visible: [MediaItem], records: [MediaReference: VideoRecord],
                         filter: WatchFilter) -> [BrowserSection] {
        let last = all.filter { $0.kind == .video && records[$0.reference]?.isWatched == true && records[$0.reference]?.lastPlayed != nil }
            .max { a, b in
                let da = records[a.reference]?.lastPlayed ?? .distantPast
                let db = records[b.reference]?.lastPlayed ?? .distantPast
                return da == db ? a.name.localizedStandardCompare(b.name) == .orderedAscending : da < db
            }?.reference
        var grouped: [BrowserSection.Kind: [MediaItem]] = [:]
        for item in visible {
            let kind: BrowserSection.Kind
            switch item.kind {
            case .folder: kind = .folders
            case .video:
                let record = records[item.reference]
                guard filter.includes(record) else { continue }
                kind = item.reference == last ? .lastWatched : record?.isWatched == true ? .watched : .unwatched
            case .image: kind = .images
            default: kind = .other
            }
            grouped[kind, default: []].append(item)
        }
        return BrowserSection.Kind.allCases.compactMap { kind in
            guard let items = grouped[kind], !items.isEmpty else { return nil }
            return BrowserSection(kind: kind, items: items)
        }
    }
}
