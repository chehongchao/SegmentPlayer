import SwiftUI
import UniformTypeIdentifiers

struct SubtitleSettingsView: View {
    let session: PlaybackSession
    @Environment(\.dismiss) private var dismiss
    @State private var importing = false
    @State private var remotePicker = false
    private var subtitles: SubtitleSession { session.subtitles }

    var body: some View {
        NavigationStack {
            List {
                if subtitles.discovering || subtitles.loading {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text(subtitles.loading ? "正在读取字幕…" : "正在查找同名字幕…").foregroundStyle(.secondary)
                    }
                }
                Section {
                    if subtitles.tracks.isEmpty {
                        Text("尚未添加外挂字幕").foregroundStyle(.secondary)
                    }
                    ForEach(subtitles.tracks) { track in
                        HStack(spacing: 12) {
                            Toggle(isOn: Binding(get: { subtitles.tracks.first { $0.id == track.id }?.enabled ?? false },
                                                 set: { subtitles.enable(track.id, $0) })) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(track.name).lineLimit(2)
                                    Text("\(track.cues.count) 条 · \(track.style.color.title)")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            NavigationLink {
                                SubtitleStyleView(subtitles: subtitles, trackID: track.id)
                            } label: {
                                Image(systemName: "slider.horizontal.3").foregroundStyle(.tint)
                                    .frame(width: 28)
                            }.fixedSize()
                        }
                        .swipeActions {
                            Button("删除", systemImage: "trash", role: .destructive) { subtitles.remove(track.id) }
                        }
                    }
                } header: { Text("外挂字幕 · \(subtitles.enabledCount)/2 已启用") }
                let candidates = subtitles.automaticCandidates.filter { !subtitles.alreadyImported($0.reference) }
                if !candidates.isEmpty {
                    Section("同目录匹配") {
                        ForEach(candidates) { item in
                            Button {
                                Task { await subtitles.importRemote(item) }
                            } label: { Label(item.name, systemImage: "plus.circle") }
                            .disabled(subtitles.loading)
                        }
                    }
                }
                Section("添加字幕") {
                    if subtitles.remoteDirectory != nil {
                        Button("从电脑选择", systemImage: "desktopcomputer") { remotePicker = true }
                            .disabled(subtitles.loading)
                    }
                    Button("从文件添加", systemImage: "folder") { importing = true }.disabled(subtitles.loading)
                }
                Section("内嵌字幕") {
                    Button {
                        subtitles.selectEmbedded(-1)
                        session.synchronizeSubtitles()
                    } label: { trackRow("关闭内嵌字幕", selected: subtitles.embeddedID < 0) }
                    ForEach(session.engine.subtitleTracks) { track in
                        Button {
                            subtitles.selectEmbedded(track.id)
                            session.synchronizeSubtitles()
                        } label: { trackRow(track.name, selected: subtitles.embeddedID == track.id) }
                    }
                    if session.engine.subtitleTracks.isEmpty {
                        Text("当前视频未检测到内嵌字幕轨道。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if subtitles.embeddedID >= 0 {
                        DelayEditor(value: subtitles.embeddedDelay, change: { value in
                            subtitles.setEmbeddedDelay(value); session.synchronizeSubtitles()
                        })
                    }
                }
                Section {
                    Button("关闭全部字幕", role: .destructive) {
                        subtitles.disableAll(); session.synchronizeSubtitles()
                    }.disabled(!subtitles.hasVisibleTracks)
                } footer: { Text("外挂 SRT、VTT、ASS/SSA 按文本显示。内嵌字幕使用 VLC 渲染，最多同时显示两条字幕。") }
            }
            .navigationTitle("字幕")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .navigationDestination(isPresented: $remotePicker) {
                if let directory = subtitles.remoteDirectory {
                    RemoteSubtitlePicker(subtitles: subtitles, initial: directory)
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.item]) { result in
                switch result {
                case .success(let url): subtitles.importLocal(url)
                case .failure(let error): subtitles.errorMessage = error.localizedDescription
                }
            }
            .alert("字幕", isPresented: Binding(get: { subtitles.errorMessage != nil }, set: { if !$0 { subtitles.errorMessage = nil } })) {
                Button("好", role: .cancel) { subtitles.errorMessage = nil }
            } message: { Text(subtitles.errorMessage ?? "") }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
    private func trackRow(_ name: String, selected: Bool) -> some View {
        HStack {
            Text(name).foregroundStyle(.primary)
            Spacer()
            if selected { Image(systemName: "checkmark").foregroundStyle(.tint) }
        }
    }
}

/// Edit delays with +/- 100 ms or direct millisecond input; no per-frame configuration writes.
private struct DelayEditor: View {
    let value: Double
    let change: (Double) -> Void
    @State private var editing = false
    @State private var input = ""
    @State private var invalid = false
    var body: some View {
        HStack {
            Text("字幕延迟")
            Spacer(minLength: 6)
            Button { change(value - 0.1) } label: { Image(systemName: "minus.circle") }
                .buttonStyle(.borderless).accessibilityLabel("提前 100 毫秒")
            Button {
                input = String(Int((value * 1000).rounded())); editing = true
            } label: {
                Text(String(format: "%+d ms", Int((value * 1000).rounded())))
                    .font(.subheadline.monospacedDigit()).frame(minWidth: 75)
            }.buttonStyle(.borderless)
            Button { change(value + 0.1) } label: { Image(systemName: "plus.circle") }
                .buttonStyle(.borderless).accessibilityLabel("延后 100 毫秒")
        }
        .alert("字幕延迟（毫秒）", isPresented: $editing) {
            TextField("正数延迟，负数提前", text: $input).keyboardType(.numbersAndPunctuation)
            Button("取消", role: .cancel) { }
            Button("应用") {
                if let ms = Double(input), ms.isFinite, abs(ms) <= 60_000 { change(ms / 1000) }
                else { invalid = true }
            }
        } message: { Text("范围 -60000 到 60000，正数表示字幕延后。") }
        .alert("请输入有效的毫秒数", isPresented: $invalid) { Button("好", role: .cancel) { } }
    }
}

private struct SubtitleStyleView: View {
    let subtitles: SubtitleSession
    let trackID: UUID
    @State private var fontSize: Double = 22
    @State private var verticalPosition: Double = SubtitlePlacement.defaultPosition
    private var track: SubtitleTrack? { subtitles.tracks.first { $0.id == trackID } }
    var body: some View {
        Form {
            if let track {
                Section("预览") {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10).fill(.black)
                        GeometryReader { geo in
                            let halfHeight = min(geo.size.height / 2, CGFloat(fontSize) * 0.7 + 4)
                            Text("字幕预览 · Subtitle")
                                .font(.system(size: CGFloat(fontSize), weight: .semibold))
                                .foregroundStyle(track.style.color.swiftUIColor)
                                .multilineTextAlignment(.center)
                                .padding(4)
                                .background(track.style.background ? Color.gray.opacity(0.35) : .clear)
                                .position(x: geo.size.width / 2,
                                          y: min(geo.size.height - halfHeight,
                                                 max(halfHeight,
                                                     geo.size.height * CGFloat(SubtitlePlacement.normalized(verticalPosition)))))
                        }.padding(.horizontal, 5)
                    }.frame(height: 160)
                }
                Section("显示样式") {
                    Picker("颜色", selection: Binding(get: { track.style.color }, set: { color in subtitles.update(trackID) { $0.style.color = color } })) {
                        ForEach(SubtitleColor.allCases) { color in Text(color.title).tag(color) }
                    }
                    VStack(alignment: .leading) {
                        LabeledContent("字号", value: "\(Int(fontSize)) pt")
                        Slider(value: $fontSize, in: 12...48, step: 1, onEditingChanged: { editing in
                            if !editing { subtitles.update(trackID) { $0.style.size = fontSize } }
                        })
                    }
                    VStack(alignment: .leading) {
                        LabeledContent("垂直位置", value: "\(SubtitlePlacement.percent(verticalPosition))%")
                        Slider(value: $verticalPosition, in: SubtitlePlacement.range, step: 0.01, onEditingChanged: { editing in
                            if !editing { subtitles.update(trackID) { $0.style.verticalPosition = verticalPosition } }
                        })
                        if track.style.verticalPosition != nil {
                            Button("使用全局位置") {
                                subtitles.update(trackID) { $0.style.verticalPosition = nil }
                                if let track = self.track { verticalPosition = subtitles.position(for: track) }
                            }
                        }
                    }
                    Toggle("字幕背景", isOn: Binding(get: { track.style.background }, set: { value in subtitles.update(trackID) { $0.style.background = value } }))
                }
                Section("时间同步") {
                    DelayEditor(value: track.offset, change: { value in
                        subtitles.update(trackID) { $0.offset = min(60, max(-60, value)) }
                    })
                    Button("重置延迟") { subtitles.update(trackID) { $0.offset = 0 } }
                }
            }
        }
        .navigationTitle(track?.name ?? "字幕样式")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if let track { fontSize = track.style.size; verticalPosition = subtitles.position(for: track) } }
    }
}

