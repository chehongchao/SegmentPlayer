import Foundation
import Observation

enum MediaPresentation: Identifiable {
    case video(PlaybackSession)
    case images(ImageGallery)

    var id: UUID {
        switch self {
        case .video(let session): return session.id
        case .images(let gallery): return gallery.id
        }
    }
}

@MainActor @Observable
final class AppState {
    let store: ConfigStore
    let cloud: CloudBackup

    init() {
        let store = ConfigStore()
        self.store = store
        cloud = CloudBackup(store: store)
    }
    let imageLoader = ImageLoader()
    let coverLoader = VideoCoverLoader()
    private(set) var presentation: MediaPresentation?
    var errorMessage: String?
    @ObservationIgnored private var retiringCount = 0

    /// Restored server addresses or media references can reuse IDs; invalidate old previews.
    func refreshAfterRestore() async {
        await imageLoader.clear()
        do { try await coverLoader.clear() }
        catch { errorMessage = "清除旧封面缓存失败：\(error.localizedDescription)" }
    }

    func client(for id: UUID) throws -> SMBClient {
        guard let server = store.config.server(id) else { throw AppFailure("找不到此服务器，请重新添加。") }
        return SMBClient(server: server, password: store.password(for: id))
    }

    func open(_ reference: MediaReference, segment: Segment? = nil, item: MediaItem? = nil, fromStart: Bool = false) {
        do { try present(prepare(reference, item: item, fromStart: fromStart), segment: segment) }
        catch { errorMessage = error.localizedDescription }
    }

    func playFavorites(_ entries: [FavoriteEntry], mode: SegmentQueueMode) {
        guard let queue = SegmentQueue(entries: entries, mode: mode) else { return }
        do { try present(prepare(queue.current.reference), segment: queue.current.segment, queue: queue) }
        catch { errorMessage = error.localizedDescription }
    }

    func importLocal(_ url: URL) {
        let reference = MediaReference.local(path: url.standardizedFileURL.path)
        switch MediaKind.classify(url.lastPathComponent) {
        case .video:
            do { try present(prepareLocal(url, reference: reference)) }
            catch { errorMessage = error.localizedDescription }
        case .image:
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let item = MediaItem(reference: reference, kind: .image, size: values?.fileSize.map { Int64($0) }, modified: values?.contentModificationDate)
            openGallery([item], startingAt: reference, localURL: url)
        default: errorMessage = "请选择支持的视频或图片文件。"
        }
    }

    private func present(_ media: PreparedPlayback, segment: Segment? = nil, queue: SegmentQueue? = nil) {
        closeMedia()
        coverLoader.setSuspended(true)
        presentation = .video(PlaybackSession(media: media, store: store, coverLoader: coverLoader, initialSegment: segment, queue: queue, resolve: { [weak self] reference in
            guard let self else { throw AppFailure("播放器已关闭。") }
            return try self.prepare(reference)
        }))
    }

    func openGallery(_ items: [MediaItem], startingAt reference: MediaReference, localURL: URL? = nil) {
        guard let gallery = ImageGallery(items: items, startingAt: reference, localURL: localURL) else { return }
        closeMedia()
        coverLoader.setSuspended(true)
        presentation = .images(gallery)
    }

    func loadImage(_ item: MediaItem, rendition: ImageRendition, localURL: URL? = nil, priority: Bool = false) async throws -> DecodedImage {
        let source: ImageLoader.Source
        switch item.reference {
        case .smb(let id, _, _): source = .smb(try client(for: id))
        case .local(let path): source = .local(localURL ?? URL(fileURLWithPath: path))
        }
        return try await imageLoader.load(item, rendition: rendition, source: source, priority: priority)
    }

    /// Uses the same SMB credentials as playback without touching the watching history.
    func coverSource(_ reference: MediaReference) throws -> (PlaybackRequest, URL?) {
        switch reference {
        case let .smb(serverID, share, path):
            let client = try client(for: serverID)
            let url = try client.server.mediaURL(share: share, path: path)
            return (PlaybackRequest(url: url, smbServer: client.server, password: client.password, cacheSeconds: store.config.settings.cacheSeconds), nil)
        case .local:
            guard let bookmark = store.config.video(reference)?.bookmark else { throw AppFailure("本地视频需要重新关联。") }
            var stale = false
            let url = try URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
            let accessed = url.startAccessingSecurityScopedResource()
            guard FileManager.default.isReadableFile(atPath: url.path) else {
                if accessed { url.stopAccessingSecurityScopedResource() }
                throw AppFailure("无法读取本地视频。")
            }
            return (PlaybackRequest(url: url), accessed ? url : nil)
        }
    }

