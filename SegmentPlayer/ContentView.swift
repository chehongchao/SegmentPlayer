import SwiftUI
import UIKit
import AVFoundation
import UniformTypeIdentifiers

private enum ImportKind {
    case video, subtitle, backup
    var types: [UTType] {
        switch self {
        case .video: return [.movie, .video, .mpeg4Movie, .quickTimeMovie]
        case .subtitle: return [.data] // Files may not know the SRT/ASS extension.
        case .backup: return [.json]
        }
    }
}

struct JSONDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw AppFailure("无法读取 JSON 文件。") }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

private final class PlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

private struct PlayerSurface: UIViewRepresentable {
    let player: AVPlayer
    func makeUIView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.backgroundColor = .black
        view.playerLayer.videoGravity = .resizeAspect
        view.playerLayer.player = player
        return view
    }
    func updateUIView(_ view: PlayerLayerView, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
    }
    static func dismantleUIView(_ view: PlayerLayerView, coordinator: ()) { view.playerLayer.player = nil }
}

private let accent = Color(red: 0.34, green: 0.84, blue: 0.77)
private let panel = Color(red: 0.12, green: 0.14, blue: 0.17)

@MainActor
struct ContentView: View {
    @StateObject private var model = PlayerModel()
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("subtitleSize") private var subtitleSize = 22.0
    @AppStorage("hideSubtitles") private var hideSubtitles = false
    @State private var importKind = ImportKind.video
    @State private var showImporter = false
    @State private var showLibrary = false
    @State private var deferredLibraryRecord: VideoRecord?
    @State private var preferredID: UUID?
    @State private var showExporter = false
    @State private var backupDocument: JSONDocument?
    @State private var editor: Segment?
    @State private var markA: Double?
    @State private var markB: Double?
    @State private var fullscreen = false

