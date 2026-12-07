import SwiftUI

/// Shared business fields for both the live AB editor and the offline library editor.
struct SegmentDetailsFields: View {
    let video: MediaReference
    let number: Int
    let collections: [SegmentCollection]
    @Binding var title: String
    @Binding var speed: Double
    @Binding var repeats: Int
    @Binding var collectionID: UUID?
    private var speeds: [Double] {
        let defaults: [Double] = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 2.5, 3]
        return defaults.contains(speed) ? defaults : (defaults + [speed]).sorted()
    }
    var body: some View {
        TextField("自定义标题（可留空）", text: $title)
        LabeledContent("显示名称") {
            Text(Segment(number: number, title: title, start: 0, end: 1).displayName(video: video))
                .multilineTextAlignment(.trailing).foregroundStyle(.secondary)
        }
        Picker("收藏夹", selection: $collectionID) {
            Text("未分类").tag(nil as UUID?)
            ForEach(collections) { collection in Text(collection.name).tag(Optional(collection.id)) }
        }
        Picker("播放速度", selection: $speed) {
            ForEach(speeds, id: \.self) { Text(rateLabel($0)).tag($0) }
        }
        Stepper("队列重复次数：\(repeats)", value: $repeats, in: 1...999)
    }
}

struct FavoriteEditorView: View {
    let store: ConfigStore
    let entry: FavoriteEntry
    @Environment(\.dismiss) private var dismiss
    @State private var start: String
    @State private var end: String
    @State private var title: String
    @State private var speed: Double
    @State private var repeats: Int
    @State private var collectionID: UUID?
    @State private var failure: String?

    init(store: ConfigStore, entry: FavoriteEntry) {
        self.store = store; self.entry = entry
        _start = State(initialValue: timeString(entry.segment.start))
        _end = State(initialValue: timeString(entry.segment.end))
        _title = State(initialValue: entry.segment.title)
        _speed = State(initialValue: entry.segment.speed)
        _repeats = State(initialValue: entry.segment.repeats)
        _collectionID = State(initialValue: entry.segment.collectionID)
    }
    private var range: ABRange? {
        guard let a = parseTime(start), let b = parseTime(end) else { return nil }
        let range = ABRange(start: a, end: b)
        let duration = store.config.videos.first { $0.id == entry.videoID }?.duration ?? 0
        return range.isValid(duration: duration > 0 ? duration : b) ? range : nil
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("原视频") { Text(entry.reference.name).foregroundStyle(.secondary) }
                Section {
                    HStack { Text("A 起点"); TextField("00:00:00.000", text: $start).keyboardType(.numbersAndPunctuation).monospacedDigit().multilineTextAlignment(.trailing) }
                    HStack { Text("B 终点"); TextField("00:00:00.000", text: $end).keyboardType(.numbersAndPunctuation).monospacedDigit().multilineTextAlignment(.trailing) }
                    LabeledContent("片段时长", value: range.map { timeString($0.end - $0.start) } ?? "—")
                } header: { Text("区间") } footer: { Text("支持秒数或时:分:秒.毫秒。无需打开原视频即可编辑。") }
                Section("片段设置") {
                    SegmentDetailsFields(video: entry.reference, number: entry.segment.number, collections: store.config.collections,
                                         title: $title, speed: $speed, repeats: $repeats, collectionID: $collectionID)
                }
            }
            .navigationTitle("编辑片段")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存", action: save).disabled(range == nil) }
            }
            .alert("无法保存", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("好", role: .cancel) { failure = nil }
            } message: { Text(failure ?? "") }
        }
        .presentationDetents([.large])
    }
    private func save() {
        guard let range else { return }
        do {
            var segment = entry.segment
            segment.start = range.start; segment.end = range.end
            segment.title = title; segment.speed = speed; segment.repeats = repeats; segment.collectionID = collectionID
            var config = store.config
            try config.saveSegment(videoID: entry.videoID, segment: segment)
            try store.replace(config)
            dismiss()
        } catch { failure = error.localizedDescription }
    }
}

struct SegmentQueueView: View {
    let session: PlaybackSession
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                if let queue = session.queue {
                    Section {
                        Label(queue.mode.title, systemImage: queue.mode.symbol)
                        LabeledContent("队列进度", value: "\(queue.index + 1) / \(queue.count)")
                        Button("下一片段", systemImage: "forward.end.fill") { session.nextQueueItem() }
                        Button("结束队列", systemImage: "stop.circle", role: .destructive) { session.stopLoop(); dismiss() }
                    }
                    Section("播放顺序") {
                        ForEach(Array(queue.entries.enumerated()), id: \.element.id) { index, entry in
                            Button { session.selectQueueItem(index); dismiss() } label: {
                                FavoriteRow(entry: entry, icon: queue.index == index ? "waveform.circle.fill" : "play.circle")
                            }
                        }
                    }
                } else {
                    ContentUnavailableView("队列已结束", systemImage: "checkmark.circle", description: Text("可以关闭面板，继续普通播放。"))
                }
            }
            .navigationTitle("精选队列")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
