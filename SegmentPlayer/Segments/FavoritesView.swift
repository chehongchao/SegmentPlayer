import SwiftUI
import UniformTypeIdentifiers

struct FavoritesView: View {
    let app: AppState
    @State private var scope = FavoriteScope.all
    @State private var search = ""
    @State private var editing: FavoriteEntry?
    @State private var collectionEditor: SegmentCollection?
    @State private var deletingCollection: SegmentCollection?
    @State private var relinkingVideo: UUID?
    @State private var importing = false

    private var config: AppConfig { app.store.config }
    private var entries: [FavoriteEntry] { config.favorites(scope: scope, query: search, sort: config.settings.favoriteSort) }
    private var canReorder: Bool { config.settings.favoriteSort == .manual && search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var selectedCollection: SegmentCollection? {
        guard case .collection(let id) = scope else { return nil }
        return config.collections.first { $0.id == id }
    }
    private var scopes: [FavoriteScope] { [.all, .unfiled] + config.collections.map { .collection($0.id) } }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("收藏夹", selection: $scope) {
                        ForEach(scopes) { item in
                            Text(item.title(in: config)).tag(item)
                        }
                    }.pickerStyle(.menu)
                    if !entries.isEmpty {
                        HStack(spacing: 12) {
                            Button { app.playFavorites(entries, mode: .sequential) } label: {
                                Label("播放", systemImage: "play.fill").frame(maxWidth: .infinity)
                            }.buttonStyle(.borderedProminent)
                            Menu {
                                ForEach(SegmentQueueMode.allCases) { mode in
                                    Button(mode.title, systemImage: mode.symbol) { app.playFavorites(entries, mode: mode) }
                                }
                            } label: { Label("播放方式", systemImage: "repeat").frame(maxWidth: .infinity) }
                                .buttonStyle(.bordered)
                        }
                    }
                }
                Section {
                    if entries.isEmpty {
                        ContentUnavailableView(search.isEmpty ? "暂无精选片段" : "没有匹配的片段", systemImage: "bookmark",
                                               description: Text(search.isEmpty ? "在视频中标记 A/B 点并收藏。" : "试试其他关键词。"))
                            .listRowBackground(Color.clear)
                    }
                    ForEach(entries) { entry in
                        Button { app.open(entry.reference, segment: entry.segment) } label: {
                            FavoriteRow(entry: entry, collectionName: collectionName(entry), icon: "play.circle")
                        }
                        .swipeActions {
                            Button("删除", systemImage: "trash", role: .destructive) { delete(entry) }
                            Button("编辑", systemImage: "pencil") { editing = entry }.tint(.blue)
                        }
                        .contextMenu {
                            Button("单片段循环", systemImage: "repeat.1") { app.open(entry.reference, segment: entry.segment) }
                            Button("编辑", systemImage: "pencil") { editing = entry }
                            Menu {
                                Button("未分类") { move(entry, to: nil) }
                                ForEach(config.collections) { collection in
                                    Button(collection.name) { move(entry, to: collection.id) }
                                }
                            } label: { Label("移动到收藏夹", systemImage: "folder") }
                            if case .local = entry.reference {
                                Button("重新关联本地视频", systemImage: "link") {
                                    relinkingVideo = entry.videoID; importing = true
                                }
                            }
                            Button("删除片段", systemImage: "trash", role: .destructive) { delete(entry) }
                        }
                    }
                    .onMove(perform: canReorder ? reorder : nil)
                } header: {
                    HStack {
                        Text("\(entries.count) 个片段")
                        Spacer()
                        Menu {
                            ForEach(FavoriteSort.allCases) { sort in
                                Button { app.store.update { $0.settings.favoriteSort = sort } } label: {
                                    if config.settings.favoriteSort == sort { Label(sort.title, systemImage: "checkmark") }
                                    else { Text(sort.title) }
                                }
                            }
                        } label: { Label(config.settings.favoriteSort.title, systemImage: "arrow.up.arrow.down").textCase(nil) }
                    }
                }
            }
            .navigationTitle("精选")
            .searchable(text: $search, prompt: "搜索视频或片段")
            .toolbar {
                if canReorder && entries.count > 1 { ToolbarItem(placement: .topBarLeading) { EditButton() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("新建收藏夹", systemImage: "folder.badge.plus") { collectionEditor = SegmentCollection(name: "") }
                        if let collection = selectedCollection {
                            Button("重命名收藏夹", systemImage: "pencil") { collectionEditor = collection }
                            Button("删除收藏夹", systemImage: "trash", role: .destructive) { deletingCollection = collection }
                        }
                    } label: { Image(systemName: "ellipsis.circle").accessibilityLabel("收藏夹管理") }
                }
            }
            .sheet(item: $editing) { FavoriteEditorView(store: app.store, entry: $0) }
            .sheet(item: $collectionEditor) { collection in
                CollectionEditorView(store: app.store, collection: collection) { scope = .collection($0.id) }
            }
            .confirmationDialog("删除收藏夹？", isPresented: Binding(get: { deletingCollection != nil }, set: { if !$0 { deletingCollection = nil } }), titleVisibility: .visible) {
                Button("删除收藏夹", role: .destructive) {
                    if let collection = deletingCollection { app.store.update { $0.deleteCollection(collection.id) }; scope = .all }
                    deletingCollection = nil
                }
                Button("取消", role: .cancel) { deletingCollection = nil }
            } message: { Text("其中的片段会移到未分类，不会删除片段或原视频。") }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.movie, .video, .data]) { result in
                defer { relinkingVideo = nil }
                guard let videoID = relinkingVideo else { return }
                do { try app.relinkLocal(videoID: videoID, url: result.get()) }
                catch { app.errorMessage = error.localizedDescription }
            }
        }
    }

    private func collectionName(_ entry: FavoriteEntry) -> String? {
        config.collections.first { $0.id == entry.segment.collectionID }?.name
    }
    private func delete(_ entry: FavoriteEntry) { app.store.update { $0.deleteSegment(entry.id) } }
    private func move(_ entry: FavoriteEntry, to id: UUID?) {
        do {
            var next = config
            try next.moveSegment(entry.id, to: id)
            try app.store.replace(next)
        } catch { app.errorMessage = error.localizedDescription }
    }
    private func reorder(from source: IndexSet, to destination: Int) {
        var ids = entries.map(\.id)
        ids.move(fromOffsets: source, toOffset: destination)
        app.store.update { $0.reorderFavorites(ids) }
    }
}

