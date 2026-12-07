import Foundation

/// A single, portable configuration document. It contains business data only.
enum ConfigBackup {
    static func encode(_ config: AppConfig) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(config.portableCopy())
    }

    static func decode(_ data: Data) throws -> AppConfig {
        let decoder = JSONDecoder()
        var config = try decoder.decode(AppConfig.self, from: data).portableCopy()
        try validate(config)
        config.segmentOrder = config.favorites().map(\.id)
        return config
    }

    static func validate(_ config: AppConfig) throws {
        func unique<T: Hashable>(_ values: [T]) -> Bool { Set(values).count == values.count }
        let serverIDs = Set(config.servers.map(\.id))
        let collectionIDs = Set(config.collections.map(\.id))
        let segments = config.videos.flatMap(\.segments)
        guard unique(config.servers.map(\.id)), unique(config.collections.map(\.id)), unique(config.videos.map(\.id)),
              unique(config.videos.map(\.reference)), unique(segments.map(\.id)), unique(config.segmentOrder),
              Set(config.segmentOrder).isSubset(of: Set(segments.map(\.id))) else { throw AppFailure("备份包含重复或无效的数据标识。") }
        for server in config.servers { _ = try server.normalized() }
        guard config.collections.allSatisfy({ !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              (0.25...3).contains(config.settings.playbackSpeed), (12...48).contains(config.settings.subtitleSize),
              (1...120).contains(config.settings.seekInterval),
              config.settings.controlHideSeconds.map({ (2...15).contains($0) }) ?? true,
              config.settings.networkCacheSeconds.map({ (1...30).contains($0) }) ?? true else { throw AppFailure("备份中的收藏夹或播放器设置无效。") }
        func validRemote(_ reference: MediaReference) -> Bool {
            guard case let .smb(id, share, path) = reference else { return !reference.path.isEmpty }
            return serverIDs.contains(id) && SMBPath.isComponent(share) && !path.isEmpty && (try? SMBPath.canonical(path)) == path
        }
        if let last = config.lastDirectory {
            guard serverIDs.contains(last.serverID), SMBPath.isComponent(last.share), (try? SMBPath.canonical(last.path)) == last.path else {
                throw AppFailure("备份中的目录位置无效。")
            }
        }
        for video in config.videos {
            guard validRemote(video.reference), MediaKind.classify(video.reference.name) == .video,
                  video.position.isFinite, video.position >= 0, video.duration.isFinite, video.duration >= 0,
                  video.coverTime.map({ $0.isFinite && $0 >= 0 && $0 <= Double(Int32.max) / 1000 }) ?? true,
                  video.fileSize.map({ $0 >= 0 }) ?? true,
                  video.completedAt == nil || video.isWatched,
                  video.nextSegmentNumber > 0, video.nextSegmentNumber < Int.max,
                  unique(video.segments.map(\.number)),
                  video.segments.allSatisfy({ $0.isValid && $0.number < Int.max && ($0.collectionID.map(collectionIDs.contains) ?? true) }),
                  unique(video.subtitles.map(\.id)),
                  video.subtitles.filter(\.enabled).count + (video.embeddedSubtitleID >= 0 ? 1 : 0) <= 2,
                  video.embeddedSubtitleDelay.isFinite, abs(video.embeddedSubtitleDelay) <= 60 else {
                throw AppFailure("备份中的视频或精选数据无效：\(video.reference.name)")
            }
            for track in video.subtitles {
                guard track.offset.isFinite, abs(track.offset) <= 60, (0...1).contains(track.style.verticalPosition), (12...48).contains(track.style.size),
                      track.cues.allSatisfy({ $0.start.isFinite && $0.end.isFinite && $0.start >= 0 && $0.end > $0.start }) else {
                    throw AppFailure("备份中的字幕数据无效：\(track.name)")
                }
            }
        }
    }
}
