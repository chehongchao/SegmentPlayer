import Foundation
import Observation
import Network
import UIKit

private struct CloudFile: Equatable {
    let data: Data
    let backup: ConfigBackup
    let uploaded: Bool
}

private struct CloudFiles: Equatable {
    var full: CloudFile?
    var connections: CloudFile?
    subscript(scope: ConfigBackup.Scope) -> CloudFile? { scope == .full ? full : connections }
    var uploaded: Bool { full?.uploaded == true && connections?.uploaded == true }
    var latest: Date? { full?.backup.snapshot.modifiedAt ?? connections?.backup.snapshot.modifiedAt }
    func hasSameData(as other: Self) -> Bool {
        full?.data == other.full?.data && connections?.data == other.connections?.data
    }
}

private enum CloudReadError: LocalizedError, Equatable {
    case downloading, changed, conflict, accountChanged
    var errorDescription: String? {
        switch self {
        case .downloading: return "正在等待 iCloud 下载最新备份。"
        case .changed: return "云端备份已变化，正在重新检查。"
        case .conflict: return "iCloud 文件存在冲突，已暂停自动备份。请先手动导出本地资料。"
        case .accountChanged: return "iCloud 账号已变化，正在重新检查。"
        }
    }
}

/// Coordinated file access never executes on the main actor. The metadata query
/// establishes existence even for files that have not been downloaded to the phone.
private actor CloudBackupIO {
    static let folder = "SegmentPlayerBackup"
    static func name(_ scope: ConfigBackup.Scope) -> String { scope.filename + ".json" }

    func container() -> URL? {
        // CI signs exactly one authorized ubiquity container. Passing nil selects it.
        FileManager.default.url(forUbiquityContainerIdentifier: nil)
    }

    func read(in directory: URL, discovered: Set<ConfigBackup.Scope>) throws -> CloudFiles {
        let full = try read(.full, in: directory, discovered: discovered.contains(.full))
        let connections = try read(.connections, in: directory, discovered: discovered.contains(.connections))
        return CloudFiles(full: full, connections: connections)
    }

    private func read(_ scope: ConfigBackup.Scope, in directory: URL, discovered: Bool) throws -> CloudFile? {
        let url = directory.appendingPathComponent(Self.name(scope))
        let fm = FileManager.default
        let placeholder = directory.appendingPathComponent(".\(Self.name(scope)).icloud")
        guard discovered || fm.fileExists(atPath: url.path) || fm.fileExists(atPath: placeholder.path) else { return nil }
        try Self.requireCurrent(url)
        var failure: NSError?
        var result: Result<CloudFile, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &failure) { file in
            result = Result {
                try Self.requireCurrent(file)
                let data = try Data(contentsOf: file)
                let backup = try ConfigBackup.decode(data)
                guard backup.scope == scope, backup.snapshot.modifiedAt != nil else { throw AppFailure("iCloud 备份格式或修改时间无效。") }
                let values = try file.resourceValues(forKeys: [.ubiquitousItemIsUploadedKey, .ubiquitousItemUploadingErrorKey])
                if let error = values.ubiquitousItemUploadingError { throw error }
                return CloudFile(data: data, backup: backup, uploaded: values.ubiquitousItemIsUploaded == true)
            }
        }
        if let failure { throw failure }
        guard let result else { throw AppFailure("无法读取 iCloud 备份。") }
        return try result.get()
    }

    private static func requireCurrent(_ url: URL) throws {
        // A downloaded but stale file is not a safe restore or overwrite target.
        let values = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey, .ubiquitousItemDownloadingErrorKey, .ubiquitousItemHasUnresolvedConflictsKey])
        if values?.ubiquitousItemHasUnresolvedConflicts == true { throw CloudReadError.conflict }
        if let error = values?.ubiquitousItemDownloadingError { throw error }
        guard values?.ubiquitousItemDownloadingStatus == .current else {
            try FileManager.default.startDownloadingUbiquitousItem(at: url)
            throw CloudReadError.downloading
        }
    }

    func write(_ snapshot: ConfigSnapshot, in directory: URL, expected: CloudFiles, identity: NSObject) throws {
        try Self.requireIdentity(identity)
        let full = try ConfigBackup.encode(snapshot, scope: .full)
        let connections = try ConfigBackup.encode(snapshot, scope: .connections)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Full is authoritative and is written first. If the second file fails,
        // the next pass repairs the connection snapshot from the full/local data.
        if expected.full.map({ !CloudBackupPolicy.matches(snapshot, $0.backup) }) != false {
            try replace(full, scope: .full, in: directory, expected: expected.full?.data, identity: identity)
        }
        if expected.connections.map({ !CloudBackupPolicy.matches(snapshot, $0.backup) }) != false {
            try replace(connections, scope: .connections, in: directory, expected: expected.connections?.data, identity: identity)
        }
    }

    private static func requireIdentity(_ identity: NSObject) throws {
        guard let token = FileManager.default.ubiquityIdentityToken as? NSObject, identity.isEqual(token) else { throw CloudReadError.accountChanged }
    }

    private func replace(_ data: Data, scope: ConfigBackup.Scope, in directory: URL, expected: Data?, identity: NSObject) throws {
        let url = directory.appendingPathComponent(Self.name(scope))
        var failure: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &failure) { file in
            result = Result {
                try Self.requireIdentity(identity)
                let fm = FileManager.default
                if expected != nil || fm.fileExists(atPath: file.path) || fm.fileExists(atPath: directory.appendingPathComponent(".\(Self.name(scope)).icloud").path) {
                    try Self.requireCurrent(file)
                    guard try Data(contentsOf: file) == expected else { throw CloudReadError.changed }
                }
                try data.write(to: file, options: .atomic)
            }
        }
        if let failure { throw failure }
        guard let result else { throw AppFailure("无法保存 iCloud 备份。") }
        try result.get()
    }
}