    var body: some View {
        VStack(spacing: 0) {
            header
            if fullscreen {
                video.frame(maxWidth: .infinity, maxHeight: .infinity)
                transport.padding(.horizontal, 12).padding(.vertical, 6)
            } else {
                ScrollView {
                    VStack(spacing: 14) {
                        video.aspectRatio(16/9, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 13))
                        transport
                        segmentTools
                        savedSegments
                        subtitleTools
                        backupTools
                    }.padding(.horizontal, 14).padding(.bottom, 24)
                }
            }
        }
        .background(Color(red: 0.055, green: 0.065, blue: 0.085).ignoresSafeArea())
        .preferredColorScheme(.dark)
        .tint(accent)
        .fileImporter(isPresented: $showImporter, allowedContentTypes: importKind.types, allowsMultipleSelection: false) { result in
            let kind = importKind
            let id = preferredID
            preferredID = nil
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                switch kind {
                case .video: if model.importVideo(url, preferredID: id) { markA = nil; markB = nil }
                case .subtitle: model.loadSubtitle(url)
                case .backup: model.importSegments(url)
                }
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError { model.report(error) }
            }
        }
        .fileExporter(isPresented: $showExporter, document: backupDocument, contentType: .json,
                      defaultFilename: "\((model.currentName as NSString).deletingPathExtension)-片段") { result in
            if case .failure(let error) = result { model.report(error) }
        }
        .sheet(isPresented: $showLibrary, onDismiss: {
            if let record = deferredLibraryRecord {
                deferredLibraryRecord = nil
                if !model.reopen(record) { choose(.video, recordID: record.id) }
                markA = nil; markB = nil
            }
        }) {
            LibraryView(model: model) { record in
                deferredLibraryRecord = record; showLibrary = false
            }
        }
        .sheet(item: $editor) { segment in
            SegmentEditor(segment: segment, duration: model.duration, position: model.position) { model.saveSegment($0) }
        }
        .alert("提示", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("确定", role: .cancel) { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
        .onChange(of: scenePhase) { phase in
            if phase != .active { model.pause() }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("片段播放器").font(.system(size: 21, weight: .bold, design: .rounded))
                Text(model.currentName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            Button { showLibrary = true } label: { Image(systemName: "books.vertical").font(.title3) }
                .accessibilityLabel("视频资料库")
            Button { choose(.video) } label: { Image(systemName: "folder.badge.plus").font(.title3) }
                .accessibilityLabel("打开视频")
            Button { fullscreen.toggle() } label: { Image(systemName: fullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right").font(.title3) }
                .accessibilityLabel(fullscreen ? "退出全屏" : "全屏")
        }.padding(.horizontal, 16).padding(.vertical, 12)
    }

    private var video: some View {
        ZStack(alignment: .bottom) {
            PlayerSurface(player: model.player)
            if !model.ready {
                VStack(spacing: 12) {
                    if model.loading { ProgressView(); Text("正在读取视频…") }
                    else {
                        Image(systemName: "film.stack").font(.system(size: 38, weight: .light)).foregroundStyle(accent)
                        Text("打开本地视频").font(.headline)
                        Text("从「文件」选择 MP4 / MOV / M4V").font(.caption).foregroundStyle(.secondary)
                        Button("选择文件") { choose(.video) }.buttonStyle(.borderedProminent).foregroundStyle(.black)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if model.ready && !hideSubtitles && !model.subtitleLines.isEmpty {
                VStack(spacing: 3) {
                    ForEach(Array(model.subtitleLines.enumerated()), id: \.offset) { pair in
                        Text(pair.element).font(.system(size: subtitleSize * (pair.offset == 0 ? 1 : 0.85), weight: .semibold))
                            .foregroundStyle(pair.offset == 0 ? Color.white : Color.yellow)
                            .multilineTextAlignment(.center).padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 3))
                    }
                }.padding(.horizontal, 8).padding(.bottom, 10).allowsHitTesting(false)
            }
        }.background(Color.black).clipped()
    }

    private var transport: some View {
        VStack(spacing: 9) {
            TransportBar(model: model)
            if model.mode != .normal {
                HStack {
                    Image(systemName: "repeat").foregroundStyle(accent)
                    Text(model.mode.rawValue).font(.caption.weight(.semibold))
                    Text("已播 \(model.completedRepeats) 次").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("退出循环") { model.stopLoop() }.font(.caption.weight(.semibold))
                }
            }
        }.padding(12).background(panel, in: RoundedRectangle(cornerRadius: 13))
    }

    private var segmentTools: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("A–B 区间", systemImage: "repeat").font(.headline)
            HStack(spacing: 10) {
                Button { markA = model.position } label: { markTile("A · 起点", markA) }
                Button { markB = model.position } label: { markTile("B · 终点", markB) }
            }.buttonStyle(.plain)
            Text("播放或拖动到对应时间，点击 A / B 标记；也可以精确输入时间。")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button { if let segment = draftSegment() { model.playSegment(segment) } } label: { Label("临时循环", systemImage: "repeat") }
                    .buttonStyle(.bordered).disabled(markA == nil || markB == nil)
                Spacer(minLength: 2)
                Button { openEditor() } label: { Label("保存 / 编辑", systemImage: "bookmark.fill") }
                    .buttonStyle(.borderedProminent).foregroundStyle(.black)
                Button { markA = nil; markB = nil; model.stopLoop() } label: { Image(systemName: "xmark.circle") }
                    .accessibilityLabel("清除标记")
            }
            .font(.subheadline)
        }.padding(14).background(panel, in: RoundedRectangle(cornerRadius: 13)).disabled(!model.ready)
    }

    private func markTile(_ title: String, _ value: Double?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.caption.weight(.medium)).foregroundStyle(accent)
            Text(value.map { timeString($0) } ?? "未标记").font(.system(.callout, design: .monospaced).weight(.semibold)).foregroundStyle(.white)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
            .background(Color.black.opacity(0.3), in: RoundedRectangle(cornerRadius: 9))
    }

    private var savedSegments: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("精选片段", systemImage: "bookmark").font(.headline)
                Spacer()
                Text("\(model.segments.count) 个").font(.caption).foregroundStyle(.secondary)
            }
            if model.segments.isEmpty {
                Text("保存后会自动关联当前视频，不会裁剪或复制视频。")
                    .font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 8)
            } else {
                HStack(spacing: 8) {
                    Button { model.playAll(random: false) } label: { Label("顺序循环", systemImage: "repeat") }.buttonStyle(.bordered)
                    Button { model.playAll(random: true) } label: { Label("随机循环", systemImage: "shuffle") }.buttonStyle(.bordered)
                }.font(.subheadline)
                ForEach(Array(model.segments.enumerated()), id: \.element.id) { pair in
                    segmentRow(pair.element, index: pair.offset)
                    if pair.offset < model.segments.count - 1 { Divider() }
                }
                Text("单独播放时，0 次表示无限循环；顺序 / 随机模式中，0 次按 1 次播放，以便继续下一段。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }.padding(14).background(panel, in: RoundedRectangle(cornerRadius: 13)).disabled(!model.ready)
    }

    private func segmentRow(_ segment: Segment, index: Int) -> some View {
        HStack(spacing: 12) {
            Button { model.playSegment(segment) } label: {
                Image(systemName: model.activeID == segment.id ? "waveform.circle.fill" : "play.circle.fill")
                    .font(.system(size: 30)).foregroundStyle(accent)
            }.buttonStyle(.plain).accessibilityLabel("播放\(segment.name)")
            VStack(alignment: .leading, spacing: 4) {
                Text(segment.name).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text("\(timeString(segment.start)) – \(timeString(segment.end))")
                    .font(.system(.caption2, design: .monospaced)).foregroundStyle(.secondary)
                Text("\(String(format: "%g", segment.speed))× · \(segment.repeats == 0 ? "∞" : String(segment.repeats)) 次")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Menu {
                Button { editor = segment } label: { Label("编辑", systemImage: "pencil") }
                Button { model.moveSegment(segment.id, by: -1) } label: { Label("上移", systemImage: "arrow.up") }.disabled(index == 0)
                Button { model.moveSegment(segment.id, by: 1) } label: { Label("下移", systemImage: "arrow.down") }.disabled(index == model.segments.count - 1)
                Button(role: .destructive) { model.deleteSegment(segment.id) } label: { Label("删除片段", systemImage: "trash") }
            } label: { Image(systemName: "ellipsis.circle").font(.title3).padding(4) }
        }
    }

    private var subtitleTools: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("外挂字幕", systemImage: "captions.bubble").font(.headline)
                Spacer()
                Button { choose(.subtitle) } label: { Label("添加", systemImage: "plus") }
                    .buttonStyle(.bordered).disabled(model.subtitles.count >= 2)
            }
            Text("SRT / VTT / ASS / SSA · 最多两条，ASS 仅显示纯文本。")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(Array(model.subtitles.enumerated()), id: \.offset) { pair in
                subtitleRow(pair.element, index: pair.offset)
            }
            Toggle("隐藏全部字幕", isOn: $hideSubtitles).font(.subheadline)
            HStack {
                Text("字号").font(.subheadline)
                Slider(value: $subtitleSize, in: 12...40, step: 1)
                Text("\(Int(subtitleSize))").monospacedDigit().font(.caption)
            }
        }.padding(14).background(panel, in: RoundedRectangle(cornerRadius: 13)).disabled(!model.ready)
    }

    private func subtitleRow(_ track: SubtitleTrack, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Toggle(isOn: Binding(get: { track.enabled }, set: { model.adjustSubtitle(index, enabled: $0) })) {
                    Text(track.name).font(.subheadline).lineLimit(1)
                }
                Button(role: .destructive) { model.removeSubtitle(index) } label: { Image(systemName: "trash") }.foregroundStyle(.red)
            }
            HStack {
                Button { model.adjustSubtitle(index, offset: track.offset - 0.25) } label: { Image(systemName: "minus.circle") }
                Text(String(format: "%+.2f 秒", track.offset)).font(.caption.monospacedDigit())
                Button { model.adjustSubtitle(index, offset: track.offset + 0.25) } label: { Image(systemName: "plus.circle") }
                Spacer()
                Button("归零") { model.adjustSubtitle(index, offset: 0) }.font(.caption)
            }.buttonStyle(.borderless)
            Text("正值 = 字幕延后，负值 = 字幕提前").font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var backupTools: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("片段备份", systemImage: "externaldrive").font(.headline)
            Text("JSON 文件只包含片段名称、起止时间、次数及速度，不包含视频或字幕。")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button { do { backupDocument = JSONDocument(data: try model.exportSegments()); showExporter = true } catch { model.report(error) } } label: { Label("导出设置", systemImage: "square.and.arrow.up") }
                Spacer()
                Button { choose(.backup) } label: { Label("导入设置", systemImage: "square.and.arrow.down") }
            }.buttonStyle(.bordered).font(.subheadline)
        }.padding(14).background(panel, in: RoundedRectangle(cornerRadius: 13)).disabled(!model.ready)
    }

    private func choose(_ kind: ImportKind, recordID: UUID? = nil) {
        importKind = kind; preferredID = recordID; showImporter = true
    }
    private func draftSegment() -> Segment? {
        guard let a = markA, let b = markB, b - a >= 0.2 else { model.report("请先设置有效的 A / B 点（至少相差 0.2 秒）。"); return nil }
        return Segment(name: "临时区间", start: a, end: b, repeats: 0, speed: model.speed)
    }
    private func openEditor() {
        let start = markA ?? min(model.position, max(0, model.duration - 0.2))
        let end = markB ?? min(model.duration, start + 10)
        editor = Segment(name: "精选片段 \(model.segments.count + 1)", start: start, end: end, repeats: 0, speed: model.speed)
    }
}