    /// Store signatures only for existing records, not every file seen in a directory.
    func updateVideoMetadata(_ entries: [MediaItem]) {
        let items = Dictionary(entries.filter { $0.kind == .video }.map { ($0.reference, $0) }, uniquingKeysWith: { _, new in new })
        store.update { config in
            for i in config.videos.indices {
                if let item = items[config.videos[i].reference] { config.videos[i].updateMetadata(item) }
            }
        }
    }
    func markVideo(_ item: MediaItem, completed: Bool) {
        store.update { config in
            let id = config.rememberVideo(item.reference)
            config.updateVideo(id) {
                $0.updateMetadata(item)
                if completed { $0.markCompleted(at: Date(), recordPlayback: false) }
                else { $0.markUnwatched() }
            }
        }
    }
    func regenerateCover(_ item: MediaItem) {
        store.update { config in
            let id = config.rememberVideo(item.reference)
            config.updateVideo(id) { $0.updateMetadata(item); $0.setCover(at: nil) }
        }
    }

    private func prepare(_ reference: MediaReference, item: MediaItem? = nil, fromStart: Bool = false) throws -> PreparedPlayback {
        switch reference {
        case let .smb(serverID, share, path):
            let client = try client(for: serverID)
            let url = try client.server.mediaURL(share: share, path: path)
            let record = try store.rememberVideo(reference, item: item)
            return PreparedPlayback(record: record,
                request: PlaybackRequest(url: url, smbServer: client.server, password: client.password,
                    resumeAt: fromStart ? 0 : record.position, speed: store.config.settings.playbackSpeed, aspect: store.config.settings.aspect, cacheSeconds: store.config.settings.cacheSeconds))
        case .local:
            guard let bookmark = store.config.video(reference)?.bookmark else { throw AppFailure("请在最近播放或精选片段的菜单中重新关联本地视频。") }
            var stale = false
            let url = try URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
            return try prepareLocal(url, reference: reference, fromStart: fromStart)
        }
    }

    private func prepareLocal(_ url: URL, reference: MediaReference, fromStart: Bool = false) throws -> PreparedPlayback {
        guard MediaKind.classify(url.lastPathComponent) == .video else { throw AppFailure("请选择视频文件。") }
        let accessed = url.startAccessingSecurityScopedResource()
        do {
            guard FileManager.default.isReadableFile(atPath: url.path) else { throw AppFailure("无法读取所选文件。") }
            let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let item = MediaItem(reference: reference, kind: .video, size: values?.fileSize.map { Int64($0) }, modified: values?.contentModificationDate)
            let record = try store.rememberVideo(reference, bookmark: bookmark, item: item)
            return PreparedPlayback(record: record,
                request: PlaybackRequest(url: url, resumeAt: fromStart ? 0 : record.position, speed: store.config.settings.playbackSpeed, aspect: store.config.settings.aspect),
                localAccess: accessed ? url : nil)
        } catch {
            if accessed { url.stopAccessingSecurityScopedResource() }
            throw error
        }
    }

    func relinkLocal(videoID: UUID, url: URL) throws {
        guard MediaKind.classify(url.lastPathComponent) == .video else { throw AppFailure("请选择视频文件。") }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard FileManager.default.isReadableFile(atPath: url.path) else { throw AppFailure("无法读取所选文件。") }
        let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        var config = store.config
        let reference = MediaReference.local(path: url.standardizedFileURL.path)
        try config.relinkLocal(videoID: videoID, reference: reference, bookmark: bookmark)
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        config.updateVideo(videoID) {
            $0.fileSize = values?.fileSize.map { Int64($0) }
            $0.fileModified = values?.contentModificationDate
        }
        try store.replace(config)
    }

    func closeMedia() {
        guard let current = presentation else { return }
        presentation = nil
        if case .video(let session) = current {
            retiringCount += 1
            session.beginClose()
            Task { @MainActor in
                await session.finishClose()
                retiringCount -= 1
                if presentation == nil && retiringCount == 0 { coverLoader.setSuspended(false) }
            }
        } else if retiringCount == 0 { coverLoader.setSuspended(false) }
    }
}