@MainActor @Observable
final class CloudBackup {
    enum Status: Equatable {
        case unsupported, checking, unavailable, offline, downloading, empty, pending, uploading, current, review, failed(String)
        var title: String {
            switch self {
            case .unsupported: return "当前签名未授权 iCloud"
            case .checking: return "正在检查 iCloud"
            case .unavailable: return "iCloud 当前不可用"
            case .offline: return "等待网络连接"
            case .downloading: return "正在下载云端备份"
            case .empty: return "已启用 · 暂无备份"
            case .pending: return "有待备份的本地修改"
            case .uploading: return "等待 iCloud 上传"
            case .current: return "已备份"
            case .review: return "云端与本地资料不同，需确认"
            case .failed: return "iCloud 备份暂不可用"
            }
        }
        var detail: String? {
            if case .failed(let error) = self { return error }
            if self == .review { return "自动备份已暂停。你可以恢复云端资料，或确认用当前本地资料备份。" }
            return nil
        }
    }

    private(set) var status: Status = .checking
    private(set) var lastBackup: Date?
    private(set) var busy = false
    private(set) var hasFull = false
    private(set) var hasConnections = false
    private(set) var canBackup = false

    @ObservationIgnored private let store: ConfigStore
    @ObservationIgnored private let identifier: String
    @ObservationIgnored private let io = CloudBackupIO()
    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private var online = false
    @ObservationIgnored private var active = false
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var directory: URL?
    @ObservationIgnored private var identity: NSObject?
    @ObservationIgnored private var query: NSMetadataQuery?
    @ObservationIgnored private var gatherObserver: NSObjectProtocol?
    @ObservationIgnored private var gathered = false
    @ObservationIgnored private var files: CloudFiles?
    @ObservationIgnored private var protectNewInstall: Bool
    @ObservationIgnored private var lastSubmission: TimeInterval = -.infinity
    @ObservationIgnored private var nextCheck: TimeInterval = 0
    @ObservationIgnored private var urgent = true
    @ObservationIgnored private var seenServers: [SMBServer]
    @ObservationIgnored private var seenPasswords: [UUID: String]
    @ObservationIgnored private var backgroundID: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var overrideFiles: CloudFiles?

