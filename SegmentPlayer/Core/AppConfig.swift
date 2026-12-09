import Foundation

enum PlayerOrientation: String, Codable, CaseIterable, Identifiable {
    case portrait, landscape, automatic
    var id: Self { self }
    var title: String {
        switch self {
        case .portrait: return "竖屏"
        case .landscape: return "横屏"
        case .automatic: return "自动旋转"
        }
    }
}

enum VideoAspect: String, Codable, CaseIterable, Identifiable {
    case fit, fill, widescreen, standard
    var id: Self { self }
    var title: String {
        switch self {
        case .fit: return "适应屏幕"
        case .fill: return "填满屏幕"
        case .widescreen: return "16:9"
        case .standard: return "4:3"
        }
    }
}

struct Preferences: Codable, Equatable {
    var orientation: PlayerOrientation = .portrait
    var seekInterval: Int = 10
    var playbackSpeed: Double = 1
    var autoHideControls = true
    var subtitleSize: Double = 22
    var subtitleVerticalPosition: Double?
    var subtitlePosition: Double { SubtitlePlacement.normalized(subtitleVerticalPosition ?? SubtitlePlacement.defaultPosition) }
    var aspect: VideoAspect = .fit
    var sort: BrowserSort = .name
    var filter: BrowserFilter = .all
    var favoriteSort: FavoriteSort = .manual
    var browserLayout: BrowserLayout = .list
    var imageOrientation: PlayerOrientation = .portrait
    var watchFilter: WatchFilter?
    var controlHideSeconds: Int?
    var hapticFeedback: Bool?
    var networkCacheSeconds: Int?
    var showNetworkSpeed: Bool?
    var showBufferStatus: Bool?
    var hideDelay: Int { min(15, max(2, controlHideSeconds ?? 5)) }
    var hapticsEnabled: Bool { hapticFeedback ?? true }
    var cacheSeconds: Int { min(30, max(1, networkCacheSeconds ?? 5)) }
    var networkSpeedEnabled: Bool { showNetworkSpeed ?? true }
    var bufferStatusEnabled: Bool { showBufferStatus ?? true }
    var videoWatchFilter: WatchFilter { watchFilter ?? .all }
}

struct VideoRecord: Codable, Identifiable, Equatable {
    var id = UUID()
    var reference: MediaReference
    var bookmark: Data?
    var position: Double = 0
    var duration: Double = 0
    var lastPlayed: Date?
    // Opening a file does not prove that it has been watched.
    var viewed: Bool?
    var completedAt: Date?
    var coverTime: Double?
    var coverRevision: UUID?
    var fileSize: Int64?
    var fileModified: Date?

    var isWatched: Bool { viewed == true }
    var isCompleted: Bool { isWatched && completedAt != nil }
    var progress: Double { isCompleted ? 1 : (duration > 0 ? min(1, max(0, position / duration)) : 0) }
    var mediaItem: MediaItem { MediaItem(reference: reference, kind: .video, size: fileSize, modified: fileModified) }
    var watchDescription: String {
        if isCompleted { return "已看完" }
        if !isWatched { return "未观看" }
        if duration > 0 && position > 0 { return "已播放 \(Int(progress * 100))%" }
        return "已观看"
    }
    mutating func markWatched(at date: Date) { viewed = true; lastPlayed = date }
    mutating func markCompleted(at date: Date, recordPlayback: Bool = true) {
        if recordPlayback { markWatched(at: date) }
        else {
            if !isWatched { lastPlayed = nil }
            viewed = true
        }
        completedAt = date
        position = 0
    }
    mutating func markUnwatched() { viewed = false; lastPlayed = nil; completedAt = nil; position = 0 }
    mutating func setCover(at time: Double?) { coverTime = time; coverRevision = UUID() }
    mutating func updateMetadata(_ item: MediaItem) {
        if let size = item.size { fileSize = size }
        if let modified = item.modified { fileModified = modified }
    }
    var nextSegmentNumber = 1
    var segments: [Segment] = []
    var subtitles: [SubtitleTrack] = []
    var embeddedSubtitleID: Int32 = -1
    var embeddedSubtitleDelay: Double = 0
    var audioTrackID: Int32?
    var subtitleAutoLoaded = false
}

struct AppConfig: Codable, Equatable {
    var settings = Preferences()
    var servers: [SMBServer] = []
    var videos: [VideoRecord] = []
    var collections: [SegmentCollection] = []
    var segmentOrder: [UUID] = []
    var lastDirectory: DirectoryLocation?

    func server(_ id: UUID) -> SMBServer? { servers.first { $0.id == id } }
    func video(_ reference: MediaReference) -> VideoRecord? { videos.first { $0.reference == reference } }

    mutating func upsert(_ server: SMBServer) {
        if let i = servers.firstIndex(where: { $0.id == server.id }) { servers[i] = server }
        else { servers.append(server) }
    }
    mutating func rememberVideo(_ reference: MediaReference, bookmark: Data? = nil) -> UUID {
        if let i = videos.firstIndex(where: { $0.reference == reference }) {
            if let bookmark { videos[i].bookmark = bookmark }
            return videos[i].id
        }
        let record = VideoRecord(reference: reference, bookmark: bookmark)
        videos.append(record)
        return record.id
    }
    mutating func updateVideo(_ id: UUID, _ change: (inout VideoRecord) -> Void) {
        guard let i = videos.firstIndex(where: { $0.id == id }) else { return }
        change(&videos[i])
    }
    /// Applying the global value clears only per-track vertical adjustments.
    /// Colors, fonts, delays and all subtitle content remain intact.
    mutating func applySubtitlePosition(_ value: Double) {
        settings.subtitleVerticalPosition = SubtitlePlacement.normalized(value)
        for i in videos.indices {
            for j in videos[i].subtitles.indices { videos[i].subtitles[j].style.verticalPosition = nil }
        }
    }
    /// Export portable business data, never device-specific security-scoped bookmarks.
    func portableCopy() -> Self {
        var result = self
        for i in result.videos.indices { result.videos[i].bookmark = nil }
        return result
    }
}

/// The entire durable state, including credentials, committed in one local transaction.
/// A nil modification date means no saved user data yet (important for cloud restoration).
struct ConfigSnapshot: Codable, Equatable {
    var config = AppConfig()
    var passwords: [UUID: String] = [:]
    var modifiedAt: Date?

    mutating func alignPasswords() {
        let ids = Set(config.servers.map(\.id))
        passwords = passwords.filter { ids.contains($0.key) }
        for id in ids where passwords[id] == nil { passwords[id] = "" }
    }

    func validatePasswords() throws {
        let ids = config.servers.map(\.id)
        guard Set(ids).count == ids.count, Set(passwords.keys) == Set(ids) else {
            throw AppFailure("服务器标识与密码数据不匹配。")
        }
    }
}
