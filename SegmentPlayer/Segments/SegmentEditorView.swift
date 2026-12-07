import SwiftUI

/// A single editor is used for temporary AB ranges and persisted favorites.
/// Exact times are entered as seconds or HH:MM:SS.mmm. Preview never cuts the original media.
struct SegmentEditorView: View {
    let session: PlaybackSession
    var existing: Segment? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var start = ""
    @State private var end = ""
    @State private var title = ""
    @State private var repeats = 1
    @State private var speed = 1.0
    @State private var collectionID: UUID?
    @State private var failure: String?
    @State private var initialized = false
    @State private var editingVideoID: UUID?
    private var range: ABRange? {
        guard editingVideoID == session.record.id, let a = parseTime(start), let b = parseTime(end) else { return nil }
        let result = ABRange(start: a, end: b)
        return result.isValid(duration: session.engine.duration) ? result : nil
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        Button { session.jump(-1) } label: { Image(systemName: "minus.circle").font(.title3) }.buttonStyle(.borderless)
                        Button { session.togglePlayback() } label: { Image(systemName: session.engine.wantsPlayback ? "pause.fill" : "play.fill").font(.title3) }.buttonStyle(.borderless)
                        Button { session.jump(1) } label: { Image(systemName: "plus.circle").font(.title3) }.buttonStyle(.borderless)
                        Spacer()
                        Text(timeString(session.engine.position)).font(.subheadline.monospacedDigit())
                    }
                    timeField("A 起点", value: $start, current: { start = timeString(session.engine.position) })
                    timeField("B 终点", value: $end, current: { end = timeString(session.engine.position) })
                    if session.engine.duration > 0 {
                        GeometryReader { geo in
                            let width = geo.size.width
                            let duration = session.engine.duration
                            ZStack(alignment: .leading) {
                                Capsule().fill(.secondary.opacity(0.2)).frame(height: 5)
                                if let range {
                                    Capsule().fill(.blue).frame(width: width * CGFloat((range.end - range.start) / duration), height: 7)
                                        .offset(x: width * CGFloat(range.start / duration))
                                }
                                Circle().fill(.primary).frame(width: 9, height: 9)
                                    .offset(x: width * CGFloat(min(1, max(0, session.engine.position / duration))) - 4.5)
                            }.frame(maxHeight: .infinity)
                        }.frame(height: 14)
                        LabeledContent("片段时长", value: range.map { timeString($0.end - $0.start) } ?? "—")
                    }
                } header: { Text("区间") } footer: { Text("可输入秒数或时:分:秒.毫秒，区间至少 0.2 秒。网络视频的实际跳转精度取决于编码与 VLC。") }
                Section {
                    Button("预览循环", systemImage: "repeat") { preview() }.disabled(range == nil || !session.engine.seekable)
                    Button("应用区间", systemImage: "checkmark.circle") {
                        guard let range else { return }
                        do { try session.setRange(range); dismiss() } catch { failure = error.localizedDescription }
                    }.disabled(range == nil)
                }
                Section("精选片段") {
                    SegmentDetailsFields(video: session.record.reference, number: existing?.number ?? session.nextSegmentNumber,
                                         collections: session.collections, title: $title, speed: $speed, repeats: $repeats, collectionID: $collectionID)
                    Button(existing == nil ? "收藏片段" : "保存修改", systemImage: "bookmark.fill") { save() }
                        .disabled(range == nil)
                }
            }
            .navigationTitle(existing == nil ? "A-B 片段" : "编辑片段")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .alert("无法完成", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("好", role: .cancel) { failure = nil }
            } message: { Text(failure ?? "") }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onAppear {
            guard !initialized else { return }
            initialized = true
            editingVideoID = session.record.id
            let a = existing?.start ?? session.abStart ?? min(session.engine.position, max(0, session.engine.duration - 0.2))
            let b = existing?.end ?? session.abEnd ?? min(session.engine.duration, a + 10)
            start = timeString(max(0, a))
            end = timeString(max(0, b))
            title = existing?.title ?? ""
            repeats = existing?.repeats ?? 1
            speed = existing?.speed ?? session.engine.speed
            collectionID = existing?.collectionID
        }
    }
    private func timeField(_ label: String, value: Binding<String>, current: @escaping () -> Void) -> some View {
        HStack {
            Text(label).frame(width: 58, alignment: .leading)
            TextField("00:00:00.000", text: value)
                .font(.body.monospacedDigit()).keyboardType(.numbersAndPunctuation)
                .autocorrectionDisabled()
            Button("取当前") { current() }.font(.subheadline).buttonStyle(.borderless)
        }
    }
    private func preview() {
        guard let range else { return }
        do { try session.setRange(range); session.setSpeed(speed); try session.startLoop(); dismiss() }
        catch { failure = error.localizedDescription }
    }
    private func save() {
        guard let range else { return }
        var segment = existing ?? Segment(number: session.nextSegmentNumber, start: range.start, end: range.end)
        segment.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        segment.start = range.start; segment.end = range.end; segment.repeats = repeats; segment.speed = speed; segment.collectionID = collectionID
        do { try session.saveSegment(segment); dismiss() }
        catch { failure = error.localizedDescription }
    }
}

struct CurrentSegmentsView: View {
    let session: PlaybackSession
    @Environment(\.dismiss) private var dismiss
    @State private var editing: Segment?
    @State private var creating = false
    @State private var error: String?
    var body: some View {
        NavigationStack {
            List {
                if session.savedSegments.isEmpty {
                    ContentUnavailableView("暂无精选片段", systemImage: "bookmark", description: Text("标记 A/B 点并收藏区间，原始视频保持不变。"))
                }
                ForEach(session.savedSegments) { segment in
                    Button {
                        do { try session.playSegment(segment); dismiss() }
                        catch { self.error = error.localizedDescription }
                    } label: {
                        HStack(alignment: .center, spacing: 12) {
                            Image(systemName: session.playingSegmentID == segment.id ? "repeat.circle.fill" : "play.circle")
                                .font(.title2).foregroundStyle(.tint)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(segment.displayName(video: session.record.reference)).foregroundStyle(.primary)
                                Text("\(timeString(segment.start, precise: false)) – \(timeString(segment.end, precise: false))")
                                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                Text("\(rateLabel(segment.speed)) · 队列重复 \(segment.repeats) 次")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .swipeActions {
                        Button("删除", systemImage: "trash", role: .destructive) { session.deleteSegment(segment.id) }
                        Button("编辑", systemImage: "pencil") { editing = segment }.tint(.blue)
                    }
                    .contextMenu {
                        Button("编辑", systemImage: "pencil") { editing = segment }
                        Button("删除", systemImage: "trash", role: .destructive) { session.deleteSegment(segment.id) }
                    }
                }
            }
            .navigationTitle("精选片段")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button { creating = true } label: { Image(systemName: "plus") }
                        .disabled(session.engine.duration <= 0 || !session.engine.seekable)
                        .accessibilityLabel("新增片段")
                }
            }
            .sheet(item: $editing) { SegmentEditorView(session: session, existing: $0) }
            .sheet(isPresented: $creating) { SegmentEditorView(session: session) }
            .alert("无法播放片段", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("好", role: .cancel) { error = nil }
            } message: { Text(error ?? "") }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
