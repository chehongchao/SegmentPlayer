import Foundation
import Observation

struct PreparedPlayback {
    let record: VideoRecord
    let request: PlaybackRequest
    var localAccess: URL? = nil
}

/// One playback presentation. The engine renders video, the subtitle session manages
/// tracks, and the interval scheduler decides when to seek. Persistent records stay in ConfigStore.
@MainActor @Observable
final class PlaybackSession: Identifiable {
    let id = UUID()
    let engine = VLCPlayerEngine()
    private(set) var subtitles: SubtitleSession
    private(set) var record: VideoRecord
    private(set) var mediaRevision = UUID()
    private(set) var queue: SegmentQueue?
    private(set) var queueFinished = false
    @ObservationIgnored private let resolve: @MainActor (MediaReference) throws -> PreparedPlayback
    @ObservationIgnored private var pendingStarted: Date?
    private(set) var abStart: Double?
    private(set) var abEnd: Double?
    private(set) var loop = ABLoop()
    private(set) var playingSegmentID: UUID?
    private(set) var orientation: PlayerOrientation
    private(set) var savingCover = false
    var errorMessage: String?
    @ObservationIgnored private let store: ConfigStore
    @ObservationIgnored private let coverLoader: VideoCoverLoader
    @ObservationIgnored private var lastRecordedPlayed = 0.0
    @ObservationIgnored private var ordinaryEndRecorded = false
    @ObservationIgnored private var endHandled = false
    @ObservationIgnored private var request: PlaybackRequest
    @ObservationIgnored private var localAccess: URL?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var lastSaved = Date()
    @ObservationIgnored private var pendingInitialSegment: Segment?
    @ObservationIgnored private var loopSeekStarted: Date?

