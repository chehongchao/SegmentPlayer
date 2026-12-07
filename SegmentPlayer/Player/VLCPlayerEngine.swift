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

    func makeMedia() -> VLCMedia {
        let media = VLCMedia(url: url)
        if let server = smbServer {
            media.addOption(":smb-user=\(server.login)")
            media.addOption(":smb-pwd=\(password)")
            if !server.domain.isEmpty { media.addOption(":smb-domain=\(server.domain)") }
            media.addOption(":network-caching=1000")
        }
        media.addOption(":sub-track=-1")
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
    @ObservationIgnored private let player = VLCMediaPlayer()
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
    @ObservationIgnored private var desiredAudio: Int32?
    @ObservationIgnored private var desiredSubtitle: Int32 = -1
    @ObservationIgnored private var desiredSubtitleDelay: Double = 0
    @ObservationIgnored private var appliedAudio = false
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
    private(set) var subtitleID: Int32 = -1
    private(set) var errorMessage: String?

    var ready: Bool { didStart && status != .failed && status != .idle }
    var loading: Bool { wantsPlayback && (status == .opening || status == .buffering) }
    var canToggle: Bool { requestedPlayback && status != .failed }
    var playedSeconds: Double { clock.playedSeconds }
    var hasFrame: Bool { ready && player.hasVideoOut && !seeking && status != .ended }

    func attach(_ view: UIView) { player.drawable = view }
    func detach(_ view: UIView) {
        if (player.drawable as? UIView) === view { player.drawable = nil }
    }

    func open(_ request: PlaybackRequest, audioID: Int32? = nil, subtitleID: Int32 = -1, subtitleDelay: Double = 0) {
        stop()
        let media = request.makeMedia()
        player.media = media
        desiredAudio = audioID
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
        player.play()
    }

    /// One sample clock for the timeline, subtitle overlays and interval scheduler.
    func sample() {
        guard requestedPlayback, status != .failed, status != .ended else { return }
        let state = player.state
        let now = Date()
        let length = Double(player.media?.length.intValue ?? 0) / 1000
        if length > 0 && duration != length { duration = length }
        let canSeek = player.isSeekable
        if seekable != canSeek { seekable = canSeek }
        let nativePlaying = player.isPlaying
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
        let next = clock.observe(raw: raw, nativePlaying: nativePlaying, hasVideo: player.hasVideoOut,
                                 wantsPlayback: wantsPlayback, time: actual,
                                 seeking: seeking || pendingResume != nil, rate: speed,
                                 now: ProcessInfo.processInfo.systemUptime)
        if clock.started && !didStart {
            didStart = true
            if wantsPlayback { player.rate = Float(speed) }
        }
        updateStatus(next)
        if next == .ended { wantsPlayback = false }
        if !wantsPlayback && next == .paused && nativePlaying && now.timeIntervalSince(lastPauseRequest) >= 0.25 {
            // A pause requested during opening can precede creation of the native input.
            player.pause()
            lastPauseRequest = now
        }
        if !didStart, wantsPlayback, let openedAt, now.timeIntervalSince(openedAt) > 45 {
            fail("打开视频超时，请检查电脑和 SMB 连接。")
            return
        }
        if didStart && now.timeIntervalSince(lastTrackRefresh) > 0.6 && status != .ended {
            refreshTracks()
            let size = player.videoSize
            if size.width > 0, size.height > 0, size != videoSize { videoSize = size }
            if !appliedAspect && size.width > 0 { applyAspect() }
            lastTrackRefresh = now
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

    private func updateStatus(_ value: PlaybackStatus) { if status != value { status = value } }

    func play() {
        guard canToggle else { return }
        if status == .ended {
            pendingResume = nil
            position = 0
            didStart = false
            clock.reset(at: ProcessInfo.processInfo.systemUptime)
        } else { clock.commanded(at: ProcessInfo.processInfo.systemUptime) }
        openedAt = Date()
        updateStatus(didStart ? .buffering : .opening)
        wantsPlayback = true
        player.play()
        if didStart { player.rate = Float(speed) }
    }
    func pause() {
        guard canToggle, status != .ended else { return }
        wantsPlayback = false
        player.pause()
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
        player.time = VLCTime(int: Int32(clamping: Int64((target * 1000).rounded())))
        position = target
        seeking = true
        pendingSeek = (target, Date().addingTimeInterval(2))
    }
    func setSpeed(_ speed: Double) {
        guard speed.isFinite else { return }
        self.speed = min(3, max(0.25, speed))
        if ready { player.rate = Float(self.speed) }
    }
    func setAspect(_ aspect: VideoAspect) {
        self.aspect = aspect
        appliedAspect = false
        if ready { applyAspect() }
    }
    private func applyAspect() {
        switch aspect {
        case .fit, .fill: player.videoAspectRatio = nil
        case .widescreen, .standard:
            let ratio = aspect == .widescreen ? "16:9" : "4:3"
            ratio.withCString { player.videoAspectRatio = UnsafeMutablePointer(mutating: $0) }
        }
        player.scaleFactor = 0
        appliedAspect = true
    }

    func selectAudio(_ id: Int32) {
        desiredAudio = id
        appliedAudio = false
        if ready { refreshTracks() }
    }
    func selectSubtitle(_ id: Int32) {
        desiredSubtitle = id
        appliedSubtitle = false
        if ready { refreshTracks() }
    }
    func setSubtitleDelay(_ seconds: Double) {
        desiredSubtitleDelay = min(60, max(-60, seconds.isFinite ? seconds : 0))
        if ready { player.currentVideoSubTitleDelay = Int((desiredSubtitleDelay * 1_000_000).rounded()) }
    }
    private func refreshTracks() {
        let audio = makeTracks(player.audioTrackIndexes as? [NSNumber] ?? [], player.audioTrackNames as? [String] ?? [])
        let subtitles = makeTracks(player.videoSubTitlesIndexes as? [NSNumber] ?? [], player.videoSubTitlesNames as? [String] ?? [])
        if audioTracks != audio { audioTracks = audio }
        if subtitleTracks != subtitles { subtitleTracks = subtitles }
        if !appliedAudio, let desiredAudio, audio.contains(where: { $0.id == desiredAudio }) {
            player.currentAudioTrackIndex = desiredAudio
            appliedAudio = true
        }
        if !appliedSubtitle && (desiredSubtitle == -1 || subtitles.contains(where: { $0.id == desiredSubtitle })) {
            // Some streams announce tracks after playback begins. Keep checking until present.
            player.currentVideoSubTitleIndex = desiredSubtitle
            player.currentVideoSubTitleDelay = Int((desiredSubtitleDelay * 1_000_000).rounded())
            appliedSubtitle = !subtitles.isEmpty
        }
        let currentAudio = player.currentAudioTrackIndex
        let newAudio = audio.contains(where: { $0.id == currentAudio }) ? currentAudio : nil
        if audioID != newAudio { audioID = newAudio }
        let currentSubtitle = player.currentVideoSubTitleIndex
        let newSubtitle = subtitles.contains(where: { $0.id == currentSubtitle && $0.id >= 0 }) ? currentSubtitle : -1
        if subtitleID != newSubtitle { subtitleID = newSubtitle }
        if desiredSubtitle == -1 && newSubtitle != -1 { appliedSubtitle = false }
    }
    private func makeTracks(_ indexes: [NSNumber], _ names: [String]) -> [VLCTrack] {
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
        guard SPCaptureVideoFrame(player, url.path, width, height) else { throw AppFailure("VLC 未能截取当前画面。") }
        for _ in 0..<30 {
            if let image = UIImage(contentsOfFile: url.path) { return image }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw AppFailure("截取视频画面超时。")
    }
    func stop() {
        requestedPlayback = false
        player.stop()
        player.media = nil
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
        appliedAudio = false
        appliedSubtitle = false
        appliedAspect = false
        lastTrackRefresh = .distantPast
    }
    private func fail(_ message: String) {
        requestedPlayback = false
        player.stop()
        wantsPlayback = false
        seeking = false
        status = .failed
        errorMessage = message
    }
}

struct VLCVideoSurface: UIViewRepresentable {
    let engine: VLCPlayerEngine

    final class Coordinator {
        let engine: VLCPlayerEngine
        init(engine: VLCPlayerEngine) { self.engine = engine }
    }
    func makeCoordinator() -> Coordinator { Coordinator(engine: engine) }
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .black
        view.clipsToBounds = true
        view.isUserInteractionEnabled = false
        engine.attach(view)
        return view
    }
    func updateUIView(_ uiView: UIView, context: Context) {}
    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.engine.detach(uiView)
    }
}
