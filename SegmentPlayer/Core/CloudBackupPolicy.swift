import Foundation

/// Backup, not a multi-device merge engine. A new installation must discover cloud
/// data before publishing anything; existing divergent data is never silently restored.
enum CloudBackupPolicy {
    enum Decision: Equatable { case idle, upload, restore, review }

    static func isPristine(_ snapshot: ConfigSnapshot) -> Bool {
        snapshot.modifiedAt == nil && snapshot.config == AppConfig() && snapshot.passwords.isEmpty
    }

    static func matches(_ local: ConfigSnapshot, _ backup: ConfigBackup) -> Bool {
        guard local.passwords == backup.snapshot.passwords else { return false }
        if backup.scope == .connections { return local.config.servers == backup.snapshot.config.servers }
        var portable = local.config.portableCopy()
        portable.segmentOrder = portable.favorites().map(\.id)
        return portable == backup.snapshot.config
    }

    static func decide(local: ConfigSnapshot, readable: Bool, full: ConfigBackup?, connections: ConfigBackup?, protectNewInstall: Bool) -> Decision {
        guard readable else { return .review }
        // An independently newer connection file with different content must not be
        // overwritten by an older full snapshot (e.g. interrupted concurrent edits).
        if let full, let connections,
           !matches(full.snapshot, connections),
           (connections.snapshot.modifiedAt ?? .distantPast) >= (full.snapshot.modifiedAt ?? .distantPast) {
            return .review
        }
        guard let remote = full ?? connections else {
            return isPristine(local) ? .idle : (local.modifiedAt == nil ? .review : .upload)
        }
        if isPristine(local) { return .restore }
        if matches(local, remote) {
            if full == nil || connections.map({ !matches(local, $0) }) != false { return .upload }
            return .idle
        }
        guard !protectNewInstall, let localDate = local.modifiedAt,
              let remoteDate = remote.snapshot.modifiedAt, localDate > remoteDate else { return .review }
        return .upload
    }
}