    init(media: PreparedPlayback, store: ConfigStore, coverLoader: VideoCoverLoader, initialSegment: Segment? = nil,
         queue: SegmentQueue? = nil, resolve: @escaping @MainActor (MediaReference) throws -> PreparedPlayback) {
        self.record = media.record
        self.request = media.request
        self.store = store
        self.coverLoader = coverLoader
        self.localAccess = media.localAccess
        self.queue = queue
        self.resolve = resolve
        self.orientation = store.config.settings.orientation
        self.pendingInitialSegment = initialSegment
        self.subtitles = SubtitleSession(record: media.record, store: store, localURL: media.request.url.isFileURL ? media.request.url : nil)
    }
    var preferences: Preferences { store.config.settings }
    var savedSegments: [Segment] { store.config.videos.first { $0.id == record.id }?.segments ?? [] }
    var collections: [SegmentCollection] { store.config.collections }
    var nextSegmentNumber: Int { store.config.videos.first { $0.id == record.id }?.nextSegmentNumber ?? 1 }
    var activeRange: ABRange? {
        guard let abStart, let abEnd else { return nil }
        return ABRange(start: abStart, end: abEnd)
    }
    var activeSegmentName: String? {
        if let queue { return queue.current.name }
        return savedSegments.first { $0.id == playingSegmentID }?.displayName(video: record.reference)
    }
    func start() {
        guard !started, !closed else { return }
        started = true
        openMedia()
    }
    private func openMedia() {
        lastRecordedPlayed = 0
        ordinaryEndRecorded = false
        endHandled = false
        lastSaved = Date()
        if let segment = pendingInitialSegment {
            request.resumeAt = 0
            request.speed = segment.speed
            pendingStarted = Date()
        }
        request.subtitlePosition = preferences.subtitlePosition
        engine.open(request, audioID: record.audioTrackID, subtitleID: subtitles.embeddedID, subtitleDelay: subtitles.embeddedDelay)
    }
    func tick() {
        guard started, !closed else { return }
        engine.sample()
        persistConfirmedAudio()
        if engine.status == .failed {
            if queue != nil || loop.range != nil || pendingInitialSegment != nil { stopLoop() }
            return
        }
        if let segment = pendingInitialSegment {
            if !engine.wantsPlayback && engine.status != .ended { pendingStarted = nil; return }
            if pendingStarted == nil { pendingStarted = Date() }
            if engine.ready, engine.seekable, engine.duration > 0, !engine.seeking {
                pendingInitialSegment = nil
                pendingStarted = nil
                do { try beginSegment(segment, keepQueue: queue != nil) }
                catch { failSegment(error) }
            } else if let pendingStarted, Date().timeIntervalSince(pendingStarted) > 45 {
                pendingInitialSegment = nil
                failSegment(AppFailure("视频无法定位到精选片段。"))
            }
            return
        }
        // Persist the first confirmed viewing without waiting for the five-second checkpoint.
        if engine.ready && !engine.seeking && engine.playedSeconds >= 2 && lastRecordedPlayed < 2 { checkpoint() }
        if engine.status == .ended && !endHandled {
            endHandled = true
            if loop.range == nil && queue == nil && !queueFinished && engine.playedSeconds >= 2 {
                ordinaryEndRecorded = true
                checkpoint()
            }
        }
        if engine.ready {
            var nextLoop = loop
            let target = nextLoop.nextSeek(position: engine.position, playing: engine.wantsPlayback && engine.status == .playing,
                                           seeking: engine.seeking, ended: engine.status == .ended)
            let passFinished = nextLoop.completed > loop.completed
            if nextLoop != loop { loop = nextLoop }
            if passFinished, let queue, queue.shouldAdvance(completedPasses: loop.completed) {
                advanceQueue()
                return
            }
            if !loop.waitingForSeek { loopSeekStarted = nil }
            if let target {
                loopSeekStarted = Date()
                if engine.status == .ended { restart(at: target) }
                else { engine.seek(to: target) }
            } else if loop.waitingForSeek, !engine.seeking, engine.status == .playing,
                      let since = loopSeekStarted, Date().timeIntervalSince(since) > 4 {
                failSegment(AppFailure("无法定位到循环起点，请检查网络连接或扩大 A-B 区间。"))
            }
        }
        if engine.ready && Date().timeIntervalSince(lastSaved) >= 5 { checkpoint() }
    }
    func togglePlayback() {
        if queueFinished {
            stopLoop()
            if engine.status == .ended || engine.status == .idle { restart(at: engine.status == .ended ? 0 : (activeRange?.end ?? record.position)) } else { engine.play() }
            return
        }
        if engine.status == .ended {
            if let range = loop.range { restart(at: range.start) }
            else { restart(at: 0) }
        } else {
            engine.toggle()
            if !engine.wantsPlayback { checkpoint() }
        }
    }
    func seek(to time: Double) {
        guard time.isFinite else { return }
        if queueFinished || pendingInitialSegment != nil { stopLoop() }
        if let range = loop.range {
            if range.contains(time) { loop.didSeek(); loopSeekStarted = Date() }
            else { stopLoop() }
        }
        if engine.status == .ended { restart(at: time) }
        else { engine.seek(to: time) }
    }
    func jump(_ seconds: Double) { seek(to: min(engine.duration, max(0, engine.position + seconds))) }
    private func restart(at position: Double) {
        checkpoint()
        lastRecordedPlayed = 0
        ordinaryEndRecorded = false
        endHandled = false
        lastSaved = Date()
        var next = request
        next.resumeAt = position
        next.speed = engine.speed
        next.aspect = engine.aspect
        next.subtitlePosition = preferences.subtitlePosition
        let audio = record.audioTrackID ?? engine.audioID
        engine.open(next, audioID: audio, subtitleID: subtitles.embeddedID, subtitleDelay: subtitles.embeddedDelay)
    }
    func setSpeed(_ value: Double) { engine.setSpeed(value) }
    func setAspect(_ value: VideoAspect) {
        engine.setAspect(value)
        store.update { $0.settings.aspect = value }
    }
    func setOrientation(_ value: PlayerOrientation) {
        // In-player rotation is temporary. Settings controls the next session's default.
        orientation = value
    }
    func selectAudio(_ id: Int32) {
        persistConfirmedAudio()
        engine.selectAudio(id)
    }
    private func persistConfirmedAudio() {
        guard let result = engine.audioSelectionResult, result.confirmed, result.request.userInitiated,
              record.audioTrackID != result.request.id else { return }
        let id = result.request.id
        record.audioTrackID = id
        store.update { $0.updateVideo(record.id) { $0.audioTrackID = id } }
    }
    func synchronizeSubtitles() {
        engine.selectSubtitle(subtitles.embeddedID)
        engine.setSubtitleDelay(subtitles.embeddedDelay)
    }

