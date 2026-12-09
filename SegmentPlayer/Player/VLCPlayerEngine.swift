import Foundation
import Observation
import UIKit
import SwiftUI
import MobileVLCKit

struct PlaybackRequest {
    let url: URL
    var smbServer: SMBServer?
    var password = ""
    var resumeAt: Double = 0
    var speed: Double = 1
    var aspect: VideoAspect = .fit
    var cacheSeconds = 5
    var subtitlePosition = SubtitlePlacement.defaultPosition

    func makeMedia() -> VLCMedia {
        let media = VLCMedia(url: url)
        if let server = smbServer {
            media.addOption(":smb-user=\(server.login)")
            media.addOption(":smb-pwd=\(password)")
            if !server.domain.isEmpty { media.addOption(":smb-domain=\(server.domain)") }
            media.addOption(":network-caching=\(min(30, max(1, cacheSeconds)) * 1000)")
        }
        media.addOption(":sub-track=-1")
        media.addOption(":segment-subtitle-position=\(SubtitlePlacement.percent(subtitlePosition))")
        return media
    }
}


struct VLCTrack: Identifiable, Equatable {
    let id: Int32
    let name: String
}

/// Owns the only video engine. The view and the interval scheduler never access libVLC directly.
@MainActor @Observable
final class VLCPlayerEngine {
    @ObservationIgnored private let player = SPCreatePlaybackPlayer()
    // Only primitive native controls/queries use this queue. VLCKit's cached state/time,
    // media object assignment, and UIKit drawable ownership remain on the main actor.
    @ObservationIgnored private let commands = DispatchQueue(label: "SegmentPlayer.vlc.commands", qos: .userInitiated)
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var openTask: Task<Void, Never>?
    @ObservationIgnored private var openingNative = false
    @ObservationIgnored private var probeInFlight = false
    @ObservationIgnored private var trackQueryInFlight = false
    @ObservationIgnored private var activeMedia: VLCMedia?
    @ObservationIgnored private var clock = PlaybackClock()
    @ObservationIgnored private var lastPauseRequest = Date.distantPast
    @ObservationIgnored private var lastRawTime: Double?
    @ObservationIgnored private var lastRawFraction: Double?
    @ObservationIgnored private var usingFraction = false
    @ObservationIgnored private var pendingResume: Double?
    @ObservationIgnored private var pendingSeek: (position: Double, expires: Date)?
    @ObservationIgnored private var openedAt: Date?
    @ObservationIgnored private var lastTrackRefresh = Date.distantPast
    @ObservationIgnored private var requestedPlayback = false
    @ObservationIgnored private var hasOpened = false
    @ObservationIgnored private var retiring = false
    @ObservationIgnored private var attachedView: UIView?
    @ObservationIgnored private var lastNativeRefresh = Date.distantPast
    @ObservationIgnored private var lastLengthRefresh = Date.distantPast
    @ObservationIgnored private var lastStatsRefresh = Date.distantPast
    @ObservationIgnored private var readMeter = NetworkReadMeter()
    @ObservationIgnored private var nativeSeekable = false
    @ObservationIgnored private var nativePlaying = false
    @ObservationIgnored private var nativeHasVideo = false
    private(set) var networkReading: Double?
    private(set) var networkCache: Int?
    private(set) var frameAvailable = false
    @ObservationIgnored private var audioSelection = AudioTrackSelection()
    @ObservationIgnored private var audioRequestRevision = UUID()
    @ObservationIgnored private var desiredSubtitle: Int32 = -1
    @ObservationIgnored private var desiredSubtitleDelay: Double = 0
    @ObservationIgnored private var appliedSubtitle = false
    @ObservationIgnored private var appliedAspect = false

