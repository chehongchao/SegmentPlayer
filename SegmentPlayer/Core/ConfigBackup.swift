import Foundation

/// One portable JSON format for manual export and iCloud. Only the chosen scope is encoded.
struct ConfigBackup: Equatable {
    enum Scope: String, Codable, CaseIterable, Identifiable {
        case connections, full
        var id: Self { self }
        var title: String { self == .connections ? "连接数据" : "全部数据" }
        var filename: String { self == .connections ? "connections" : "backup" }
    }

    let scope: Scope
    let snapshot: ConfigSnapshot

    private init(scope: Scope, snapshot: ConfigSnapshot) {
        self.scope = scope
        self.snapshot = snapshot
    }

    private struct Document: Codable {
        let scope: Scope
        let modifiedAt: Date?
        let servers: [SMBServer]?
        let config: AppConfig?
        let passwords: [String: String]
    }

    static func encode(_ snapshot: ConfigSnapshot, scope: Scope) throws -> Data {
        try snapshot.validatePasswords()
        if scope == .full { try validate(snapshot.config) }
        else { for server in snapshot.config.servers { _ = try server.normalized() } }
        let document = Document(scope: scope, modifiedAt: snapshot.modifiedAt,
            servers: scope == .connections ? snapshot.config.servers : nil,
            config: scope == .full ? snapshot.config.portableCopy() : nil,
            passwords: Dictionary(uniqueKeysWithValues: snapshot.passwords.map { ($0.key.uuidString, $0.value) }))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(document)
    }

    static func decode(_ data: Data) throws -> Self {
        let document = try JSONDecoder().decode(Document.self, from: data)
        var config: AppConfig
        switch document.scope {
        case .connections:
            guard let servers = document.servers, document.config == nil else { throw AppFailure("连接备份格式无效。") }
            config = AppConfig(servers: servers)
        case .full:
            guard let full = document.config, document.servers == nil else { throw AppFailure("完整备份格式无效。") }
            config = full.portableCopy()
        }
        config.servers = try config.servers.map { try $0.normalized() }
        var passwords: [UUID: String] = [:]
        for (key, value) in document.passwords {
            guard let id = UUID(uuidString: key), passwords.updateValue(value, forKey: id) == nil else {
                throw AppFailure("备份中的密码标识无效。")
            }
        }
        let snapshot = ConfigSnapshot(config: config, passwords: passwords, modifiedAt: document.modifiedAt)
        try snapshot.validatePasswords()
        if document.scope == .full {
            try validate(config)
            config.segmentOrder = config.favorites().map(\.id)
        }
        return Self(scope: document.scope, snapshot: ConfigSnapshot(config: config, passwords: passwords, modifiedAt: document.modifiedAt))
    }

    /// Connection imports upsert by UUID; unrelated servers and all library data stay intact.
    /// Full imports replace portable data; only matching local device authorizations survive.
    func restoring(over current: ConfigSnapshot) -> ConfigSnapshot {
        switch scope {
        case .connections:
            var next = current
            for server in snapshot.config.servers {
                next.config.upsert(server)
                next.passwords[server.id] = snapshot.passwords[server.id]
            }
            return next
        case .full:
            var next = snapshot
            for i in next.config.videos.indices {
                let reference = next.config.videos[i].reference
                if case .local = reference {
                    next.config.videos[i].bookmark = current.config.video(reference)?.bookmark
                }
            }
            return next
        }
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
              config.settings.subtitleVerticalPosition.map({ SubtitlePlacement.range.contains($0) }) ?? true,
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
                guard track.offset.isFinite, abs(track.offset) <= 60, (track.style.verticalPosition.map { (0...1).contains($0) } ?? true), (12...48).contains(track.style.size),
                      track.cues.allSatisfy({ $0.start.isFinite && $0.end.isFinite && $0.start >= 0 && $0.end > $0.start }) else {
                    throw AppFailure("备份中的字幕数据无效：\(track.name)")
                }
            }
        }
    }
}
