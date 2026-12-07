import Foundation

/// A replacement at the same path gets a new key; the chosen frame time is portable.
struct VideoCoverKey: Codable, Hashable {
    let reference: MediaReference
    let size: Int64?
    let modified: Date?
    let time: Double?
    let revision: UUID?

    init(item: MediaItem, record: VideoRecord?) {
        reference = item.reference
        size = item.size ?? record?.fileSize
        modified = item.modified ?? record?.fileModified
        time = record?.coverTime
        revision = record?.coverRevision
    }
    static func automaticTime(duration: Double) -> Double {
        guard duration.isFinite, duration > 0 else { return 0 }
        return min(duration * 0.1, 300)
    }
}
