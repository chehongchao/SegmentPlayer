import Foundation

/// Foundation-only disk I/O, independent of UI observation and playback.
struct ConfigDisk {
    let directory: URL

    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SegmentPlayer", isDirectory: true)
    }
    func loadConfig() throws -> AppConfig {
        try read(AppConfig.self, name: "config.json") ?? AppConfig()
    }
    func loadCredentials() throws -> [UUID: String] {
        try read([UUID: String].self, name: "credentials.json") ?? [:]
    }
    func saveConfig(_ config: AppConfig) throws { try write(config, name: "config.json") }
    func saveCredentials(_ credentials: [UUID: String]) throws { try write(credentials, name: "credentials.json") }

    private func read<T: Decodable>(_ type: T.Type, name: String) throws -> T? {
        let url = directory.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }
    private func write<T: Encodable>(_ value: T, name: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(value).write(to: directory.appendingPathComponent(name), options: .atomic)
    }
}

/// Ordered atomic snapshots. The caller owns the in-memory state; encoding and disk I/O
/// run on one utility queue. A confirmed restore is a barrier behind previous writes.
final class ConfigWriter {
    private let disk: ConfigDisk
    private let queue = DispatchQueue(label: "SegmentPlayer.config", qos: .utility)
    init(disk: ConfigDisk) { self.disk = disk }
    func submit(_ config: AppConfig, completion: @escaping (Error?) -> Void) {
        queue.async { [disk] in
            do { try disk.saveConfig(config); completion(nil) }
            catch { completion(error) }
        }
    }
    func restore(_ config: AppConfig) throws {
        try queue.sync { try disk.saveConfig(config) }
    }
    func flush() { queue.sync {} }
}
