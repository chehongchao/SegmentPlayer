import Foundation

/// Foundation-only disk I/O, independent of UI observation and playback.
struct ConfigDisk {
    let directory: URL

    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SegmentPlayer", isDirectory: true)
    }

    func load() throws -> ConfigSnapshot {
        if let snapshot = try read(ConfigSnapshot.self, name: "state.json") {
            try snapshot.validatePasswords()
            return snapshot
        }
        // Preserve actual user data on an in-place app update. Once committed, the old
        // two-file store is removed; it is never used as a fallback for a broken snapshot.
        let oldConfig = try read(AppConfig.self, name: "config.json")
        let oldPasswords = try read([UUID: String].self, name: "credentials.json")
        guard let config = oldConfig else {
            if oldPasswords != nil { throw AppFailure("找不到服务器配置，未覆盖现有密码文件。") }
            return ConfigSnapshot()
        }
        let dates = ["config.json", "credentials.json"].compactMap {
            try? directory.appendingPathComponent($0).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        }
        var snapshot = ConfigSnapshot(config: config, passwords: oldPasswords ?? [:], modifiedAt: dates.max() ?? Date())
        snapshot.alignPasswords()
        try save(snapshot)
        return snapshot
    }

    func save(_ snapshot: ConfigSnapshot) throws {
        try snapshot.validatePasswords()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(snapshot).write(to: directory.appendingPathComponent("state.json"), options: .atomic)
        for name in ["config.json", "credentials.json"] {
            let url = directory.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) { try? FileManager.default.removeItem(at: url) }
        }
    }

    private func read<T: Decodable>(_ type: T.Type, name: String) throws -> T? {
        let url = directory.appendingPathComponent(name)
        do { return try JSONDecoder().decode(type, from: Data(contentsOf: url)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }
}

/// Ordered atomic snapshots, including passwords. Confirmed restores and server edits
/// are barriers behind all earlier playback checkpoints.
final class ConfigWriter {
    private let disk: ConfigDisk
    private let queue = DispatchQueue(label: "SegmentPlayer.config", qos: .utility)
    init(disk: ConfigDisk) { self.disk = disk }
    func submit(_ snapshot: ConfigSnapshot, completion: @escaping (Error?) -> Void) {
        queue.async { [disk] in
            do { try disk.save(snapshot); completion(nil) }
            catch { completion(error) }
        }
    }
    func restore(_ snapshot: ConfigSnapshot) throws {
        try queue.sync { try disk.save(snapshot) }
    }
    func flush() { queue.sync {} }
}
