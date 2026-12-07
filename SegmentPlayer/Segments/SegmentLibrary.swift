import Foundation

enum FavoriteSort: String, Codable, CaseIterable, Identifiable {
    case manual, name, video, start
    var id: Self { self }
    var title: String {
        switch self {
        case .manual: return "自定义顺序"
        case .name: return "片段名称"
        case .video: return "视频名称"
        case .start: return "起始时间"
        }
    }
}

enum FavoriteScope: Hashable, Identifiable {
    case all, unfiled, collection(UUID)
    var id: Self { self }
    func includes(_ segment: Segment) -> Bool {
        switch self {
        case .all: return true
        case .unfiled: return segment.collectionID == nil
        case .collection(let id): return segment.collectionID == id
        }
    }
    func title(in config: AppConfig) -> String {
        switch self {
        case .all: return "全部片段"
        case .unfiled: return "未分类"
        case .collection(let id): return config.collections.first { $0.id == id }?.name ?? "收藏夹"
        }
    }
}

/// A queue item is a small snapshot, not a copy of the video, subtitles or credentials.
struct FavoriteEntry: Identifiable, Equatable {
    let videoID: UUID
    let reference: MediaReference
    var segment: Segment
    var id: UUID { segment.id }
    var name: String { segment.displayName(video: reference) }
}

extension AppConfig {
    func favorites(scope: FavoriteScope = .all, query: String = "", sort: FavoriteSort = .manual) -> [FavoriteEntry] {
        let all = videos.flatMap { video in
            video.segments.map { FavoriteEntry(videoID: video.id, reference: video.reference, segment: $0) }
        }
        // A single global ordering is shared by all folder views. Missing entries retain storage order.
        var byID = [UUID: FavoriteEntry]()
        for entry in all { byID[entry.id] = entry }
        var ordered = segmentOrder.compactMap { byID.removeValue(forKey: $0) }
        ordered += all.filter { byID.removeValue(forKey: $0.id) != nil }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        ordered = ordered.filter { scope.includes($0.segment) && (term.isEmpty || $0.name.localizedStandardContains(term) || $0.reference.path.localizedStandardContains(term)) }
        guard sort != .manual else { return ordered }
        return ordered.sorted { a, b in
            switch sort {
            case .manual: break
            case .name:
                let comparison = a.name.localizedStandardCompare(b.name)
                if comparison != .orderedSame { return comparison == .orderedAscending }
            case .video:
                let comparison = a.reference.name.localizedStandardCompare(b.reference.name)
                if comparison != .orderedSame { return comparison == .orderedAscending }
                if a.segment.start != b.segment.start { return a.segment.start < b.segment.start }
            case .start:
                if a.segment.start != b.segment.start { return a.segment.start < b.segment.start }
            }
            return a.id.uuidString < b.id.uuidString
        }
    }

    mutating func saveSegment(videoID: UUID, segment: Segment, duration: Double? = nil) throws {
        guard let index = videos.firstIndex(where: { $0.id == videoID }) else { throw AppFailure("找不到所属视频。") }
        var value = segment
        value.title = value.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let videoDuration = duration ?? videos[index].duration
        guard value.isValid, videoDuration <= 0 || ABRange(start: value.start, end: value.end).isValid(duration: videoDuration) else {
            throw AppFailure("请输入有效的区间、播放速度和循环次数。")
        }
        if let collection = value.collectionID, !collections.contains(where: { $0.id == collection }) { throw AppFailure("找不到收藏夹。") }
        if let existing = videos[index].segments.firstIndex(where: { $0.id == value.id }) {
            value.number = videos[index].segments[existing].number
            videos[index].segments[existing] = value
        } else {
            guard !videos.contains(where: { $0.segments.contains(where: { $0.id == value.id }) }) else { throw AppFailure("片段 ID 重复。") }
            let highest = videos[index].segments.map(\.number).max() ?? 0
            guard highest < Int.max - 1 else { throw AppFailure("片段编号超出范围。") }
            let next = max(videos[index].nextSegmentNumber, highest + 1)
            guard next < Int.max else { throw AppFailure("片段编号超出范围。") }
            value.number = next
            videos[index].nextSegmentNumber = next + 1
            // Normalize before appending so new favorites always go to the end.
            segmentOrder = favorites().map(\.id)
            videos[index].segments.append(value)
            segmentOrder.append(value.id)
        }
    }

    mutating func deleteSegment(_ id: UUID) {
        for i in videos.indices { videos[i].segments.removeAll { $0.id == id } }
        segmentOrder.removeAll { $0 == id }
    }

    mutating func moveSegment(_ id: UUID, to collectionID: UUID?) throws {
        if let collectionID, !collections.contains(where: { $0.id == collectionID }) { throw AppFailure("找不到收藏夹。") }
        guard let video = videos.firstIndex(where: { $0.segments.contains(where: { $0.id == id }) }),
              let index = videos[video].segments.firstIndex(where: { $0.id == id }) else { throw AppFailure("片段已不存在。") }
        videos[video].segments[index].collectionID = collectionID
    }

    mutating func saveCollection(_ collection: SegmentCollection) throws {
        var value = collection
        value.name = value.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.name.isEmpty else { throw AppFailure("请输入收藏夹名称。") }
        let id = value.id, name = value.name
        guard !collections.contains(where: { $0.id != id && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
            throw AppFailure("已经有同名收藏夹。")
        }
        if let index = collections.firstIndex(where: { $0.id == id }) { collections[index] = value }
        else { collections.append(value) }
    }

    mutating func deleteCollection(_ id: UUID) {
        collections.removeAll { $0.id == id }
        for i in videos.indices {
            for j in videos[i].segments.indices where videos[i].segments[j].collectionID == id {
                videos[i].segments[j].collectionID = nil
            }
        }
    }

    /// Reorder a visible subset in the slots it already occupied, keeping hidden entries in place.
    mutating func reorderFavorites(_ ids: [UUID]) {
        let current = favorites().map(\.id)
        let chosen = Set(ids)
        guard chosen.count == ids.count, chosen.isSubset(of: Set(current)) else { return }
        var iterator = ids.makeIterator()
        segmentOrder = current.map { chosen.contains($0) ? (iterator.next() ?? $0) : $0 }
    }

    mutating func relinkLocal(videoID: UUID, reference: MediaReference, bookmark: Data) throws {
        guard case .local = reference, let i = videos.firstIndex(where: { $0.id == videoID }),
              case .local = videos[i].reference else { throw AppFailure("请选择本地视频记录。") }
        guard !videos.contains(where: { $0.id != videoID && $0.reference == reference }) else {
            throw AppFailure("这个文件已关联其他视频记录。")
        }
        videos[i].reference = reference
        videos[i].bookmark = bookmark
    }
}
