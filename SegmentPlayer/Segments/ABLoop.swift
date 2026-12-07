import Foundation

struct ABRange: Equatable {
    var start: Double
    var end: Double

    func isValid(duration: Double) -> Bool {
        start.isFinite && end.isFinite && duration.isFinite && duration > 0 &&
        start >= 0 && end <= duration + 0.001 && end - start >= 0.2 - 0.000001
    }
    func contains(_ time: Double) -> Bool { time >= start && time < end }
}

/// A single interval loop. The playback session owns seeks and media transitions;
/// this logic never calls VLC and can be reused by a multi-video queue.
struct ABLoop: Equatable {
    private(set) var range: ABRange?
    private(set) var completed = 0
    private(set) var waitingForSeek = false

    mutating func start(_ range: ABRange) {
        self.range = range
        completed = 0
        waitingForSeek = true
    }
    mutating func stop() {
        range = nil
        completed = 0
        waitingForSeek = false
    }
    /// Return the next seek target only once per completed pass. A stale VLC time
    /// reported after a seek must not count as another completed pass.
    mutating func nextSeek(position: Double, playing: Bool, seeking: Bool, ended: Bool) -> Double? {
        guard let range else { return nil }
        if waitingForSeek {
            guard !seeking else { return nil }
            // An EOF event can arrive while a loop seek is pending. Reopen at A without
            // counting an unconfirmed pass. Opening/buffering cannot arm the scheduler.
            if ended { return range.start }
            guard playing, position >= max(0, range.start - 0.18), position < range.end else { return nil }
            waitingForSeek = false
        }
        guard !seeking, playing || ended, ended || position >= range.end else { return nil }
        completed += 1
        waitingForSeek = true
        return range.start
    }
    /// A manual seek inside the interval re-arms it without counting a pass.
    mutating func didSeek() { waitingForSeek = true }
}
