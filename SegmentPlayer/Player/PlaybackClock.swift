import Foundation

enum PlaybackStatus: Equatable {
    case idle, opening, buffering, playing, paused, ended, failed
}

/// Reconciles native events with actual media-clock motion. No extrapolated UI time is used.
struct PlaybackClock {
    private(set) var started = false
    private(set) var playedSeconds = 0.0
    private var previousTime: Double?
    private var lastMotion: TimeInterval?
    private var commandAt: TimeInterval = 0
    private var previousSample: TimeInterval?
    private var lastClockChange: TimeInterval?
    private var previousMovingTime: Double?

    mutating func reset(at now: TimeInterval) {
        self = PlaybackClock()
        commandAt = now
    }
    mutating func commanded(at now: TimeInterval) {
        commandAt = now
        previousTime = nil
        previousSample = nil
        lastMotion = nil
        lastClockChange = nil
        previousMovingTime = nil
    }
    mutating func observe(raw: PlaybackStatus, nativePlaying: Bool, hasVideo: Bool,
                          wantsPlayback: Bool, time: Double?, seeking: Bool, rate: Double,
                          now: TimeInterval) -> PlaybackStatus {
        let previous = previousTime
        let gap = previousSample.map { max(0, now - $0) } ?? 0
        previousTime = time
        previousSample = now
        var moved = false
        if let time, let previous, time.isFinite, time >= 0, time > previous + 0.001,
           wantsPlayback {
            moved = true
            lastMotion = now
            // VLC emits clock updates in batches. Count only plausible forward media time,
            // not the initial resume, a scrub, a loop jump, or time spent buffering.
            let delta = time - previous
            let sinceChange = lastClockChange.map { max(0, now - $0) } ?? gap
            if !seeking, let last = previousMovingTime, time > last,
               delta <= max(1.0, min(2.5, sinceChange + 0.5) * max(1, rate)) {
                playedSeconds += min(2.5, delta / max(0.25, rate))
            }
            lastClockChange = seeking ? nil : now
            previousMovingTime = seeking ? nil : time
        } else if seeking || !wantsPlayback || (time.map { t in previous.map { t < $0 - 0.01 } ?? false } ?? false) {
            previousMovingTime = nil
            lastClockChange = nil
        }
        let active = nativePlaying || moved || (hasVideo && raw == .playing)
        if active || (hasVideo && raw == .paused) { started = true }
        if raw == .failed { return .failed }
        if raw == .ended && started && !nativePlaying && !moved { return .ended }
        if !wantsPlayback { return .paused }
        let recentMotion = lastMotion.map { now - $0 < 1.25 } ?? false
        if moved || recentMotion { return .playing }
        if seeking { return .buffering }
        if active && now - (lastMotion ?? commandAt) < 1.25 { return .playing }
        return started ? .buffering : .opening
    }
}

/// Bytes read by VLC's input module per elapsed monotonic second; not an estimate of
/// buffered video time. A new input or wrapped 32-bit counter resets the baseline.
struct NetworkReadMeter {
    private var previous: (bytes: UInt32, at: Double)?
    mutating func observe(bytes: UInt32, at: Double) -> Double? {
        guard at.isFinite else { return nil }
        defer { previous = (bytes, at) }
        guard let previous, at > previous.at, bytes >= previous.bytes else { return nil }
        return Double(bytes - previous.bytes) / (at - previous.at)
    }
}
