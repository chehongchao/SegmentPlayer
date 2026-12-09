import SwiftUI

struct SettingsView: View {
    let app: AppState
    private var store: ConfigStore { app.store }
    @State private var cacheCleared = false
    @State private var cacheMessage = ""
    var body: some View {
        NavigationStack {
            Form {
                Section("播放") {
                    Picker("默认屏幕方向", selection: Binding(get: { store.config.settings.orientation }, set: { value in
                        store.update { $0.settings.orientation = value }
                    })) {
                        ForEach(PlayerOrientation.allCases) { Text($0.title).tag($0) }
                    }
                    Picker("默认画面比例", selection: Binding(get: { store.config.settings.aspect }, set: { value in
                        store.update { $0.settings.aspect = value }
                    })) {
                        ForEach(VideoAspect.allCases) { Text($0.title).tag($0) }
                    }
                    Picker("默认播放速度", selection: Binding(get: { store.config.settings.playbackSpeed }, set: { value in
                        store.update { $0.settings.playbackSpeed = value }
                    })) {
                        ForEach([0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 2.5, 3], id: \.self) { Text(rateLabel($0)).tag($0) }
                    }
                    Picker("快进 / 快退", selection: Binding(get: { store.config.settings.seekInterval }, set: { value in
                        store.update { $0.settings.seekInterval = value }
                    })) {
                        ForEach([5, 10, 15, 30, 60], id: \.self) { Text("\($0) 秒").tag($0) }
                    }
                    Toggle("自动隐藏控制栏", isOn: Binding(get: { store.config.settings.autoHideControls }, set: { value in
                        store.update { $0.settings.autoHideControls = value }
                    }))
                    Picker("自动隐藏时间", selection: Binding(get: { store.config.settings.hideDelay }, set: { value in
                        store.update { $0.settings.controlHideSeconds = value }
                    })) {
                        ForEach([2, 3, 5, 8, 10, 15], id: \.self) { Text("\($0) 秒").tag($0) }
                    }.disabled(!store.config.settings.autoHideControls)
                    Toggle("触感反馈", isOn: Binding(get: { store.config.settings.hapticsEnabled }, set: { value in
                        store.update { $0.settings.hapticFeedback = value }
                    }))
                }
                Section {
                    Picker("网络缓存", selection: Binding(get: { store.config.settings.cacheSeconds }, set: { value in
                        store.update { $0.settings.networkCacheSeconds = value }
                    })) {
                        ForEach([1, 2, 3, 5, 8, 10, 15, 20, 30], id: \.self) { Text("\($0) 秒").tag($0) }
                    }
                    Toggle("显示读取速率", isOn: Binding(get: { store.config.settings.networkSpeedEnabled }, set: { value in
                        store.update { $0.settings.showNetworkSpeed = value }
                    }))
                    Toggle("显示缓冲状态", isOn: Binding(get: { store.config.settings.bufferStatusEnabled }, set: { value in
                        store.update { $0.settings.showBufferStatus = value }
                    }))
                } header: { Text("网络播放") } footer: {
                    Text("缓存秒数是 VLC 的预加载目标，重新打开视频后生效。较长缓存可能增加首次打开及拖动定位时间。读取速率来自 VLC 输入统计，不代表已缓存时长。")
                }
                Section("文件与图片") {
                    Picker("目录显示方式", selection: Binding(get: { store.config.settings.browserLayout }, set: { value in
                        store.update { $0.settings.browserLayout = value }
                    })) {
                        ForEach(BrowserLayout.allCases) { Text($0.title).tag($0) }
                    }
                    Picker("图片默认方向", selection: Binding(get: { store.config.settings.imageOrientation }, set: { value in
                        store.update { $0.settings.imageOrientation = value }
                    })) {
                        ForEach(PlayerOrientation.allCases) { Text($0.title).tag($0) }
                    }
                }
                Section("字幕") {
                    Stepper("新字幕默认字号：\(Int(store.config.settings.subtitleSize)) pt", value: Binding(get: { store.config.settings.subtitleSize }, set: { value in
                        store.update { $0.settings.subtitleSize = value }
                    }), in: 12...48, step: 1)
                    GlobalSubtitlePositionEditor(value: store.config.settings.subtitlePosition) { value in
                        store.update { $0.applySubtitlePosition(value) }
                    }
                }
                Section("资料库") {
                    LabeledContent("服务器", value: String(store.config.servers.count))
                    LabeledContent("视频记录", value: String(store.config.videos.count))
                    LabeledContent("精选片段", value: String(store.config.videos.reduce(0) { $0 + $1.segments.count }))
                }
                Section("数据") {
                    NavigationLink { BackupView(store: store, cloud: app.cloud) } label: { Label("数据与备份", systemImage: "externaldrive") }
                    Button("清除图片缓存", systemImage: "photo.on.rectangle.angled") {
                        Task { await app.imageLoader.clear(); cacheMessage = "图片缓存已清除"; cacheCleared = true }
                    }
                }
                Section("视频封面") {
                    Button("清除视频封面缓存", systemImage: "photo.stack") {
                        Task {
                            do { try await app.coverLoader.clear(); cacheMessage = "视频封面缓存已清除"; cacheCleared = true }
                            catch { cacheMessage = error.localizedDescription; cacheCleared = true }
                        }
                    }
                    Text("只清除缓存图片；观看记录、精选片段及自定义封面时间点仍会保留。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("关于") {
                    LabeledContent("版本", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.3.7")
                    LabeledContent("视频内核", value: "VLC")
                }
            }
            .navigationTitle("设置")
            .alert(cacheMessage, isPresented: $cacheCleared) { Button("好", role: .cancel) {} }
        }
    }
}

/// One global edit commits once when the slider is released, and can explicitly
/// reset existing per-track positions even when the numeric value is unchanged.
private struct GlobalSubtitlePositionEditor: View {
    let value: Double
    let apply: (Double) -> Void
    @State private var position = SubtitlePlacement.defaultPosition

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LabeledContent("全局字幕垂直位置", value: "\(SubtitlePlacement.percent(position))%")
            Slider(value: $position, in: SubtitlePlacement.range, step: 0.01) { editing in
                if !editing { apply(position) }
            }
            HStack {
                Text("靠上").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text("靠下").font(.caption).foregroundStyle(.secondary)
            }
            GeometryReader { geo in
                ZStack {
                    RoundedRectangle(cornerRadius: 10).fill(.black)
                    Text("字幕预览 · Subtitle")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .position(x: geo.size.width / 2,
                                  y: min(geo.size.height - 12, max(12, geo.size.height * CGFloat(position))))
                }
            }.frame(height: 110)
            Button("统一应用到全部字幕") { apply(position) }
            Button("恢复默认 86%") {
                position = SubtitlePlacement.defaultPosition
                apply(position)
            }
            Text("调整全局位置会清除已有字幕的单独位置微调，保留其他样式。内嵌字幕在下次打开视频时生效；复杂特效字幕可能保留原排版。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear { position = value }
        .onChange(of: value) { _, newValue in position = newValue }
    }
}
