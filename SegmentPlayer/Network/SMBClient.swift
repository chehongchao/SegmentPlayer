import Foundation
import AMSMB2

/// Read-only access to Windows shares. VLC opens the same SMB path directly for video playback.
struct SMBClient {
    let server: SMBServer
    let password: String

    private func manager() throws -> SMB2Manager {
        guard let url = server.endpoint,
              let manager = SMB2Manager(url: url, domain: server.domain,
                  credential: URLCredential(user: server.login, password: password, persistence: .forSession)) else {
            throw AppFailure("SMB 服务器地址无效。")
        }
        manager.timeout = 25
        return manager
    }

    func shares() async throws -> [ShareItem] {
        let client = try manager()
        let result = try await client.listShares()
        try Task.checkCancellation()
        return result.map { ShareItem(name: $0.name, comment: $0.comment) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func list(_ location: DirectoryLocation) async throws -> [MediaItem] {
        guard location.serverID == server.id, SMBPath.isComponent(location.share) else {
            throw AppFailure("共享目录无效。")
        }
        let path = try SMBPath.canonical(location.path)
        let client = try manager()
        try await client.connectShare(name: location.share)
        try Task.checkCancellation()
        let entries = try await client.contentsOfDirectory(atPath: "/" + path)
        try Task.checkCancellation()
        return try entries.compactMap { entry in
            guard let name = entry[.nameKey] as? String, SMBPath.isComponent(name) else { return nil }
            let folder = (entry[.fileResourceTypeKey] as? URLFileResourceType) == .directory ||
                (entry[.isDirectoryKey] as? Bool) == true
            return MediaItem(
                reference: .smb(serverID: server.id, share: location.share, path: try SMBPath.child(path, name)),
                kind: .classify(name, isDirectory: folder),
                size: (entry[.fileSizeKey] as? NSNumber)?.int64Value ?? (entry[.fileSizeKey] as? Int64),
                modified: entry[.contentModificationDateKey] as? Date
            )
        }
    }

    /// Small assets such as subtitles and images. Never use this to read an entire video.
    func readFile(_ reference: MediaReference) async throws -> Data {
        guard case let .smb(id, share, path) = reference, id == server.id, SMBPath.isComponent(share) else {
            throw AppFailure("共享文件无效。")
        }
        let client = try manager()
        try await client.connectShare(name: share)
        try Task.checkCancellation()
        let canonicalPath = "/" + (try SMBPath.canonical(path))
        let cancellation = SMBCancellation()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let data = try await client.contents(atPath: canonicalPath, range: Range<UInt64>?.none,
                                                  progress: { _, _ in !cancellation.isCancelled })
            try Task.checkCancellation()
            return data
        } onCancel: { cancellation.cancel() }
    }
}

/// The library invokes its progress closure on a worker queue, not the awaiting Swift Task.
private final class SMBCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
}