    func markA() {
        guard engine.ready, engine.duration > 0 else { errorMessage = "视频尚未就绪，无法标记区间。"; return }
        stopLoop()
        let time = min(engine.duration, max(0, engine.position))
        abStart = time
        if let abEnd, abEnd <= time { self.abEnd = nil }
    }
    func markB() {
        guard engine.ready, engine.duration > 0 else { errorMessage = "视频尚未就绪，无法标记区间。"; return }
        let time = min(engine.duration, max(0, engine.position))
        guard let abStart, time - abStart >= 0.2 - 0.000001 else {
            errorMessage = "请先设置 A 点，B 点至少在 A 点之后 0.2 秒。"
            return
        }
        stopLoop()
        abEnd = time
    }
    func setRange(_ range: ABRange) throws {
        guard range.isValid(duration: engine.duration) else { throw AppFailure("区间必须位于视频时长内，且至少为 0.2 秒。") }
        stopLoop()
        abStart = range.start
        abEnd = min(range.end, engine.duration)
    }
    func clearRange() {
        stopLoop()
        abStart = nil
        abEnd = nil
    }
    func startLoop() throws {
        guard let range = activeRange, range.isValid(duration: engine.duration), engine.seekable else {
            throw AppFailure("请先设置有效的 A-B 区间，视频必须支持进度定位。")
        }
        loop.start(range)
        loopSeekStarted = Date()
        if engine.status == .ended { restart(at: range.start) }
        else {
            engine.seek(to: range.start)
            if !engine.wantsPlayback { engine.play() }
        }
    }
    func stopLoop() {
        queue = nil
        queueFinished = false
        pendingInitialSegment = nil
        pendingStarted = nil
        resetInterval()
    }
    private func resetInterval() {
        loop.stop()
        loopSeekStarted = nil
        playingSegmentID = nil
    }
    func saveSegment(_ segment: Segment) throws {
        guard segment.isValid, ABRange(start: segment.start, end: segment.end).isValid(duration: engine.duration) else {
            throw AppFailure("请输入有效的片段时间、速度和循环次数。")
        }
        var config = store.config
        try config.saveSegment(videoID: record.id, segment: segment, duration: engine.duration)
        try store.replace(config)
        if playingSegmentID == segment.id || queue?.entries.contains(where: { $0.id == segment.id }) == true { stopLoop() }
    }
    func deleteSegment(_ id: UUID) {
        if playingSegmentID == id || queue?.entries.contains(where: { $0.id == id }) == true { stopLoop() }
        store.update { $0.deleteSegment(id) }
    }
    func playSegment(_ segment: Segment) throws {
        try beginSegment(segment, keepQueue: false)
    }
    private func beginSegment(_ segment: Segment, keepQueue: Bool) throws {
        guard segment.isValid, ABRange(start: segment.start, end: segment.end).isValid(duration: engine.duration), engine.seekable else {
            throw AppFailure("片段区间超出当前视频时长，或视频无法定位。")
        }
        if !keepQueue { stopLoop() } else { resetInterval() }
        abStart = segment.start
        abEnd = min(segment.end, engine.duration)
        engine.setSpeed(segment.speed)
        try startLoop()
        playingSegmentID = segment.id
    }

