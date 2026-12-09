import Foundation
import Observation

/// One observable source of truth. Each durable write contains both config and credentials.
@MainActor @Observable
final class ConfigStore {
    private(set) var snapshot = ConfigSnapshot()
    var config: AppConfig { snapshot.config }
    var errorMessage: String?
    private(set) var restoreRevision = UUID()
    private(set) var isReadable = true
    @ObservationIgnored private let writer: ConfigWriter
    @ObservationIgnored private var writeGeneration = 0

    init(directory: URL? = nil) {
        let disk = ConfigDisk(directory: directory)
        writer = ConfigWriter(disk: disk)
        do { snapshot = try disk.load() }
        catch {
            isReadable = false
            errorMessage = "读取配置失败：\(error.localizedDescription)"
        }
    }

    func password(for id: UUID) -> String { snapshot.passwords[id] ?? "" }

    func update(_ change: (inout AppConfig) -> Void) {
        var next = config
        change(&next)
        guard next != config else { return }
        do { try replace(next) }
        catch { errorMessage = "保存配置失败：\(error.localizedDescription)" }
    }

    func saveServer(_ server: SMBServer, password: String) throws {
        try requireReadable()
        let server = try server.normalized()
        var next = snapshot
        next.config.upsert(server)
        next.passwords[server.id] = password
        try commit(next, immediately: true)
    }

    func removeServer(_ id: UUID) throws {
        try requireReadable()
        var next = snapshot
        next.config.servers.removeAll { $0.id == id }
        next.config.videos.removeAll { $0.reference.serverID == id }
        next.config.segmentOrder = next.config.favorites().map(\.id)
        if next.config.lastDirectory?.serverID == id { next.config.lastDirectory = nil }
        next.passwords.removeValue(forKey: id)
        try commit(next, immediately: true)
    }

    func replace(_ config: AppConfig) throws {
        try requireReadable()
        var next = snapshot
        next.config = config
        next.alignPasswords()
        try commit(next, immediately: false)
    }

    func exportBackup(scope: ConfigBackup.Scope) throws -> Data {
        try requireReadable()
        return try ConfigBackup.encode(snapshot, scope: scope)
    }

    /// The caller has confirmed the scope. Full imports may recover an unreadable store;
    /// connection-only imports must never erase a library that could not be loaded.
    func restoreBackup(_ backup: ConfigBackup, preserveCloudDate: Bool = false) throws {
        if backup.scope == .connections { try requireReadable() }
        var next = backup.restoring(over: snapshot)
        next.modifiedAt = preserveCloudDate && backup.scope == .full ? (backup.snapshot.modifiedAt ?? Date()) : Date()
        try writer.restore(next)
        writeGeneration += 1
        snapshot = next
        isReadable = true
        errorMessage = nil
        restoreRevision = UUID()
    }

    func rememberVideo(_ reference: MediaReference, bookmark: Data? = nil, item: MediaItem? = nil) throws -> VideoRecord {
        var next = config
        let id = next.rememberVideo(reference, bookmark: bookmark)
        if let item { next.updateVideo(id) { $0.updateMetadata(item) } }
        try replace(next)
        guard let record = next.videos.first(where: { $0.id == id }) else { throw AppFailure("保存视频记录失败。") }
        return record
    }

    func flush() { writer.flush() }

    private func requireReadable() throws {
        guard isReadable else { throw AppFailure("当前配置无法读取，请导入完整备份恢复，未覆盖原文件。") }
    }

    private func commit(_ candidate: ConfigSnapshot, immediately: Bool) throws {
        guard candidate != snapshot else { return }
        var next = candidate
        next.modifiedAt = Date()
        if immediately {
            try writer.restore(next)
            writeGeneration += 1
            snapshot = next
        } else {
            snapshot = next
            writeGeneration += 1
            let generation = writeGeneration
            writer.submit(next) { [weak self] error in
                guard let error else { return }
                Task { @MainActor in
                    guard let self, self.writeGeneration == generation else { return }
                    self.errorMessage = "保存配置失败：\(error.localizedDescription)"
                }
            }
        }
    }
}