struct FavoriteRow: View {
    let entry: FavoriteEntry
    var collectionName: String? = nil
    var icon = "play.circle"
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.title2).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.name).foregroundStyle(.primary).lineLimit(2)
                Text("\(timeString(entry.segment.start, precise: false)) – \(timeString(entry.segment.end, precise: false))")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Text("\(rateLabel(entry.segment.speed)) · \(entry.segment.repeats) 次" + (collectionName.map { " · \($0)" } ?? ""))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}

private struct CollectionEditorView: View {
    let store: ConfigStore
    let collection: SegmentCollection
    let onSaved: (SegmentCollection) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var failure: String?
    var body: some View {
        NavigationStack {
            Form { TextField("收藏夹名称", text: $name) }
                .navigationTitle(collection.name.isEmpty ? "新建收藏夹" : "重命名收藏夹")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("保存", action: save).disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
                }
                .alert("无法保存", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                    Button("好", role: .cancel) { failure = nil }
                } message: { Text(failure ?? "") }
                .onAppear { name = collection.name }
        }
        .presentationDetents([.medium])
    }
    private func save() {
        do {
            var value = collection
            value.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            var next = store.config
            try next.saveCollection(value)
            try store.replace(next)
            onSaved(value)
            dismiss()
        } catch { failure = error.localizedDescription }
    }
}