@MainActor
private struct TransportBar: View {
    @ObservedObject var model: PlayerModel
    @State private var drag: Double?
    private let speeds: [Double] = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2]
    var body: some View {
        VStack(spacing: 4) {
            Slider(value: Binding(get: { drag ?? min(model.position, max(model.duration, 0.01)) }, set: { new in
                if drag != nil { drag = new } else { model.seek(new) }
            }), in: 0...max(model.duration, 0.01), onEditingChanged: { editing in
                if editing { drag = model.position }
                else if let value = drag { drag = nil; model.seek(value) }
            })
            HStack {
                Text(timeString(drag ?? model.position, precise: false))
                Spacer()
                Text(timeString(model.duration, precise: false))
            }.font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
            HStack(spacing: 20) {
                Button { model.seek(model.position - 5) } label: { Image(systemName: "gobackward.5").font(.title2) }.accessibilityLabel("后退五秒")
                Button { model.toggle() } label: {
                    Image(systemName: model.playing ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 43)).foregroundStyle(accent)
                }.accessibilityLabel(model.playing ? "暂停" : "播放")
                Button { model.seek(model.position + 5) } label: { Image(systemName: "goforward.5").font(.title2) }.accessibilityLabel("前进五秒")
                Menu {
                    ForEach(speeds, id: \.self) { speed in
                        Button("\(String(format: "%g", speed))×") { model.setSpeed(speed) }
                    }
                } label: { Text("\(String(format: "%g", model.speed))×").font(.callout.monospacedDigit().weight(.semibold)) }
            }.buttonStyle(.plain).frame(maxWidth: .infinity)
        }.disabled(!model.ready)
    }
}

