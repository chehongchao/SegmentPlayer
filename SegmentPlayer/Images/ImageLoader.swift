import Foundation
import UIKit
import ImageIO
import UniformTypeIdentifiers

/// UIImage is immutable here and shared between the decoding actor and UI.
struct DecodedImage: @unchecked Sendable {
    let image: UIImage
    let pixelWidth: Int
    let pixelHeight: Int
    let frameCount: Int
    let cost: Int
}

private enum ImageDecoder {
    static func decode(_ data: Data, rendition: ImageRendition) throws -> DecodedImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0 else { throw AppFailure("无法识别此图片格式，或文件已损坏。") }
        let count = CGImageSourceGetCount(source)
        let isGIF = (CGImageSourceGetType(source) as String?) == UTType.gif.identifier
        let primary = isGIF ? 0 : CGImageSourceGetPrimaryImageIndex(source)
        let index = primary < count ? primary : 0
        let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
        let rawWidth = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let rawHeight = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let width = (5...8).contains(orientation) ? rawHeight : rawWidth
        let height = (5...8).contains(orientation) ? rawWidth : rawHeight

        func frame(_ index: Int, limit: Int) throws -> CGImage {
            try Task.checkCancellation()
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: limit,
                kCGImageSourceShouldCacheImmediately: true
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else {
                throw AppFailure("图片解码失败。")
            }
            return image
        }
        if isGIF && count > 1 && rendition == .display {
            var delays: [Double] = []
            delays.reserveCapacity(count)
            for i in 0..<count {
                try Task.checkCancellation()
                let metadata = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any]
                let gif = metadata?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
                let delay = (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? NSNumber)?.doubleValue
                    ?? (gif?[kCGImagePropertyGIFDelayTime] as? NSNumber)?.doubleValue ?? 0.1
                delays.append(delay)
            }
            let timeline = GIFTimeline(delays: delays)
            // Bound decoded animation pixels (about 48 MB at 4 bytes per pixel).
            let limit = min(1200, max(1, Int(sqrt(12_000_000.0 / Double(timeline.frames.count)))))
            var slots: [UIImage] = []
            var cost = 0
            for entry in timeline.frames {
                let cg = try frame(entry.index, limit: limit)
                let image = UIImage(cgImage: cg)
                cost += cg.bytesPerRow * cg.height
                slots.append(contentsOf: repeatElement(image, count: entry.slots))
            }
            guard let image = UIImage.animatedImage(with: slots, duration: timeline.duration) else {
                throw AppFailure("GIF 动画解码失败。")
            }
            return DecodedImage(image: image, pixelWidth: width > 0 ? width : Int(image.size.width), pixelHeight: height > 0 ? height : Int(image.size.height), frameCount: count, cost: cost)
        }
        let cg = try frame(index, limit: rendition.maxPixels)
        return DecodedImage(image: UIImage(cgImage: cg), pixelWidth: width > 0 ? width : cg.width,
                            pixelHeight: height > 0 ? height : cg.height, frameCount: isGIF ? count : 1,
                            cost: cg.bytesPerRow * cg.height)
    }
}

/// One bounded, in-memory cache and request scheduler shared by directory grids and the gallery.
/// Only visible thumbnails and the current/adjacent pictures are requested; videos never enter here.
actor ImageLoader {
    enum Source { case smb(SMBClient), local(URL) }
    private final class Key: NSObject {
        let value: ImageCacheKey
        init(_ value: ImageCacheKey) { self.value = value }
        override var hash: Int { value.hashValue }
        override func isEqual(_ object: Any?) -> Bool { (object as? Key)?.value == value }
    }
    private final class Box { let value: DecodedImage; init(_ value: DecodedImage) { self.value = value } }
    private struct Waiter {
        let id: UUID
        let priority: Bool
        let continuation: CheckedContinuation<Void, Error>
    }
    private let thumbnails = NSCache<Key, Box>()
    private let pictures = NSCache<Key, Box>()
    private var running = 0
    private var waiters: [Waiter] = []
    private var revision = UUID()

    init() {
        thumbnails.totalCostLimit = 24 * 1024 * 1024
        thumbnails.countLimit = 180
        pictures.totalCostLimit = 112 * 1024 * 1024
        pictures.countLimit = 4
    }

    func clear() {
        thumbnails.removeAllObjects()
        pictures.removeAllObjects()
        revision = UUID()
    }

    func load(_ item: MediaItem, rendition: ImageRendition, source: Source, priority: Bool = false) async throws -> DecodedImage {
        guard item.kind == .image else { throw AppFailure("请选择图片文件。") }
        try Task.checkCancellation()
        let key = Key(ImageCacheKey(item: item, rendition: rendition))
        let cache = rendition == .thumbnail ? thumbnails : pictures
        if let hit = cache.object(forKey: key) { return hit.value }
        let startRevision = revision
        try await acquire(priority: priority)
        defer { release() }
        try Task.checkCancellation()
        if let hit = cache.object(forKey: key) { return hit.value }
        let data: Data
        switch source {
        case .smb(let client): data = try await client.readFile(item.reference)
        case .local(let url):
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            data = try Data(contentsOf: url)
        }
        try Task.checkCancellation()
        // Decode off the main actor, without blocking admission or other network completions.
        let work = Task.detached(priority: priority ? .userInitiated : .utility) {
            try ImageDecoder.decode(data, rendition: rendition)
        }
        let image = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        try Task.checkCancellation()
        if revision == startRevision { cache.setObject(Box(image), forKey: key, cost: image.cost) }
        return image
    }

    private func acquire(priority: Bool) async throws {
        try Task.checkCancellation()
        if running < 3 { running += 1; return }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled { continuation.resume(throwing: CancellationError()); return }
                waiters.append(Waiter(id: id, priority: priority, continuation: continuation))
            }
        } onCancel: { Task { await self.cancelWaiter(id) } }
    }
    private func cancelWaiter(_ id: UUID) {
        if let index = waiters.firstIndex(where: { $0.id == id }) {
            waiters.remove(at: index).continuation.resume(throwing: CancellationError())
        }
    }
    private func release() {
        if waiters.isEmpty { running -= 1; return }
        let index = waiters.firstIndex(where: \.priority) ?? 0
        waiters.remove(at: index).continuation.resume()
    }
}