    private(set) var didStart = false
    private(set) var status: PlaybackStatus = .idle
    private(set) var position: Double = 0
    private(set) var duration: Double = 0
    private(set) var seekable = false
    private(set) var seeking = false
    private(set) var wantsPlayback = false
    private(set) var speed: Double = 1
    private(set) var aspect: VideoAspect = .fit
    private(set) var videoSize = CGSize.zero
    private(set) var audioTracks: [VLCTrack] = []
    private(set) var subtitleTracks: [VLCTrack] = []
    private(set) var audioID: Int32?
    private(set) var pendingAudioID: Int32?
    private(set) var audioSelectionResult: AudioTrackSelection.Result?
    private(set) var subtitleID: Int32 = -1
    private(set) var errorMessage: String?

    var ready: Bool { didStart && status != .failed && status != .idle }
    var loading: Bool { wantsPlayback && (status == .opening || status == .buffering) }
    var canToggle: Bool { requestedPlayback && status != .failed }
    var playedSeconds: Double { clock.playedSeconds }
    var hasFrame: Bool { ready && frameAvailable && !seeking && status != .ended }

    func attach(_ view: UIView) {
        guard !retiring, attachedView !== view else { return }
        attachedView = view
        player.drawable = view
    }
    private func send(_ operation: @escaping (VLCMediaPlayer) -> Void) {
        let native = player
        commands.async { operation(native) }
    }
    private func drainCommands() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            commands.async { continuation.resume() }
        }
    }

    func open(_ request: PlaybackRequest, audioID: Int32? = nil, subtitleID: Int32 = -1, subtitleDelay: Double = 0) {
        guard !retiring else { return }
        if requestedPlayback || openingNative { stop() }
        generation = UUID()
        let token = generation
        openingNative = true
        networkCache = request.smbServer == nil ? nil : request.cacheSeconds
        let media = request.makeMedia()
        activeMedia = media
        audioSelection = AudioTrackSelection()
        audioRequestRevision = UUID()
        if let audioID { audioSelection.begin(audioID, userInitiated: false) }
        publishAudioSelection()
        SPAppendPlaybackAudioLog(player, "Open media; saved audio ID: \(audioID.map(String.init) ?? "none")")
        desiredSubtitle = subtitleID
        desiredSubtitleDelay = subtitleDelay
        pendingResume = request.resumeAt > 0 && request.resumeAt.isFinite ? request.resumeAt : nil
        speed = min(3, max(0.25, request.speed.isFinite ? request.speed : 1))
        aspect = request.aspect
        openedAt = Date()
        clock.reset(at: ProcessInfo.processInfo.systemUptime)
        status = .opening
        requestedPlayback = true
        wantsPlayback = true
        openTask = Task { @MainActor [weak self] in
            guard let self else { return }
            // A previous item's seek/pause must never execute after this media assignment.
            await self.drainCommands()
            guard !Task.isCancelled, self.generation == token, !self.retiring else { return }
            self.player.media = media
            self.hasOpened = true
            self.openingNative = false
            self.openedAt = Date()
            self.openTask = nil
            if self.wantsPlayback { self.send { $0.play() } }
        }
    }

    /// One sample clock for the timeline, subtitle overlays and interval scheduler.
    func sample() {
        guard requestedPlayback, !openingNative, status != .failed, status != .ended else { return }
        let state = player.state
        let now = Date()
        // Cached VLCKit clock values are cheap; native input probes can take locks.
        if let media = activeMedia, now.timeIntervalSince(lastLengthRefresh) >= (duration > 0 ? 2 : 0.35) {
            lastLengthRefresh = now
            let length = Double(media.length.intValue) / 1000
            if length > 0 && duration != length { duration = length }
        }
        if !probeInFlight && now.timeIntervalSince(lastNativeRefresh) >= 0.35 {
            probeNative(readNetwork: networkCache != nil && now.timeIntervalSince(lastStatsRefresh) >= 1)
            lastNativeRefresh = now
        }
        let raw: PlaybackStatus
        switch state {
        case .opening: raw = .opening
        case .buffering: raw = .buffering
        case .playing: raw = .playing
        case .paused: raw = .paused
        case .ended: raw = .ended
        case .stopped:
            // A stopped event can also arrive from the previous asynchronously closed item.
            raw = didStart && duration > 0 && position >= max(0, duration - 1) && !nativePlaying ? .ended : .idle
        case .error: raw = .failed
        default: raw = .opening
        }
        if raw == .failed {
            fail("无法播放此视频。请检查电脑连接、共享权限或视频格式。")
            return
        }
        // The time and fraction are separate native event caches in VLCKit. If only the
        // fraction is advancing, use its measured timestamp, never wall-clock extrapolation.
        let rawTime = Double(player.time.intValue) / 1000
        let fraction = Double(player.position)
        if let lastRawTime, abs(rawTime - lastRawTime) > 0.001 { usingFraction = false }
        else if duration > 0, fraction.isFinite, (0...1).contains(fraction),
                let lastRawFraction, abs(fraction - lastRawFraction) > 0.000001 { usingFraction = true }
        lastRawTime = rawTime
        lastRawFraction = fraction
        let actual: Double? = duration > 0 && fraction.isFinite && (0...1).contains(fraction) &&
            (usingFraction || (rawTime <= 0 && fraction > 0)) ? duration * fraction : (rawTime >= 0 ? rawTime : nil)
        let next = clock.observe(raw: raw, nativePlaying: nativePlaying, hasVideo: nativeHasVideo,
                                 wantsPlayback: wantsPlayback, time: actual,
                                 seeking: seeking || pendingResume != nil, rate: speed,
                                 now: ProcessInfo.processInfo.systemUptime)
        if clock.started && !didStart {
            didStart = true
            if wantsPlayback { let rate = Float(speed); send { $0.rate = rate } }
        }
        updateStatus(next)
        if next == .ended { wantsPlayback = false; networkReading = nil }
        if !wantsPlayback && next == .paused && nativePlaying && now.timeIntervalSince(lastPauseRequest) >= 0.75 {
            // A pause requested during opening can precede creation of the native input.
            send { $0.pause() }
            lastPauseRequest = now
        }
        if !didStart, wantsPlayback, let openedAt, now.timeIntervalSince(openedAt) > 45 {
            fail("打开视频超时，请检查电脑和 SMB 连接。")
            return
        }
        if didStart && now.timeIntervalSince(lastTrackRefresh) > (pendingAudioID != nil ? 0.35 : (appliedAspect && appliedSubtitle && !audioTracks.isEmpty ? 8 : 2)) && status != .ended {
            refreshTracks()
        }
        if didStart, seekable, duration > 0, let resume = pendingResume {
            pendingResume = nil
            if resume < duration { seek(to: resume); return }
        }
        // Never gate real timestamps on the last cached playing event.
        if let pendingSeek {
            let near = actual.map { abs($0 - pendingSeek.position) <= 0.25 } ?? false
            if near || now >= pendingSeek.expires || status == .ended {
                self.pendingSeek = nil
                seeking = false
                clock.commanded(at: ProcessInfo.processInfo.systemUptime)
                if let actual, position != actual { position = actual }
            }
        } else if let actual, status != .ended, position != actual {
            position = actual
        }
        if status == .ended && duration > 0 { position = duration }
    }

    private func probeNative(readNetwork: Bool) {
        probeInFlight = true
        let token = generation
        let media = activeMedia
        if readNetwork { lastStatsRefresh = Date() }
        send { [weak self] native in
            let seekable = native.isSeekable
            let playing = native.isPlaying
            let hasVideo = native.hasVideoOut
            let size = hasVideo ? native.videoSize : .zero
            // The statistics API may not have an input until the first native frame/play event.
            let bytes: UInt32? = readNetwork && (playing || hasVideo) ? media.map { UInt32(truncatingIfNeeded: $0.statistics.readBytes) } : nil
            let at = ProcessInfo.processInfo.systemUptime
            Task { @MainActor [weak self] in
                guard let self, self.generation == token, !self.retiring else { return }
                self.probeInFlight = false
                self.nativeSeekable = seekable; self.nativePlaying = playing; self.nativeHasVideo = hasVideo
                if self.seekable != seekable { self.seekable = seekable }
                if self.frameAvailable != hasVideo { self.frameAvailable = hasVideo }
                if size.width > 0, size.height > 0 {
                    if size != self.videoSize { self.videoSize = size }
                    if self.didStart && !self.appliedAspect { self.applyAspect() }
                }
                if readNetwork {
                    if let bytes { self.networkReading = self.readMeter.observe(bytes: bytes, at: at) }
                    else { self.networkReading = nil; self.readMeter = NetworkReadMeter() }
                }
            }
        }
    }

    private func updateStatus(_ value: PlaybackStatus) { if status != value { status = value } }

    func play() {
        guard canToggle, !wantsPlayback || status == .ended else { return }
        if status == .ended {
            pendingResume = nil
            position = 0
            didStart = false
            clock.reset(at: ProcessInfo.processInfo.systemUptime)
        } else { clock.commanded(at: ProcessInfo.processInfo.systemUptime) }
        openedAt = Date()
        updateStatus(didStart ? .buffering : .opening)
        wantsPlayback = true
        if !openingNative {
            let rate = Float(speed)
            let started = didStart
            send { native in native.play(); if started { native.rate = rate } }
        }
    }
    func pause() {
        guard canToggle, wantsPlayback, status != .ended else { return }
        wantsPlayback = false
        if !openingNative { send { $0.pause() } }
        lastPauseRequest = Date()
        clock.commanded(at: ProcessInfo.processInfo.systemUptime)
        updateStatus(.paused)
    }
    func toggle() { wantsPlayback ? pause() : play() }

    func seek(to seconds: Double) {
        guard ready, seekable, seconds.isFinite, status != .ended else { return }
        let upper = duration > 0 ? duration : Double(Int32.max) / 1000
        let target = min(upper, max(0, seconds))
        clock.commanded(at: ProcessInfo.processInfo.systemUptime)
        let milliseconds = Int32(clamping: Int64((target * 1000).rounded()))
        send { $0.time = VLCTime(int: milliseconds) }
        position = target
        seeking = true
        pendingSeek = (target, Date().addingTimeInterval(2))
    }
    func setSpeed(_ speed: Double) {
        guard speed.isFinite else { return }
        self.speed = min(3, max(0.25, speed))
        if ready { let rate = Float(self.speed); send { $0.rate = rate } }
    }
    func setAspect(_ aspect: VideoAspect) {
        self.aspect = aspect
        appliedAspect = false
        if ready { applyAspect() }
    }
    private func applyAspect() {
        let value = aspect
        send { native in
            switch value {
            case .fit, .fill: native.videoAspectRatio = nil
            case .widescreen, .standard:
                let ratio = value == .widescreen ? "16:9" : "4:3"
                ratio.withCString { native.videoAspectRatio = UnsafeMutablePointer(mutating: $0) }
            }
            native.scaleFactor = 0
        }
        appliedAspect = true
    }

    func selectAudio(_ id: Int32) {
        guard ready, status != .ended, audioTracks.contains(where: { $0.id == id }) else { return }
        audioSelection.begin(id, userInitiated: true)
        audioRequestRevision = UUID()
        publishAudioSelection()
        applyPendingAudioSelection()
    }

    /// Manual selection sends a command immediately; discovery is only needed for
    /// a restored ID when a new video's tracks have not appeared yet.
    private func applyPendingAudioSelection() {
        guard ready, let request = audioSelection.command(available: audioTracks.map(\.id),
                                                            at: ProcessInfo.processInfo.systemUptime) else {
            publishAudioSelection()
            return
        }
        let token = generation
        SPAppendPlaybackAudioLog(player, "Request audio ID \(request.id)")
        send { [weak self] native in
            if native.currentAudioTrackIndex != request.id { native.currentAudioTrackIndex = request.id }
            let current = native.currentAudioTrackIndex
            Task { @MainActor [weak self] in
                guard let self, self.generation == token, !self.retiring,
                      self.audioSelection.pending == request else { return }
                self.updateActualAudio(current)
                self.audioSelection.didExecute(request, current: self.audioID, at: ProcessInfo.processInfo.systemUptime)
                self.publishAudioSelection()
                self.lastTrackRefresh = .distantPast
            }
        }
    }

    private func updateActualAudio(_ current: Int32) {
        let newID = audioTracks.contains(where: { $0.id == current }) ? current : nil
        if audioID != newID {
            audioID = newID
            SPAppendPlaybackAudioLog(player, "Actual audio ID: \(newID.map(String.init) ?? "none")")
        }
    }

    private func publishAudioSelection() {
        let pending = audioSelection.pending?.id
        if pendingAudioID != pending { pendingAudioID = pending }
        if audioSelectionResult != audioSelection.result {
            audioSelectionResult = audioSelection.result
            if let result = audioSelection.result {
                SPAppendPlaybackAudioLog(player, "Audio ID \(result.request.id): \(result.confirmed ? "selected" : "not confirmed")")
            }
        }
    }

    func audioDiagnosticReport() -> String { SPPlaybackAudioLog(player) }
    func selectSubtitle(_ id: Int32) {
        desiredSubtitle = id
        appliedSubtitle = false
        if ready { refreshTracks() }
    }
    func setSubtitleDelay(_ seconds: Double) {
        desiredSubtitleDelay = min(60, max(-60, seconds.isFinite ? seconds : 0))
        if ready { let delay = Int((desiredSubtitleDelay * 1_000_000).rounded()); send { $0.currentVideoSubTitleDelay = delay } }
    }
    private func refreshTracks() {
        guard !trackQueryInFlight, !openingNative, !retiring else { return }
        trackQueryInFlight = true
        lastTrackRefresh = Date()
        let token = generation
        let audioRevision = audioRequestRevision
        send { [weak self] native in
            let audio = Self.makeTracks(native.audioTrackIndexes as? [NSNumber] ?? [], native.audioTrackNames as? [String] ?? [])
            let subtitles = Self.makeTracks(native.videoSubTitlesIndexes as? [NSNumber] ?? [], native.videoSubTitlesNames as? [String] ?? [])
            let currentAudio = native.currentAudioTrackIndex
            let currentSubtitle = native.currentVideoSubTitleIndex
            Task { @MainActor [weak self] in
                guard let self, self.generation == token, !self.retiring else { return }
                self.trackQueryInFlight = false
                self.applyTracks(audio: audio, subtitles: subtitles, currentAudio: currentAudio, currentSubtitle: currentSubtitle,
                                 audioRevision: audioRevision)
            }
        }
    }
    private func applyTracks(audio: [VLCTrack], subtitles: [VLCTrack], currentAudio: Int32, currentSubtitle: Int32,
                             audioRevision: UUID) {
        if audioRevision == audioRequestRevision {
            if audioTracks != audio {
                audioTracks = audio
                SPAppendPlaybackAudioLog(player, "Audio tracks: \(audio.map { "\($0.id): \($0.name)" }.joined(separator: ", "))")
            }
            updateActualAudio(currentAudio)
            audioSelection.observe(current: audioID, at: ProcessInfo.processInfo.systemUptime)
            applyPendingAudioSelection()
        }
        if subtitleTracks != subtitles { subtitleTracks = subtitles }
        if !appliedSubtitle && (desiredSubtitle == -1 || subtitles.contains(where: { $0.id == desiredSubtitle })) {
            let id = desiredSubtitle, delay = Int((desiredSubtitleDelay * 1_000_000).rounded())
            send { native in native.currentVideoSubTitleIndex = id; native.currentVideoSubTitleDelay = delay }
            appliedSubtitle = desiredSubtitle == -1 || !subtitles.isEmpty
        }
        let newSubtitle = subtitles.contains(where: { $0.id == currentSubtitle && $0.id >= 0 }) ? currentSubtitle : -1
        if subtitleID != newSubtitle { subtitleID = newSubtitle }
        if desiredSubtitle == -1 && newSubtitle != -1 { appliedSubtitle = false }
    }
    nonisolated private static func makeTracks(_ indexes: [NSNumber], _ names: [String]) -> [VLCTrack] {
        zip(indexes, names).compactMap { number, name in
            let id = number.int32Value
            return id < 0 ? nil : VLCTrack(id: id, name: name)
        }
    }
    func captureFrame() async throws -> UIImage {
        guard hasFrame else { throw AppFailure("当前没有可以设为封面的画面。") }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url) }
        let width: Int32 = videoSize.width >= videoSize.height ? 480 : 0
        let height: Int32 = width == 0 ? 480 : 0
        let captured = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            send { native in continuation.resume(returning: SPCaptureVideoFrame(native, url.path, width, height)) }
        }
        guard captured else { throw AppFailure("VLC 未能截取当前画面。") }
        for _ in 0..<30 {
            if let image = UIImage(contentsOfFile: url.path) { return image }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw AppFailure("截取视频画面超时。")
    }
    func stop() {
        requestedPlayback = false
        generation = UUID()
        openTask?.cancel(); openTask = nil; openingNative = false
        if hasOpened { send { $0.stop() } }
        activeMedia = nil
        status = .idle
        position = 0
        duration = 0
        seekable = false
        seeking = false
        wantsPlayback = false
        didStart = false
        clock.reset(at: ProcessInfo.processInfo.systemUptime)
        lastRawTime = nil
        lastRawFraction = nil
        usingFraction = false
        lastPauseRequest = .distantPast
        pendingResume = nil
        pendingSeek = nil
        openedAt = nil
        errorMessage = nil
        audioTracks = []
        subtitleTracks = []
        audioID = nil
        subtitleID = -1
        videoSize = .zero
        audioSelection = AudioTrackSelection()
        audioRequestRevision = UUID()
        publishAudioSelection()
        appliedSubtitle = false
        appliedAspect = false
        lastTrackRefresh = .distantPast
        lastNativeRefresh = .distantPast
        lastLengthRefresh = .distantPast
        probeInFlight = false; trackQueryInFlight = false
        lastStatsRefresh = .distantPast
        nativeSeekable = false; nativePlaying = false; nativeHasVideo = false
        frameAvailable = false
        networkReading = nil; networkCache = nil; readMeter = NetworkReadMeter()
    }
    /// Stop input immediately but never release/detach an active native vout. The pinned
    /// VLCKit uses stop_async and requires stopped state before destroying the player.
    func beginShutdown() {
        guard !retiring else { return }
        retiring = true
        generation = UUID()
        openTask?.cancel(); openTask = nil; openingNative = false
        requestedPlayback = false
        wantsPlayback = false
        if hasOpened { send { $0.stop() } }
    }
    func finishShutdown() async {
        beginShutdown()
        await drainCommands()
        if hasOpened {
            // Wait for the async native stop to settle without occupying the UI thread.
            // Hold the engine (and drawable) until VLC reports stopped; no forced dealloc.
            try? await Task.sleep(for: .milliseconds(250))
            while player.state != .stopped {
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
        // The native stop is asynchronous. Keep the video canvas and input until it finishes.
        player.drawable = nil
        attachedView = nil
        activeMedia = nil
        status = .idle
    }
    private func fail(_ message: String) {
        requestedPlayback = false
        generation = UUID()
        openTask?.cancel(); openTask = nil; openingNative = false
        if hasOpened { send { $0.stop() } }
        wantsPlayback = false
        seeking = false
        audioSelection = AudioTrackSelection()
        audioRequestRevision = UUID()
        publishAudioSelection()
        status = .failed
        errorMessage = message
    }
}

struct VLCVideoSurface: UIViewRepresentable {
    let engine: VLCPlayerEngine

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .black
        view.clipsToBounds = true
        view.isUserInteractionEnabled = false
        engine.attach(view)
        return view
    }
    func updateUIView(_ uiView: UIView, context: Context) {}
}
