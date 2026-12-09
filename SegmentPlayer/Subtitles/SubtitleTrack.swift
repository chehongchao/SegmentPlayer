import Foundation

struct Cue: Codable, Equatable {
    var start: Double
    var end: Double
    var text: String
}

enum SubtitleColor: String, Codable, CaseIterable, Identifiable {
    case white, yellow, cyan, green
    var id: Self { self }
    var title: String {
        switch self {
        case .white: return "白色"
        case .yellow: return "黄色"
        case .cyan: return "青色"
        case .green: return "绿色"
        }
    }
}

struct SubtitleStyle: Codable, Equatable {
    var color: SubtitleColor = .white
    var size: Double = 22
    /// Fraction of the visible video height, measured from the top.
    /// nil follows the global position; a value is a per-track adjustment.
    var verticalPosition: Double?
    var background = false
}

/// Shared normalized coordinates for the player, settings and backup validation.
/// The last automatic text track is anchored at the global position. Other text
/// tracks are laid out above it using measured heights, not a fixed line count.
enum SubtitlePlacement {
    static let defaultPosition = 0.86
    static let range = 0.06...0.94
    static let gap = 6.0

    static func normalized(_ value: Double) -> Double {
        value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : defaultPosition
    }
    static func percent(_ value: Double) -> Int { Int((normalized(value) * 100).rounded()) }

    static func nominal(global: Double, index: Int, count: Int, embedded: Bool) -> Double {
        normalized(global - (embedded || index < count - 1 ? 0.12 : 0))
    }

    static func centers(height: Double, heights: [Double], overrides: [Double?],
                        global: Double, embedded: Bool) -> [Double] {
        guard height.isFinite, height > 0, heights.count == overrides.count, !heights.isEmpty else { return [] }
        let sizes = heights.map { $0.isFinite ? max(0, $0) : 0 }
        func fit(_ center: Double, _ size: Double) -> Double {
            let half = min(height, size) / 2
            return min(height - half, max(half, center))
        }
        var result = sizes.indices.map { i in
            fit(normalized(overrides[i] ?? nominal(global: global, index: i, count: sizes.count, embedded: embedded)) * height, sizes[i])
        }
        // The session allows at most two enabled tracks. Preserve explicit positions;
        // for two automatic tracks, move the group as needed to keep it within the frame.
        if !embedded, sizes.count == 2, overrides.allSatisfy({ $0 == nil }) {
            let total = sizes[0] + gap + sizes[1]
            if total <= height {
                let bottom = min(height, max(total, normalized(global) * height + sizes[1] / 2))
                result[1] = bottom - sizes[1] / 2
                result[0] = bottom - sizes[1] - gap - sizes[0] / 2
            }
        } else if embedded, sizes.count == 1, overrides[0] == nil {
            // Leave space above the native subtitle's anchor for a companion text track.
            result[0] = fit(normalized(global) * height - max(height * 0.12, sizes[0] / 2 + gap), sizes[0])
        }
        return result
    }
}

struct SubtitleTrack: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var cues: [Cue]
    var offset: Double = 0 // positive = display later
    var enabled: Bool = true
    var style = SubtitleStyle()
    var source: MediaReference?

    func text(at time: Double) -> String {
        guard enabled else { return "" }
        return CueIndex(cues).text(at: time - offset)
    }
}

/// Built once per imported track. Prefix maxima preserve overlapping cues, unlike a simple
/// binary search of start times followed by checking only the last subtitle.
struct CueIndex {
    private let cues: [Cue]
    private let latestEnds: [Double]

    init(_ cues: [Cue]) {
        self.cues = cues.sorted { $0.start < $1.start }
        var maximum = -Double.infinity
        latestEnds = self.cues.map { cue in
            maximum = max(maximum, cue.end)
            return maximum
        }
    }

    func text(at time: Double) -> String {
        guard time.isFinite, !cues.isEmpty else { return "" }
        var low = 0, high = cues.count
        while low < high {
            let mid = (low + high) / 2
            if cues[mid].start <= time { low = mid + 1 } else { high = mid }
        }
        var i = low - 1
        var lines: [String] = []
        while i >= 0 && latestEnds[i] > time {
            if cues[i].end > time { lines.append(cues[i].text) }
            i -= 1
        }
        return lines.reversed().joined(separator: "\n")
    }
}

/// Match Movie.srt and language suffixes such as Movie.zh.ass, not Movie2.srt.
enum SubtitleMatching {
    static func matches(videoName: String, subtitleName: String) -> Bool {
        guard MediaKind.classify(subtitleName) == .subtitle else { return false }
        let video = (videoName as NSString).deletingPathExtension.lowercased()
        let subtitle = (subtitleName as NSString).deletingPathExtension.lowercased()
        return subtitle == video || [".", "-", "_", " "].contains { subtitle.hasPrefix(video + $0) }
    }
    static func preferred(_ names: [String], videoName: String) -> [String] {
        let stem = (videoName as NSString).deletingPathExtension.lowercased()
        return names.filter { matches(videoName: videoName, subtitleName: $0) }.sorted { a, b in
            let exactA = (a as NSString).deletingPathExtension.lowercased() == stem
            let exactB = (b as NSString).deletingPathExtension.lowercased() == stem
            if exactA != exactB { return exactA }
            return a.localizedStandardCompare(b) == .orderedAscending
        }
    }
}
