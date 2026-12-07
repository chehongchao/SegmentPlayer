import AVFoundation
import Foundation
import SwiftUI

@MainActor
final class PlayerModel: ObservableObject {
    enum Mode: String { case normal = "普通播放", single = "单片段循环", sequence = "顺序循环", random = "随机循环" }
    let player = AVPlayer()
    @Published private(set) var library = LibraryData()
    @Published private(set) var currentID: UUID?
    @Published private(set) var duration: Double = 0
    @Published private(set) var position: Double = 0
    @Published private(set) var ready = false
    @Published private(set) var playing = false // desired playback state, including buffering
    @Published private(set) var speed: Double = 1
    @Published private(set) var mode: Mode = .normal
    @Published private(set) var activeID: UUID?
    @Published private(set) var completedRepeats = 0
    @Published private(set) var subtitleLines: [String] = []
    @Published var errorMessage: String?
    @Published var loading = false

    private var activeSegment: Segment?
    private var queue: [Segment] = []
    private var queueIndex = 0
    private var timeObserver: Any?
    private var boundaryObserver: Any?
    private var statusObserver: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var failedObserver: NSObjectProtocol?
    private var scopedURL: URL?
    private var didAccessScope = false
    private var loadToken = UUID()
    private var seekToken = UUID()
    private var seeking = false
    private var lastSaved = Date.distantPast
    private var storageURL: URL?
    private var storageWritable = true

    var current: VideoRecord? { library.videos.first { $0.id == currentID } }
    var segments: [Segment] { current?.segments ?? [] }
    var subtitles: [SubtitleTrack] { current?.subtitles ?? [] }
    var currentName: String { current?.name ?? "未选择视频" }

