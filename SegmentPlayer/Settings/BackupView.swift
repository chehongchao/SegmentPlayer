import SwiftUI
import UniformTypeIdentifiers

private struct ConfigDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw AppFailure("无法读取配置文件。") }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

/// Coordinated reads support Files providers (including iCloud Drive) without blocking the UI.
private enum BackupFile {
    static func read(_ url: URL) throws -> ConfigBackup {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var result: Result<Data, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { file in
            result = Result { try Data(contentsOf: file) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw AppFailure("无法读取备份文件。") }
        return try ConfigBackup.decode(result.get())
    }
}

struct BackupView: View {
    let store: ConfigStore
    let cloud: CloudBackup
    @State private var document: ConfigDocument?
    @State private var exportScope: ConfigBackup.Scope = .full
    @State private var importing = false
    @State private var importScope: ConfigBackup.Scope = .full
    @State private var exporting = false
    @State private var reading = false
    @State private var confirmingRestore = false
    @State private var pendingBackup: ConfigBackup?
    @State private var pendingFromCloud = false
    @State private var confirmingCloudWrite = false
    @State private var message: String?
    @State private var messageTitle = "提示"

    private var filename: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return "SegmentPlayer-\(exportScope.filename)-\(formatter.string(from: Date()))"
    }

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    Text(cloud.status.title).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                } label: { Label("iCloud 自动备份", systemImage: "icloud") }
                if let date = cloud.lastBackup {
                    LabeledContent("上次已上传资料", value: date.formatted(date: .abbreviated, time: .shortened))
                }
                if cloud.status != .unsupported {
                    Button("立即备份") {
                        if cloud.status == .review { confirmingCloudWrite = true }
                        else { cloud.backupNow() }
                    }.disabled(!cloud.canBackup || cloud.busy || reading)
                    Button("从 iCloud 恢复连接数据") { startCloudRestore(.connections) }
                        .disabled(!cloud.hasConnections || cloud.busy || reading || !store.isReadable)
                    Button("从 iCloud 恢复全部数据") { startCloudRestore(.full) }
                        .disabled(!cloud.hasFull || cloud.busy || reading)
                }
                if let detail = cloud.status.detail { Text(detail).font(.footnote).foregroundStyle(.secondary) }
            } header: { Text("iCloud") } footer: {
                Text(cloud.status == .unsupported ? "不影响本地保存。你可以使用下方的导入、导出功能，将备份保存在 iCloud 云盘。" : "自动保存连接与全部资料，首次安装时自动恢复。上传由系统管理；保留手动导入导出。")
            }
            Section("当前资料") {
                LabeledContent("服务器", value: "\(store.config.servers.count)")
                LabeledContent("视频记录", value: "\(store.config.videos.count)")
                LabeledContent("精选片段", value: "\(store.config.favorites().count)")
                LabeledContent("收藏夹", value: "\(store.config.collections.count)")
                LabeledContent("外挂字幕", value: "\(store.config.videos.reduce(0) { $0 + $1.subtitles.count })")
            }
            Section {
                Button("导出连接数据", systemImage: "square.and.arrow.up") { export(.connections) }
                    .disabled(!store.isReadable || reading)
                Button("导入连接数据", systemImage: "square.and.arrow.down") { startImport(.connections) }
                    .disabled(!store.isReadable || reading)
            } header: { Text("连接数据") } footer: {
                Text("包含服务器地址、端口、用户名、密码及域。导入按服务器 UUID 新增或更新连接，不删除其他服务器、播放记录及精选片段。")
            }
            Section {
                Button("导出全部数据", systemImage: "square.and.arrow.up") { export(.full) }
                    .disabled(!store.isReadable || reading)
                Button("导入全部数据", systemImage: "square.and.arrow.down") { startImport(.full) }
                    .disabled(reading)
            } header: { Text("全部数据") } footer: {
                Text("包含连接、播放记录、精选、收藏夹、字幕、音轨选择和设置。导入会替换现有资料；不包含原始媒体、缓存或设备文件授权。")
            }
            if reading {
                Section { HStack { ProgressView(); Text("正在读取备份…").foregroundStyle(.secondary) } }
            }
            Section {
                Text("备份文件包含明文服务器密码，可通过系统文件选择器保存到 iCloud 云盘。请勿随意分享备份。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("数据与备份")
        .navigationBarTitleDisplayMode(.inline)
        .fileExporter(isPresented: $exporting, document: document, contentType: .json, defaultFilename: filename) { result in
            switch result {
            case .success: show("导出成功", "\(exportScope.title)已保存。")
            case .failure(let error): show("导出失败", error.localizedDescription)
            }
            document = nil
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let scope = importScope
                reading = true
                Task { @MainActor in
                    defer { reading = false }
                    do {
                        let backup = try await Task.detached(priority: .userInitiated) { try BackupFile.read(url) }.value
                        guard backup.scope == scope else {
                            throw AppFailure("这是\(backup.scope.title)备份，请使用对应的导入入口。")
                        }
                        pendingFromCloud = false
                        pendingBackup = backup
                        confirmingRestore = true
                    } catch { show("无法读取备份", error.localizedDescription) }
                }
            } catch { show("无法读取备份", error.localizedDescription) }
        }
        .confirmationDialog("恢复\(pendingBackup?.scope.title ?? "数据")？", isPresented: $confirmingRestore, titleVisibility: .visible) {
            if let backup = pendingBackup {
                Button(backup.scope == .full ? "替换全部数据" : "导入连接数据", role: backup.scope == .full ? .destructive : nil) { restore(backup) }
            }
            Button("取消", role: .cancel) { pendingBackup = nil }
        } message: {
            if let backup = pendingBackup {
                let config = backup.snapshot.config
                if backup.scope == .connections {
                    Text("将新增或更新 \(config.servers.count) 个服务器及密码，保留其他服务器和全部现有播放、精选资料。")
                } else {
                    Text("将恢复 \(config.servers.count) 个服务器及密码、\(config.videos.count) 条视频记录、\(config.favorites().count) 个片段和 \(config.collections.count) 个收藏夹。现有资料将被替换，原始媒体不受影响。")
                }
            }
        }
        .confirmationDialog("用本地资料覆盖云端备份？", isPresented: $confirmingCloudWrite, titleVisibility: .visible) {
            Button("备份当前本地资料", role: .destructive) { cloud.backupNow() }
            Button("取消", role: .cancel) {}
        } message: { Text("云端与本地资料不同。此操作将用当前本地资料更新云端连接及完整备份。") }
        .alert(messageTitle, isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("好", role: .cancel) { message = nil }
        } message: { Text(message ?? "") }
    }

    private func export(_ scope: ConfigBackup.Scope) {
        do {
            document = ConfigDocument(data: try store.exportBackup(scope: scope))
            exportScope = scope
            exporting = true
        } catch { show("导出失败", error.localizedDescription) }
    }

    private func startImport(_ scope: ConfigBackup.Scope) {
        pendingBackup = nil
        pendingFromCloud = false
        importScope = scope
        importing = true
    }

    private func startCloudRestore(_ scope: ConfigBackup.Scope) {
        guard let backup = cloud.backup(for: scope) else { show("无法恢复", "云端备份正在检查，请稍后重试。"); return }
        pendingBackup = backup
        pendingFromCloud = true
        confirmingRestore = true
    }

    private func restore(_ backup: ConfigBackup) {
        pendingBackup = nil
        let fromCloud = pendingFromCloud
        pendingFromCloud = false
        do {
            if fromCloud { try cloud.restore(backup) }
            else { try store.restoreBackup(backup) }
            if backup.scope == .connections {
                show("导入成功", "服务器连接及密码已恢复，现有播放记录和精选片段未改变。")
            } else {
                show("恢复成功", "全部资料及服务器密码已恢复。本地视频如无法访问，可在最近播放或精选菜单中重新关联。")
            }
        } catch { show("恢复失败", error.localizedDescription) }
    }

    private func show(_ title: String, _ text: String) { messageTitle = title; message = text }
}
