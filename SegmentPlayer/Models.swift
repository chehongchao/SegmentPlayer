import Foundation

struct Segment: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var start: Double
    var end: Double
    var repeats: Int = 1 // 0 means unlimited (single-segment mode)
    var speed: Double = 1

    var isValid: Bool {
        start.isFinite && end.isFinite && start >= 0 && end - start >= 0.2 &&
        (0...999).contains(repeats) && speed.isFinite && (0.25...2).contains(speed)
    }
}

struct Cue: Codable, Equatable {
    var start: Double
    var end: Double
    var text: String
}

struct SubtitleTrack: Codable, Equatable {
    var name: String
    var cues: [Cue]
    var offset: Double = 0 // positive = display later
    var enabled: Bool = true

    func text(at time: Double) -> String {
        guard enabled else { return "" }
        let t = time - offset
        return cues.filter { $0.start <= t && t < $0.end }.map(\.text).joined(separator: "\n")
    }
}

struct VideoRecord: Codable, Identifiable {
    var id = UUID()
    var name: String
    var fingerprint: String
    var bookmark: Data?
    var position: Double = 0
    var segments: [Segment] = []
    var subtitles: [SubtitleTrack] = []
}

struct SegmentBackup: Codable {
    var version = 1
    var video: String
    var segments: [Segment]
}

struct LibraryData: Codable {
    var version = 1
    var videos: [VideoRecord] = []
}

func timeString(_ seconds: Double, precise: Bool = true) -> String {
    guard seconds.isFinite, seconds >= 0, seconds < 360000000 else { return "00:00:00" }
    let total = Int((seconds * 1000).rounded())
    let main = String(format: "%02d:%02d:%02d", total / 3600000, total / 60000 % 60, total / 1000 % 60)
    return precise ? main + String(format: ".%03d", total % 1000) : main
}

func parseTime(_ string: String) -> Double? {
    let parts = string.trimmingCharacters(in: .whitespacesAndNewlines)
        .replacingOccurrences(of: ",", with: ".").split(separator: ":", omittingEmptySubsequences: false)
    guard (1...3).contains(parts.count) else { return nil }
    var result: Double = 0
    for (index, part) in parts.enumerated() {
        guard let value = Double(part), value.isFinite, value >= 0 else { return nil }
        if index > 0 && value >= 60 { return nil }
        if index < parts.count - 1 && value.rounded(.down) != value { return nil }
        result = result * 60 + value
    }
    return result.isFinite && result < 360000000 ? result : nil
}

struct AppFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