private struct SegmentEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var a: String
    @State private var b: String
    @State private var repeats: Int
    @State private var speed: Double
    @State private var validationMessage: String?
    let segment: Segment
    let duration: Double
    let position: Double
    let save: (Segment) -> Bool
    init(segment: Segment, duration: Double, position: Double, save: @escaping (Segment) -> Bool) {
        self.segment = segment; self.duration = duration; self.position = position; self.save = save
        _name = State(initialValue: segment.name)
        _a = State(initialValue: timeString(segment.start))
        _b = State(initialValue: timeString(segment.end))
        _repeats = State(initialValue: segment.repeats)
        _speed = State(initialValue: segment.speed)
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("片段名称") { TextField("名称", text: $name) }
                Section {
                    HStack { Text("A 起点"); TextField("00:00:00.000", text: $a).multilineTextAlignment(.trailing).autocorrectionDisabled() }
                    Button("A 使用当前时间 \(timeString(position))") { a = timeString(position) }
                    HStack { Text("B 终点"); TextField("00:00:00.000", text: $b).multilineTextAlignment(.trailing).autocorrectionDisabled() }
                    Button("B 使用当前时间 \(timeString(position))") { b = timeString(position) }
                } header: { Text("精确时间") } footer: { Text("支持 秒数、分:秒、时:分:秒.毫秒；视频总时长 \(timeString(duration))。") }
                Section("循环设置") {
                    Stepper(repeats == 0 ? "无限循环（0）" : "循环 \(repeats) 次", value: $repeats, in: 0...999)
                    Picker("播放速度", selection: $speed) {
                        ForEach(Array(Set([0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, speed])).sorted(), id: \.self) { value in
                            Text("\(String(format: "%g", value))×").tag(value)
                        }
                    }
                }
                if let validationMessage { Text(validationMessage).foregroundStyle(.red) }
            }
            .navigationTitle("编辑精选片段").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存") { commit() }.fontWeight(.semibold) }
            }
        }.preferredColorScheme(.dark).tint(accent)
    }
    private func commit() {
        guard let start = parseTime(a), let end = parseTime(b), end - start >= 0.2, end <= duration + 0.001 else {
            validationMessage = "时间格式不正确或超出视频时长，A 和 B 至少相差 0.2 秒。"; return
        }
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var updated = segment
        updated.name = label.isEmpty ? "未命名片段" : label
        updated.start = start; updated.end = min(duration, end); updated.repeats = repeats; updated.speed = speed
        if save(updated) { dismiss() } else { validationMessage = "保存失败，请检查片段设置。" }
    }
}