    init(store: ConfigStore) {
        self.store = store
        identifier = (Bundle.main.object(forInfoDictionaryKey: "SegmentPlayerCloudContainer") as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        protectNewInstall = CloudBackupPolicy.isPristine(store.snapshot)
        seenServers = store.config.servers
        seenPasswords = store.snapshot.passwords
        if identifier.isEmpty { status = .unsupported; return }
        monitor.pathUpdateHandler = { [weak self] path in
            let connected = path.status == .satisfied
            Task { @MainActor in
                guard let self else { return }
                self.online = connected
                self.nextCheck = 0
                if connected { self.urgent = true }
            }
        }
        monitor.start(queue: DispatchQueue(label: "SegmentPlayer.cloud.network"))
    }

    func activate() {
        guard !identifier.isEmpty else { return }
        active = true
        nextCheck = 0
        urgent = true
        if loop == nil {
            loop = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    if self.active { await self.check() }
                    try? await Task.sleep(for: .seconds(3))
                }
            }
        }
    }

    func localChanged() {
        let snapshot = store.snapshot
        if seenServers != snapshot.config.servers || seenPasswords != snapshot.passwords {
            seenServers = snapshot.config.servers
            seenPasswords = snapshot.passwords
            urgent = true
            nextCheck = 0
        } else if status == .current { status = .pending }
    }

    func mediaClosed() { urgent = true; nextCheck = 0 }

    func enterBackground() {
        active = false
        store.flush()
        guard !identifier.isEmpty, backgroundID == .invalid else { return }
        urgent = true
        nextCheck = 0
        backgroundID = UIApplication.shared.beginBackgroundTask(withName: "SegmentPlayer iCloud backup") { [weak self] in
            Task { @MainActor in self?.endBackgroundTask() }
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            // Let the in-flight coordinated operation finish before submitting a
            // checkpoint. iOS may suspend the app before the actual cloud upload.
            while self.busy && self.backgroundID != .invalid { try? await Task.sleep(for: .milliseconds(200)) }
            if self.backgroundID != .invalid { await self.check() }
            self.endBackgroundTask()
        }
    }

    private func endBackgroundTask() {
        guard backgroundID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundID)
        backgroundID = .invalid
    }

    func backup(for scope: ConfigBackup.Scope) -> ConfigBackup? {
        guard !busy, online, identityIsCurrent() else { return nil }
        return files?[scope]?.backup
    }

    /// Called only after the user's explicit confirmation, with the exact backup
    /// they saw in the confirmation sheet.
    func restore(_ backup: ConfigBackup) throws {
        guard self.backup(for: backup.scope) == backup else { throw AppFailure("云端备份已变化，请重新选择恢复。") }
        try store.restoreBackup(backup)
        // A connection-only restore must not automatically replace an unrelated
        // full backup. The policy will ask for confirmation if they still differ.
        protectNewInstall = backup.scope == .connections
        urgent = true
        nextCheck = 0
    }

    func backupNow() {
        guard canBackup, !busy, online, identityIsCurrent(), let files else { return }
        // Explicit approval to replace only the inspected cloud version.
        overrideFiles = files
        urgent = true
        nextCheck = 0
        Task { await check() }
    }

    private func identityIsCurrent() -> Bool {
        guard let identity, let token = FileManager.default.ubiquityIdentityToken as? NSObject else { return false }
        return identity.isEqual(token)
    }

    private func resetQuery() {
        if let gatherObserver { NotificationCenter.default.removeObserver(gatherObserver) }
        gatherObserver = nil
        query?.stop()
        query = nil
        directory = nil
        gathered = false
        files = nil
        overrideFiles = nil
        hasFull = false
        hasConnections = false
        canBackup = false
        lastBackup = nil
        lastSubmission = -.infinity
    }

    private func startQuery() {
        let search = NSMetadataQuery()
        search.searchScopes = [NSMetadataQueryUbiquitousDataScope]
        search.predicate = NSPredicate(format: "%K == %@ OR %K == %@", NSMetadataItemFSNameKey,
                                       CloudBackupIO.name(.full), NSMetadataItemFSNameKey, CloudBackupIO.name(.connections))
        search.operationQueue = .main
        query = search
        gatherObserver = NotificationCenter.default.addObserver(forName: .NSMetadataQueryDidFinishGathering, object: search, queue: .main) { [weak self] notification in
            Task { @MainActor in
                guard let self, let finished = notification.object as? NSMetadataQuery, self.query === finished else { return }
                self.gathered = true
                self.nextCheck = 0
            }
        }
        if !search.start() {
            resetQuery()
            status = .failed("无法查询 iCloud 文件。")
        }
    }

    private func discovered(in directory: URL) -> Set<ConfigBackup.Scope> {
        guard let query else { return [] }
        query.disableUpdates()
        defer { query.enableUpdates() }
        let target = directory.resolvingSymlinksInPath().standardizedFileURL.path
        return Set(query.results.compactMap { result -> ConfigBackup.Scope? in
            guard let item = result as? NSMetadataItem, let url = item.value(forAttribute: NSMetadataItemURLKey) as? URL,
                  url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path == target else { return nil }
            return ConfigBackup.Scope.allCases.first { url.lastPathComponent == CloudBackupIO.name($0) }
        })
    }

    private func check() async {
        guard !busy, !identifier.isEmpty else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now >= nextCheck else { return }
        nextCheck = now + 12
        busy = true
        defer { busy = false }
        guard let token = FileManager.default.ubiquityIdentityToken as? NSObject else {
            if identity != nil { protectNewInstall = true }
            resetQuery(); identity = nil; status = .unavailable; return
        }
        if identity?.isEqual(token) != true {
            if identity != nil { protectNewInstall = true }
            resetQuery(); identity = token
        }
        guard online else { canBackup = false; hasFull = false; hasConnections = false; status = .offline; return }
        if directory == nil {
            status = .checking
            guard let container = await io.container(), identityIsCurrent() else {
                status = .unavailable; return
            }
            directory = container.appendingPathComponent(CloudBackupIO.folder, isDirectory: true)
            startQuery()
            nextCheck = 0
            return
        }
        guard let directory, gathered else { status = .checking; return }
        let observed = discovered(in: directory)
        do {
            let remote = try await io.read(in: directory, discovered: observed)
            guard identityIsCurrent() else { throw CloudReadError.accountChanged }
            // Check the *current* local state after the async read, not the state
            // from before the user might have edited or imported data.
            let snapshot = store.snapshot
            let decision = CloudBackupPolicy.decide(local: snapshot, readable: store.isReadable,
                full: remote.full?.backup, connections: remote.connections?.backup, protectNewInstall: protectNewInstall)
            files = remote
            hasFull = remote.full != nil
            hasConnections = remote.connections != nil
            canBackup = store.isReadable && !CloudBackupPolicy.isPristine(snapshot)
            if remote.uploaded { lastBackup = remote.latest }
            else if remote.full == nil && remote.connections == nil { lastBackup = nil }
            let approved = overrideFiles.map { remote.hasSameData(as: $0) } == true
            overrideFiles = nil
            if decision == .restore && !approved {
                guard active else { status = .checking; return }
                if let backup = remote.full?.backup ?? remote.connections?.backup {
                    try store.restoreBackup(backup, preserveCloudDate: backup.scope == .full)
                    protectNewInstall = false
                    urgent = true
                    nextCheck = 0
                    status = .pending
                }
                return
            }
            if decision == .review && !approved { status = .review; return }
            if decision == .upload || (approved && canBackup) {
                guard canBackup, online, identityIsCurrent() else { return }
                guard urgent || approved || now - lastSubmission >= 60 else { status = .pending; return }
                urgent = false
                status = .uploading
                try await io.write(snapshot, in: directory, expected: remote, identity: token)
                guard identityIsCurrent() else { throw CloudReadError.accountChanged }
                protectNewInstall = false
                lastSubmission = ProcessInfo.processInfo.systemUptime
                // Don't offer the old cached data while the new version is being indexed.
                files = nil; hasFull = false; hasConnections = false; canBackup = false
                nextCheck = 0
                return
            }
            if remote.full != nil { protectNewInstall = false }
            status = remote.full == nil ? .empty : (remote.uploaded ? .current : .uploading)
            if decision == .idle { urgent = false }
            if status == .uploading { nextCheck = now + 5 }
        } catch {
            files = nil; hasFull = false; hasConnections = false; canBackup = false
            overrideFiles = nil
            if let cloudError = error as? CloudReadError, cloudError == .downloading { status = .downloading; nextCheck = now + 5 }
            else { status = .failed(error.localizedDescription) }
        }
    }
}