/// Browse the selected SMB share, starting next to the video. Parent and child
/// navigation are explicit; only subtitle files are selectable.
private struct RemoteSubtitlePicker: View {
    let subtitles: SubtitleSession
    @Environment(\.dismiss) private var dismiss
    @State private var directory: DirectoryLocation
    @State private var items: [MediaItem] = []
    @State private var fetching = false
    @State private var error: String?
    @State private var query = ""
    init(subtitles: SubtitleSession, initial: DirectoryLocation) {
        self.subtitles = subtitles
        _directory = State(initialValue: initial)
    }
    var body: some View {
        List {
            if !directory.path.isEmpty {
                Button("上一级目录", systemImage: "arrow.up.circle") {
                    directory.path = SMBPath.parent(directory.path); query = ""
                }
            }
            if fetching {
                ProgressView("读取目录…")
            } else if let error {
                ContentUnavailableView("无法读取目录", systemImage: "wifi.exclamationmark", description: Text(error))
                Button("重试") { Task { await load(directory) } }
            } else {
                ForEach(items.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }) { item in
                    Button {
                        if item.kind == .folder { directory.path = item.reference.path; query = "" }
                        else {
                            Task {
                                await subtitles.importRemote(item)
                                if subtitles.errorMessage == nil { dismiss() }
                            }
                        }
                    } label: {
                        HStack {
                            Label(item.name, systemImage: item.kind.symbol).foregroundStyle(.primary)
                            Spacer()
                            if item.kind == .folder { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary) }
                            else if subtitles.alreadyImported(item.reference) { Image(systemName: "checkmark").foregroundStyle(.tint) }
                        }
                    }.disabled(subtitles.loading)
                }
                if items.isEmpty { Text("此目录没有文件夹或字幕文件").foregroundStyle(.secondary) }
            }
        }
        .navigationTitle(directory.path.isEmpty ? directory.share : (directory.path as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "搜索字幕")
        .task(id: directory) { await load(directory) }
        .refreshable { await load(directory) }
        .overlay { if subtitles.loading { ProgressView("导入字幕…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) } }
    }
    private func load(_ location: DirectoryLocation) async {
        fetching = true; error = nil
        defer { if directory == location { fetching = false } }
        do {
            let entries = try await subtitles.client(for: location.serverID).list(location)
            try Task.checkCancellation()
            guard directory == location else { return }
            items = BrowserSort.name.sorted(entries.filter { $0.kind == .folder || $0.kind == .subtitle })
        } catch is CancellationError { }
        catch { if directory == location { self.error = error.localizedDescription } }
    }
}
