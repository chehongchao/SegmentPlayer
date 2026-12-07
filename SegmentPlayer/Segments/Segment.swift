import Foundation

struct Segment: Codable, Identifiable, Equatable {
    var id = UUID()
    var number: Int
    var title: String = ""
    var start: Double
    var end: Double
    var repeats: Int = 1
    var speed: Double = 1
    var collectionID: UUID?

    var isValid: Bool {
        number > 0 && start.isFinite && end.isFinite && start >= 0 && end - start >= 0.2 - 0.000001 &&
        (1...999).contains(repeats) && speed.isFinite && (0.25...3).contains(speed)
    }
    func displayName(video: MediaReference) -> String {
        let label = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return video.stem + " - " + (label.isEmpty ? String(format: "片段 %03d", number) : label)
    }
}

struct SegmentCollection: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
}
