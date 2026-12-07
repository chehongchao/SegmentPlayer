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

struct BackupView: View {
    let store: ConfigStore
    @State private var document: ConfigDocument?
    @State private var exporting = false
    @State private var importing = false
    @State private var confirmingRestore = false
    @State private var pendingData: Data?
    @State private var pendingConfig: AppConfig?
    @State private var message: String?
    @State private var messageTitle = "提示"

    private var filename: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return "SegmentPlayer-" + formatter.string(from: Date())
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("服务器", value: "\(store.config.servers.count)")
                LabeledContent("视频记录", value: "\(store.config.videos.count)")
                LabeledContent("精选片段", value: "\(store.config.favorites().count)")
                LabeledContent("收藏夹", value: "\(store.config.collections.count)")
                LabeledContent("外挂字幕", value: "\(store.config.videos.reduce(0) { $0 + $1.subtitles.count })")
            } header: { Text("当前资料") }
            Section {
                Button("导出全部配置", systemImage: "square.and.arrow.up") { export() }
                Button("导入配置", systemImage: "square.and.arrow.down") { importing = true }
            } header: { Text("备份与恢复") } footer: {
                Text("JSON 包含所有服务器、视频引用、进度、收藏夹、精选顺序、字幕内容、播放及图片浏览偏好。不包含服务器密码、设备文件授权、图片缓存或原始媒体。导入会替换现有资料。")
            }
        }
        .navigationTitle("数据与备份")
        .navigationBarTitleDisplayMode(.inline)
        .fileExporter(isPresented: $exporting, document: document, contentType: .json, defaultFilename: filename) { result in
            switch result {
            case .success: show("导出成功", "完整配置已保存。")
            case .failure(let error): show("导出失败", error.localizedDescription)
            }
            document = nil
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let data = try Data(contentsOf: url)
                let config = try ConfigBackup.decode(data)
                pendingData = data
                pendingConfig = config
                confirmingRestore = true
            } catch { show("无法读取备份", error.localizedDescription) }
        }
        .confirmationDialog("恢复这份配置？", isPresented: $confirmingRestore, titleVisibility: .visible) {
            Button("替换全部配置", role: .destructive) { restore() }
            Button("取消", role: .cancel) { pendingConfig = nil; pendingData = nil }
        } message: {
            if let config = pendingConfig {
                Text("将恢复 \(config.servers.count) 个服务器、\(config.videos.count) 条视频记录、\(config.favorites().count) 个片段和 \(config.collections.count) 个收藏夹。现有配置将被替换，原始媒体不受影响。")
            }
        }
        .alert(messageTitle, isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("好", role: .cancel) { message = nil }
        } message: { Text(message ?? "") }
    }
    private func export() {
        do { document = ConfigDocument(data: try store.exportBackup()); exporting = true }
        catch { show("导出失败", error.localizedDescription) }
    }
    private func restore() {
        guard let data = pendingData else { return }
        pendingConfig = nil; pendingData = nil
        do {
            try store.restoreBackup(data)
            show("恢复成功", "配置已恢复。新设备可能需要重新输入 SMB 密码；本地视频可在最近播放或精选菜单中重新关联。")
        } catch { show("恢复失败", error.localizedDescription) }
    }
    private func show(_ title: String, _ text: String) { messageTitle = title; message = text }
}