    func selectQueueItem(_ index: Int) {
        guard var next = queue, let entry = next.select(index) else { return }
        queue = next
        transition(to: entry)
    }
    func nextQueueItem() { advanceQueue() }
    private func advanceQueue() {
        guard var next = queue else { return }
        if let entry = next.advance() {
            queue = next
            transition(to: entry)
        } else {
            let end = loop.range?.end ?? engine.position
            stopLoop()
            queueFinished = true
            if engine.ready {
                engine.pause()
                if engine.status != .ended { engine.seek(to: end) }
            } else { engine.stop() }
            checkpoint()
        }
    }
    private func transition(to entry: FavoriteEntry) {
        resetInterval()
        pendingInitialSegment = nil
        pendingStarted = nil
        queueFinished = false
        do {
            if entry.videoID == record.id, engine.ready, engine.seekable, engine.duration > 0 {
                try beginSegment(entry.segment, keepQueue: true)
                return
            }
            checkpoint()
            let media = try resolve(entry.reference)
            subtitles.close()
            engine.stop()
            if let localAccess { localAccess.stopAccessingSecurityScopedResource() }
            record = media.record
            request = media.request
            localAccess = media.localAccess
            subtitles = SubtitleSession(record: record, store: store, localURL: request.url.isFileURL ? request.url : nil)
            abStart = nil; abEnd = nil
            lastSaved = Date()
            pendingInitialSegment = entry.segment
            mediaRevision = UUID()
            openMedia()
        } catch { failSegment(error) }
    }
    private func failSegment(_ error: Error) {
        stopLoop()
        engine.pause()
        errorMessage = error.localizedDescription
    }
    /// Record actual playback, never just opening a file or generating a thumbnail.
    func checkpoint() {
        persistConfirmedAudio()
        guard engine.ready, !engine.seeking, pendingInitialSegment == nil else { return }
        let duration = engine.duration
        let played = engine.playedSeconds
        // Avoid overwriting a previous resume position while still opening or positioning.
        guard played > 0 || ordinaryEndRecorded else { return }
        let position = ordinaryEndRecorded ? 0 : min(max(0, engine.position), max(0, duration - (engine.status == .ended ? 0.5 : 0)))
        guard position.isFinite, duration.isFinite, duration > 0 else { return }
        let now = Date()
        store.update { config in
            config.updateVideo(record.id) {
                $0.position = position
                $0.duration = duration
                if ordinaryEndRecorded && (!($0.isCompleted) || played > lastRecordedPlayed) { $0.markCompleted(at: now) }
                else if played >= 2 && played > lastRecordedPlayed { $0.markWatched(at: now) }
            }
        }
        lastRecordedPlayed = max(lastRecordedPlayed, played)
        lastSaved = now
    }

    func setCurrentCover() async throws {
        guard !savingCover, engine.hasFrame else { throw AppFailure("请等待视频画面就绪。") }
        savingCover = true
        defer { savingCover = false }
        let token = mediaRevision
        let videoID = record.id
        let time = engine.position
        let duration = engine.duration
        let image = try await engine.captureFrame()
        guard !closed, mediaRevision == token else { throw CancellationError() }
        var next = store.config
        next.updateVideo(videoID) {
            $0.setCover(at: max(0, time))
            if duration > 0 { $0.duration = duration }
        }
        guard let updated = next.videos.first(where: { $0.id == videoID }) else { throw AppFailure("视频记录已不存在。") }
        try await coverLoader.saveSnapshot(image, key: VideoCoverKey(item: updated.mediaItem, record: updated))
        guard !closed, mediaRevision == token else { throw CancellationError() }
        // The disk write suspended; merge only the cover into the latest live configuration.
        store.update { $0.updateVideo(videoID) { $0.coverTime = updated.coverTime; $0.coverRevision = updated.coverRevision; $0.duration = updated.duration } }
    }
    func beginClose() {
        guard !closed else { return }
        checkpoint()
        closed = true
        started = false
        subtitles.close()
        engine.beginShutdown()
    }
    func finishClose() async {
        beginClose()
        await engine.finishShutdown()
        if let localAccess { localAccess.stopAccessingSecurityScopedResource() }
        localAccess = nil
    }
}
