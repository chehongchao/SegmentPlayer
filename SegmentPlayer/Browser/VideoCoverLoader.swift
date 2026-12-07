import Foundation
import Observation
import UIKit
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

/// Preview work is independent of playback and never creates a viewing record. A single
/// native job is allowed in flight. Unseen cells cancel their waits; no new job starts
/// during media presentation. VLCKit 3.7 has no public thumbnail cancellation API.
@MainActor @Observable
final class VideoCoverLoader {
    private(set) var revision = UUID()
    @ObservationIgnored private var busy = false
    private(set) var suspended = false
    @ObservationIgnored private var failed: [VideoCoverKey: Date] = [:]
    @ObservationIgnored private let disk = VideoCoverDisk()

    func setSuspended(_ value: Bool) { if suspended != value { suspended = value } }

    func load(_ key: VideoCoverKey, duration: Double, source: () throws -> (PlaybackRequest, URL?)) async throws -> UIImage {
        let initialRevision = revision
        if let image = await disk.cached(key) {
            guard revision == initialRevision else { throw CancellationError() }
            try Task.checkCancellation()
            return image
        }
        while busy {
            try Task.checkCancellation()
            guard !suspended, revision == initialRevision else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(180))
        }
        try Task.checkCancellation()
        guard !suspended, revision == initialRevision else { throw CancellationError() }
        if let until = failed[key], Date() < until { throw AppFailure("暂时无法生成视频封面。") }
        busy = true
        defer { busy = false }
        // A previous cell may have generated the same preview while this cell waited.
        if let image = await disk.cached(key) {
            guard revision == initialRevision else { throw CancellationError() }
            try Task.checkCancellation()
            return image
        }
        try Task.checkCancellation()
        guard !suspended, revision == initialRevision else { throw CancellationError() }
        let (request, localAccess) = try source()
        defer { if let localAccess { localAccess.stopAccessingSecurityScopedResource() } }
        let startedRevision = revision
        let first = await generate(request, duration: duration, time: key.time, retry: false)
        var image = first
        // Retry just once for a nearly black automatic frame. Never change a chosen custom frame.
        if key.time == nil, !suspended, !Task.isCancelled, revision == startedRevision,
           let first, await disk.isNearlyBlack(first) {
            try await Task.sleep(for: .milliseconds(300))
            if !suspended && revision == startedRevision {
                if let next = await generate(request, duration: duration, time: nil, retry: true) { image = next }
            }
        }
        guard revision == startedRevision else { throw CancellationError() }
        guard let image else {
            failed[key] = Date().addingTimeInterval(60)
            // Bound transient failure memory on very large directories.
            if failed.count > 512 { failed = failed.filter { $0.value > Date() }; if failed.count > 512 { failed.removeAll() } }
            throw AppFailure("无法生成视频封面。")
        }
        // Cache a completed in-flight job even if the cell has just scrolled away.
        try await saveSnapshot(image, key: key)
        try Task.checkCancellation()
        guard revision == startedRevision else { throw CancellationError() }
        return image
    }

    func saveSnapshot(_ image: UIImage, key: VideoCoverKey) async throws {
        try await disk.save(image, key: key)
        failed.removeValue(forKey: key)
    }

    func clear() async throws {
        // An old job may finish later; its result must not repopulate the cleared cache.
        revision = UUID()
        failed.removeAll()
        try await disk.clear()
    }

    private func generate(_ request: PlaybackRequest, duration: Double, time: Double?, retry: Bool) async -> UIImage? {
        await withCheckedContinuation { continuation in
            SPGenerateVideoCover(request.makeMedia(), duration, time ?? -1, retry) { image in
                continuation.resume(returning: image)
            }
        }
    }
}

/// Serial non-main-actor disk/cache work; VLC creation stays on the main actor.
private actor VideoCoverDisk {
    private let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("VideoCovers", isDirectory: true)
    private static let budget: Int64 = 256 * 1024 * 1024
    func save(_ image: UIImage, key: VideoCoverKey) throws {
        guard let cg = image.cgImage, cg.width > 0, cg.height > 0 else { throw AppFailure("视频封面无效。") }
        let scale = min(1, 480.0 / Double(max(cg.width, cg.height)))
        let width = max(1, Int((Double(cg.width) * scale).rounded()))
        let height = max(1, Int((Double(cg.height) * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw AppFailure("无法处理视频封面。")
        }
        context.interpolationQuality = .medium
        context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        guard let reduced = context.makeImage(), let output = CGImageDestinationCreateWithData(data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw AppFailure("无法编码视频封面。")
        }
        CGImageDestinationAddImage(output, reduced, [kCGImageDestinationLossyCompressionQuality: 0.78] as CFDictionary)
        guard CGImageDestinationFinalize(output) else { throw AppFailure("无法编码视频封面。") }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try (data as Data).write(to: file(key), options: .atomic)
        trimCache()
    }
    func clear() throws {
        if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
    }
    private func file(_ key: VideoCoverKey) -> URL {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let hash = SHA256.hash(data: (try? encoder.encode(key)) ?? Data())
        let name = hash.map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(name + ".jpg")
    }
    func cached(_ key: VideoCoverKey) -> UIImage? {
        let url = file(key)
        guard let image = UIImage(contentsOfFile: url.path) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return image
    }
    private func trimCache() {
        let manager = FileManager.default
        guard let urls = try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) else { return }
        let entries = urls.compactMap { url -> (URL, Int64, Date)? in
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]), let size = values.fileSize else { return nil }
            return (url, Int64(size), values.contentModificationDate ?? .distantPast)
        }.sorted { $0.2 < $1.2 }
        var total = entries.reduce(Int64(0)) { $0 + $1.1 }
        for (url, size, _) in entries where total > Self.budget {
            do { try manager.removeItem(at: url); total -= size } catch { continue }
        }
    }
    func isNearlyBlack(_ image: UIImage) -> Bool {
        guard let cg = image.cgImage else { return false }
        var pixels = [UInt8](repeating: 0, count: 16 * 16 * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(cg, in: CGRect(x: 0, y: 0, width: 16, height: 16))
            return true
        }
        guard drawn else { return false }
        let bright = stride(from: 0, to: pixels.count, by: 4).filter { max(pixels[$0], max(pixels[$0 + 1], pixels[$0 + 2])) > 28 }.count
        return bright < 13
    }
}
