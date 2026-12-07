import Foundation
import Observation

/// One observable source of truth. Writes are atomic and occur only on business-data changes.
@MainActor @Observable
final class ConfigStore {
    private(set) var config = AppConfig()
    var errorMessage: String?
    private(set) var restoreRevision = UUID()
    @ObservationIgnored private let disk: ConfigDisk
    @ObservationIgnored private let writer: ConfigWriter
    @ObservationIgnored private var writeGeneration = 0
    @ObservationIgnored private var credentials: [UUID: String] = [:]
    @ObservationIgnored private var configReadable = true
    @ObservationIgnored private var credentialsReadable = true

    init(directory: URL? = nil) {
        let disk = ConfigDisk(directory: directory)
        self.disk = disk
        writer = ConfigWriter(disk: disk)
        do { config = try disk.loadConfig() }
        catch {
            configReadable = false
            errorMessage = "读取配置失败：\(error.localizedDescription)"
        }
        do { credentials = try disk.loadCredentials() }
        catch {
            credentialsReadable = false
            errorMessage = "读取服务器密码失败：\(error.localizedDescription)"
        }
    }

    func password(for id: UUID) -> String { credentials[id] ?? "" }

    func update(_ change: (inout AppConfig) -> Void) {
        var next = config
        change(&next)
        guard next != config else { return }
        do { try replace(next) }
        catch { errorMessage = "保存配置失败：\(error.localizedDescription)" }
    }

    func saveServer(_ server: SMBServer, password: String) throws {
        let server = try server.normalized()
        var next = config
        next.upsert(server)
        guard configReadable, credentialsReadable else { throw AppFailure("配置读取失败，无法保存。") }
        var secrets = credentials
        secrets[server.id] = password
        try disk.saveCredentials(secrets)
        credentials = secrets
        try replace(next)
    }

    func removeServer(_ id: UUID) throws {
        guard credentialsReadable, configReadable else { throw AppFailure("配置读取失败，无法保存。") }
        var next = config
        next.servers.removeAll { $0.id == id }
        next.videos.removeAll { $0.reference.serverID == id }
        next.segmentOrder = next.favorites().map(\.id)
        if next.lastDirectory?.serverID == id { next.lastDirectory = nil }
        var secrets = credentials
        secrets.removeValue(forKey: id)
        try replace(next)
        try disk.saveCredentials(secrets)
        credentials = secrets
    }

    func replace(_ next: AppConfig) throws {
        guard configReadable else { throw AppFailure("原配置无法读取，未覆盖原文件。") }
        config = next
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

    func exportBackup() throws -> Data {
        guard configReadable else { throw AppFailure("当前配置无法读取，不能导出空备份。") }
        return try ConfigBackup.encode(config)
    }

    /// Called only after the user confirms replacing the full library. A valid import can
    /// also recover an unreadable config. Device passwords stay in their own file.
    func restoreBackup(_ data: Data) throws {
        var next = try ConfigBackup.decode(data)
        // Keep a current device authorization only for the exact same local reference.
        for i in next.videos.indices {
            if case .local = next.videos[i].reference {
                next.videos[i].bookmark = config.video(next.videos[i].reference)?.bookmark
            }
        }
        try writer.restore(next)
        writeGeneration += 1
        config = next
        configReadable = true
        errorMessage = nil
        restoreRevision = UUID()
    }

    func rememberVideo(_ reference: MediaReference, bookmark: Data? = nil, item: MediaItem? = nil) throws -> VideoRecord {
        var next = config
        let id = next.rememberVideo(reference, bookmark: bookmark)
        if let item { next.updateVideo(id) { $0.updateMetadata(item) } }
        if next != config { try replace(next) }
        guard let record = next.videos.first(where: { $0.id == id }) else { throw AppFailure("保存视频记录失败。") }
        return record
    }

}