    init() {
        player.actionAtItemEnd = .pause
        do {
            let dir = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                .appendingPathComponent("SegmentPlayer", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let file = dir.appendingPathComponent("library.json")
            storageURL = file
            if FileManager.default.fileExists(atPath: file.path) {
                let loaded = try JSONDecoder().decode(LibraryData.self, from: Data(contentsOf: file))
                guard loaded.version == 1 else { throw AppFailure("不兼容的资料库版本。") }
                library = loaded
            }
        } catch {
            storageWritable = false
            errorMessage = "资料库读取失败，原文件不会被覆盖。\(error.localizedDescription)"
        }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.04, preferredTimescale: 600), queue: .main) { [weak self] time in
            Task { @MainActor in self?.tick(time.seconds) }
        }
    }

    deinit {
        if let observer = timeObserver { player.removeTimeObserver(observer) }
        if let observer = boundaryObserver { player.removeTimeObserver(observer) }
        if let observer = endObserver { NotificationCenter.default.removeObserver(observer) }
        if let observer = failedObserver { NotificationCenter.default.removeObserver(observer) }
        if didAccessScope { scopedURL?.stopAccessingSecurityScopedResource() }
    }

    func report(_ error: Error) { errorMessage = error.localizedDescription }
    func report(_ message: String) { errorMessage = message }

    private func mutate(_ body: (inout VideoRecord) -> Void) {
        guard let i = library.videos.firstIndex(where: { $0.id == currentID }) else { return }
        body(&library.videos[i])
    }

    private func persist() {
        guard storageWritable, let url = storageURL else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(library).write(to: url, options: .atomic)
            lastSaved = Date()
        } catch {
            lastSaved = Date()
            report("保存失败：\(error.localizedDescription)")
        }
    }

    func checkpoint() {
        if ready && position.isFinite { mutate { $0.position = position } }
        persist()
    }

    private func releaseMedia() {
        checkpoint()
        loadToken = UUID(); seekToken = UUID(); seeking = false
        playing = false; player.pause()
        clearLoop()
        statusObserver?.invalidate(); statusObserver = nil
        if let observer = endObserver { NotificationCenter.default.removeObserver(observer); endObserver = nil }
        if let observer = failedObserver { NotificationCenter.default.removeObserver(observer); failedObserver = nil }
        player.replaceCurrentItem(with: nil)
        if didAccessScope { scopedURL?.stopAccessingSecurityScopedResource() }
        scopedURL = nil; didAccessScope = false
        currentID = nil; ready = false; loading = false; duration = 0; position = 0; subtitleLines = []
        speed = 1
    }

    // Do not copy the video. Persist only its file reference and playback metadata.
    @discardableResult
    func importVideo(_ url: URL, preferredID: UUID? = nil) -> Bool {
        let access = url.startAccessingSecurityScopedResource()
        do {
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
            guard values.isDirectory != true else { throw AppFailure("请选择视频文件，而不是文件夹。") }
            let name = url.lastPathComponent
            let fingerprint = "\(name)|\(values.fileSize ?? -1)"
            if let preferredID, let record = library.videos.first(where: { $0.id == preferredID }), record.fingerprint != fingerprint {
                throw AppFailure("所选文件与原视频的名称或大小不一致。请重新选择原文件，避免把片段关联到其他视频。")
            }
            let bookmark = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            releaseMedia()
            let id: UUID
            if let existing = preferredID ?? library.videos.first(where: { $0.fingerprint == fingerprint })?.id,
               let index = library.videos.firstIndex(where: { $0.id == existing }) {
                id = existing
                if let bookmark { library.videos[index].bookmark = bookmark }
            } else {
                let record = VideoRecord(name: name, fingerprint: fingerprint, bookmark: bookmark)
                library.videos.insert(record, at: 0)
                id = record.id
            }
            currentID = id
            scopedURL = url; didAccessScope = access
            persist()
            loadMedia(url)
            return true
        } catch {
            if access { url.stopAccessingSecurityScopedResource() }
            report(error)
            return false
        }
    }

    // Returns false if a file provider cannot restore the saved permission.
    func reopen(_ record: VideoRecord) -> Bool {
        guard let data = record.bookmark else { return false }
        do {
            var stale = false
            let url = try URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            guard FileManager.default.isReadableFile(atPath: url.path) else { return false }
            return importVideo(url, preferredID: record.id)
        } catch { return false }
    }

    func forget(_ id: UUID) {
        if currentID == id { releaseMedia() }
        library.videos.removeAll { $0.id == id }
        persist()
    }

    private func loadMedia(_ url: URL) {
        loading = true
        let token = UUID(); loadToken = token
        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        player.replaceCurrentItem(with: item)
        statusObserver = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self, self.loadToken == token else { return }
                switch item.status {
                case .readyToPlay: self.finishLoading(item)
                case .failed: self.loadFailed(item.error?.localizedDescription ?? "此视频格式或编码不受支持。")
                default: break
                }
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.ended(token: token) }
        }
        failedObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { [weak self] note in
            let message = (note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription ?? "播放中断。"
            Task { @MainActor in
                guard let self, self.loadToken == token else { return }
                self.pause(); self.report(message)
            }
        }
        Task {
            do {
                let mediaDuration = try await asset.load(.duration)
                let length = mediaDuration.seconds
                guard loadToken == token else { return }
                guard length.isFinite && length > 0 else { loadFailed("无法获取视频时长。第一版仅支持有固定时长的视频文件。"); return }
                duration = length
                finishLoading(item)
            } catch {
                guard loadToken == token else { return }
                loadFailed("无法读取视频：\(error.localizedDescription)\n请尝试 MP4、MOV 或 M4V。")
            }
        }
    }

    private func finishLoading(_ item: AVPlayerItem) {
        guard !ready, loading, duration > 0, item.status == .readyToPlay else { return }
        ready = true; loading = false
        let resume = current?.position ?? 0
        position = resume >= duration - 0.1 ? 0 : min(max(0, resume), duration)
        seekInternal(position, resume: false)
    }

    private func loadFailed(_ message: String) {
        loading = false; ready = false; playing = false; player.pause()
        report(message)
    }

    func play() {
        guard ready else { return }
        if let segment = activeSegment, position < segment.start - 0.05 || position >= segment.end - 0.01 {
            completedRepeats = 0; seekInternal(segment.start, resume: true)
        } else if position >= duration - 0.03 { seekInternal(0, resume: true) }
        else {
            playing = true
            if !seeking { player.playImmediately(atRate: Float(speed)) }
        }
    }

    func pause() { playing = false; player.pause(); checkpoint() }
    func toggle() { playing ? pause() : play() }

    func setSpeed(_ value: Double) {
        speed = min(2, max(0.25, value))
        if playing && !seeking { player.playImmediately(atRate: Float(speed)) }
    }

    func seek(_ time: Double) {
        guard ready else { return }
        // Scrubbing outside a playing segment exits segment mode.
        if let segment = activeSegment, time < segment.start || time >= segment.end { clearLoop() }
        seekInternal(time, resume: playing)
    }

    private func seekInternal(_ time: Double, resume: Bool) {
        guard ready, time.isFinite else { return }
        let target = min(duration, max(0, time))
        let token = UUID(); seekToken = token
        seeking = true; playing = resume; player.pause()
        position = target; refreshSubtitles()
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor in
                guard let self, self.seekToken == token else { return }
                self.seeking = false
                if finished && self.playing { self.player.playImmediately(atRate: Float(self.speed)) }
                else if !finished { self.playing = false }
            }
        }
    }

    private func tick(_ time: Double) {
        guard ready, !seeking, time.isFinite else { return }
        position = min(duration, max(0, time))
        refreshSubtitles()
        if playing, let segment = activeSegment, time >= segment.end { reachedBoundary() }
        if playing && Date().timeIntervalSince(lastSaved) > 8 { checkpoint() }
    }

    private func ended(token: UUID) {
        guard loadToken == token, ready, !seeking else { return }
        if playing && activeSegment != nil { reachedBoundary(); return }
        playing = false; player.pause(); position = duration; checkpoint()
    }

    private func clearBoundary() {
        if let observer = boundaryObserver { player.removeTimeObserver(observer); boundaryObserver = nil }
    }

    private func clearLoop() {
        clearBoundary(); activeSegment = nil; activeID = nil; queue = []; mode = .normal; completedRepeats = 0
    }

    func stopLoop() { clearLoop() }

    private func validated(_ segment: Segment) -> Bool { segment.isValid && ready && segment.end <= duration + 0.001 }

    func playSegment(_ segment: Segment) {
        guard validated(segment) else { report("片段起止时间无效或超出视频时长。"); return }
        clearLoop(); mode = .single; queue = [segment]; queueIndex = 0
        begin(segment)
    }

    func playAll(random: Bool) {
        let valid = segments.filter(validated)
        guard !valid.isEmpty else { report("请先保存至少一个有效片段。"); return }
        clearLoop(); mode = random ? .random : .sequence
        queue = random ? valid.shuffled() : valid; queueIndex = 0
        begin(queue[0])
    }

    private func begin(_ segment: Segment) {
        clearBoundary(); activeSegment = segment; activeID = segment.id; completedRepeats = 0
        speed = segment.speed
        let token = loadToken
        let id = segment.id
        boundaryObserver = player.addBoundaryTimeObserver(forTimes: [NSValue(time: CMTime(seconds: segment.end, preferredTimescale: 600))], queue: .main) { [weak self] in
            Task { @MainActor in
                guard let self, self.loadToken == token, self.activeID == id, self.playing, !self.seeking,
                      self.player.currentTime().seconds >= segment.end - 0.03 else { return }
                self.reachedBoundary()
            }
        }
        seekInternal(segment.start, resume: true)
    }

    private func reachedBoundary() {
        guard !seeking, playing, let segment = activeSegment else { return }
        completedRepeats += 1
        let limit = mode == .single ? segment.repeats : max(1, segment.repeats)
        if limit == 0 || completedRepeats < limit {
            seekInternal(segment.start, resume: true)
        } else if mode == .sequence || mode == .random {
            queueIndex += 1
            if queueIndex >= queue.count {
                if mode == .random && queue.count > 1 {
                    let previous = queue.last?.id
                    queue.shuffle()
                    if queue.first?.id == previous { queue.swapAt(0, 1) }
                }
                queueIndex = 0
            }
            guard queue.indices.contains(queueIndex) else { clearLoop(); pause(); return }
            begin(queue[queueIndex])
        } else {
            clearLoop(); seekInternal(segment.end, resume: false); checkpoint()
        }
    }

    func saveSegment(_ segment: Segment) -> Bool {
        guard validated(segment) else { report("A 必须小于 B，至少相差 0.2 秒，且 B 不得超过视频时长。速度范围为 0.25–2 倍，次数 0–999。") ; return false }
        if let existing = segments.firstIndex(where: { $0.id == segment.id }) {
            if activeSegment != nil { clearLoop() }
            mutate { $0.segments[existing] = segment }
        } else { mutate { $0.segments.append(segment) } }
        persist(); return true
    }

    func deleteSegment(_ id: UUID) {
        if activeSegment != nil { clearLoop() }
        mutate { $0.segments.removeAll { $0.id == id } }; persist()
    }

    func moveSegment(_ id: UUID, by delta: Int) {
        guard let i = segments.firstIndex(where: { $0.id == id }), segments.indices.contains(i + delta) else { return }
        if activeSegment != nil { clearLoop() }
        mutate { $0.segments.swapAt(i, i + delta) }; persist()
    }

    func loadSubtitle(_ url: URL) {
        guard currentID != nil else { report("请先打开视频。"); return }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            guard data.count <= 8_000_000 else { throw AppFailure("字幕文件过大（上限 8 MB）。") }
            let track = try SubtitleParser.parse(data: data, name: url.lastPathComponent)
            guard subtitles.count < 2 else { throw AppFailure("最多同时添加两条字幕。请先移除一条。") }
            mutate { $0.subtitles.append(track) }; refreshSubtitles(); persist()
        } catch { report(error) }
    }

    func adjustSubtitle(_ index: Int, offset: Double? = nil, enabled: Bool? = nil) {
        guard subtitles.indices.contains(index) else { return }
        mutate {
            if let offset { $0.subtitles[index].offset = min(600, max(-600, offset)) }
            if let enabled { $0.subtitles[index].enabled = enabled }
        }
        refreshSubtitles(); persist()
    }

    func removeSubtitle(_ index: Int) {
        guard subtitles.indices.contains(index) else { return }
        mutate { $0.subtitles.remove(at: index) }; refreshSubtitles(); persist()
    }

    private func refreshSubtitles() {
        let text = subtitles.map { $0.text(at: position) }.filter { !$0.isEmpty }
        if text != subtitleLines { subtitleLines = text }
    }

    func exportSegments() throws -> Data {
        guard currentID != nil else { throw AppFailure("请先打开视频。") }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(SegmentBackup(video: currentName, segments: segments))
    }

    func importSegments(_ url: URL) {
        guard ready else { report("请先打开对应的视频。"); return }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            guard data.count <= 2_000_000 else { throw AppFailure("设置文件过大。") }
            let backup = try JSONDecoder().decode(SegmentBackup.self, from: data)
            guard backup.version == 1, backup.video == currentName else { throw AppFailure("设置文件版本或视频文件名不匹配。") }
            guard backup.segments.allSatisfy(validated) else { throw AppFailure("设置中存在无效或超出视频时长的片段，未导入。") }
            clearLoop()
            mutate { record in
                for segment in backup.segments {
                    if let index = record.segments.firstIndex(where: { $0.id == segment.id }) { record.segments[index] = segment }
                    else { record.segments.append(segment) }
                }
            }
            persist()
        } catch { report(error) }
    }
}