@MainActor
private struct LibraryView: View {
    @ObservedObject var model: PlayerModel
    @Environment(\.dismiss) private var dismiss
    @State private var deleteRecord: VideoRecord?
    let onSelect: (VideoRecord) -> Void
    var body: some View {
        NavigationStack {
            List {
                if model.library.videos.isEmpty { Text("尚未导入视频。返回主界面打开文件即可。").foregroundStyle(.secondary) }
                ForEach(model.library.videos) { record in
                    Button { onSelect(record) } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(record.name).font(.headline).foregroundStyle(.primary)
                            Text("\(record.segments.count) 个片段 · \(record.subtitles.count) 条字幕 · \(timeString(record.position, precise: false))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }.swipeActions { Button(role: .destructive) { deleteRecord = record } label: { Label("移除记录", systemImage: "trash") } }
                }
                if !model.library.videos.isEmpty { Text("若文件访问授权失效，重新选择同一文件即可恢复片段与字幕。移除记录不会删除原视频。")
                    .font(.footnote).foregroundStyle(.secondary) }
            }
            .navigationTitle("视频资料库").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .alert("删除此视频的设置？", isPresented: Binding(get: { deleteRecord != nil }, set: { if !$0 { deleteRecord = nil } })) {
                Button("删除记录", role: .destructive) { if let record = deleteRecord { model.forget(record.id) }; deleteRecord = nil }
                Button("取消", role: .cancel) { deleteRecord = nil }
            } message: { Text("片段及字幕记录会删除，原视频文件不会被删除。") }
        }.preferredColorScheme(.dark).tint(accent)
    }
}
