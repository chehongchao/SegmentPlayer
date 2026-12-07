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
    var verticalPosition: Double = 0.78
    var background = false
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
