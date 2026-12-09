import SwiftUI
import UniformTypeIdentifiers

private enum BrowserRoute: Hashable {
    case shares(UUID)
    case directory(DirectoryLocation)
}

struct FileBrowserView: View {
    let app: AppState
    @State private var path: [BrowserRoute] = []
    @State private var editingServer: SMBServer?
    @State private var removingServer: SMBServer?
    @State private var importing = false
    @State private var relinkingVideo: UUID?
    @State private var didRestore = false

    private var recent: [VideoRecord] {
        Array(app.store.config.videos.filter { $0.isWatched && $0.lastPlayed != nil }
            .sorted { ($0.lastPlayed ?? .distantPast) > ($1.lastPlayed ?? .distantPast) }.prefix(12))
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section("位置") {
                    ForEach(app.store.config.servers) { server in
                        NavigationLink(value: BrowserRoute.shares(server.id)) {
                            Label {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(server.name)
                                    Text(server.host).font(.caption).foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: "desktopcomputer").foregroundStyle(.tint)
                            }
                        }
                        .contextMenu {
                            Button("编辑服务器", systemImage: "pencil") { editingServer = server }
                            Button("移除服务器", systemImage: "trash", role: .destructive) { removingServer = server }
                        }
                    }
                    Button { editingServer = SMBServer() } label: { Label("添加服务器", systemImage: "plus.circle") }
                    Button { relinkingVideo = nil; importing = true } label: { Label("打开本地文件", systemImage: "folder") }
                }
                if !recent.isEmpty {
                    Section("最近播放") {
                        ForEach(recent) { record in
                            Button { app.open(record.reference) } label: {
                                MediaFileRow(app: app, item: record.mediaItem, record: record)
                            }
                            .contextMenu {
                                VideoFileActions(app: app, item: record.mediaItem, record: record)
                                if case .local = record.reference {
                                    Button("重新关联本地视频", systemImage: "link") { relinkingVideo = record.id; importing = true }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("文件")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { editingServer = SMBServer() } label: { Image(systemName: "plus") }
                        .accessibilityLabel("添加服务器")
                }
            }
            .navigationDestination(for: BrowserRoute.self) { route in
                switch route {
                case .shares(let id):
                    ShareBrowserView(app: app, serverID: id, open: { path.append(.directory($0)) })
                case .directory(let location):
                    DirectoryBrowserView(app: app, location: location, openFolder: { path.append(.directory($0)) })
                }
            }
            .sheet(item: $editingServer) { server in
                ServerEditorView(store: app.store, server: server) { saved in
                    path = [.shares(saved.id)]
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.movie, .video, .image, .data]) { result in
                defer { relinkingVideo = nil }
                switch result {
                case .success(let url):
                    if let videoID = relinkingVideo {
                        do { try app.relinkLocal(videoID: videoID, url: url) }
                        catch { app.errorMessage = error.localizedDescription }
                    } else { app.importLocal(url) }
                case .failure(let error): app.errorMessage = error.localizedDescription
                }
            }
            .confirmationDialog("移除服务器？", isPresented: Binding(get: { removingServer != nil }, set: { if !$0 { removingServer = nil } }), titleVisibility: .visible) {
                Button("移除服务器及相关记录", role: .destructive) {
                    guard let server = removingServer else { return }
                    do { try app.store.removeServer(server.id) }
                    catch { app.errorMessage = error.localizedDescription }
                    removingServer = nil
                }
                Button("取消", role: .cancel) { removingServer = nil }
            } message: { Text("此服务器的播放记录和精选片段也会被移除。不会删除电脑上的文件。") }
        }
        .task {
            guard !didRestore else { return }
            didRestore = true
            guard let last = app.store.config.lastDirectory, app.store.config.server(last.serverID) != nil else { return }
            var restored: [BrowserRoute] = [.shares(last.serverID), .directory(DirectoryLocation(serverID: last.serverID, share: last.share))]
            var current = ""
            for component in last.path.split(separator: "/") {
                guard let next = try? SMBPath.child(current, String(component)) else { break }
                current = next
                restored.append(.directory(DirectoryLocation(serverID: last.serverID, share: last.share, path: current)))
            }
            path = restored
        }
        .onChange(of: path) { _, newPath in
            if case .directory(let location)? = newPath.last { app.store.update { $0.lastDirectory = location } }
        }
    }
}

private struct ShareBrowserView: View {
    let app: AppState
    let serverID: UUID
    let open: (DirectoryLocation) -> Void
    @State private var shares: [ShareItem] = []
    @State private var loading = true
    @State private var errorMessage: String?
    @State private var manualShare = ""
    @State private var enteringShare = false
    @State private var editingServer: SMBServer?

    var body: some View {
        List {
            if loading && shares.isEmpty {
                HStack { Spacer(); ProgressView("连接中…"); Spacer() }
            } else if let errorMessage {
                Section {
                    Text(errorMessage).font(.subheadline).foregroundStyle(.secondary)
                    Button("重新连接") { Task { await load() } }
                }
            } else if shares.isEmpty {
                Text("未发现可见共享目录").foregroundStyle(.secondary)
            }
            Section("共享目录") {
                ForEach(shares) { share in
                    Button { open(DirectoryLocation(serverID: serverID, share: share.name)) } label: {
                        HStack {
                            Image(systemName: "folder.fill").foregroundStyle(.tint)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(share.name).foregroundStyle(.primary)
                                if !share.comment.isEmpty { Text(share.comment).font(.caption).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                        }
                    }
                }
                Button { manualShare = ""; enteringShare = true } label: { Label("输入共享名称", systemImage: "folder.badge.plus") }
            }
        }
        .navigationTitle(app.store.config.server(serverID)?.name ?? "共享目录")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("刷新", systemImage: "arrow.clockwise") { Task { await load() } }
                    Button("编辑服务器", systemImage: "pencil") { editingServer = app.store.config.server(serverID) }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .sheet(item: $editingServer) { server in
            ServerEditorView(store: app.store, server: server) { _ in Task { await load() } }
        }
        .alert("打开共享", isPresented: $enteringShare) {
            TextField("例如 Videos", text: $manualShare).autocorrectionDisabled()
            Button("打开") {
                let name = manualShare.trimmingCharacters(in: .whitespacesAndNewlines)
                if SMBPath.isComponent(name) { open(DirectoryLocation(serverID: serverID, share: name)) }
                else { app.errorMessage = "共享名称无效。" }
            }
            Button("取消", role: .cancel) {}
        } message: { Text("输入 Windows 中设置的共享名称（不是磁盘路径）。") }
        .task(id: serverID) { await load() }
        .refreshable { await load() }
    }

    @MainActor private func load() async {
        loading = true
        errorMessage = nil
        defer { loading = false }
        do { shares = try await app.client(for: serverID).shares() }
        catch is CancellationError {} catch { errorMessage = "连接失败：\(error.localizedDescription)" }
    }
}

private struct DirectoryBrowserView: View {
    let app: AppState
    let location: DirectoryLocation
    let openFolder: (DirectoryLocation) -> Void
    @State private var entries: [MediaItem] = []
    @State private var search = ""
    @State private var loading = true
    @State private var errorMessage: String?
    @State private var selectedInfo: MediaItem?
    @State private var generation = UUID()

    private var visible: [MediaItem] {
        let settings = app.store.config.settings
        return settings.sort.sorted(entries.filter { item in
            settings.filter.includes(item) && (search.isEmpty || item.name.localizedStandardContains(search))
        })
    }
    private var records: [MediaReference: VideoRecord] {
        Dictionary(app.store.config.videos.map { ($0.reference, $0) }, uniquingKeysWith: { _, last in last })
    }
    private var displayed: [MediaItem] {
        WatchPresentation.filtered(visible, records: records, filter: app.store.config.settings.videoWatchFilter)
    }
    private var latest: MediaReference? { WatchPresentation.latest(in: entries, records: records) }
    private var title: String { location.path.isEmpty ? location.share : (location.path as NSString).lastPathComponent }

    var body: some View {
        Group {
            if app.store.config.settings.browserLayout == .grid { gridContent }
            else { listContent }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "搜索当前文件夹")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    app.store.update { $0.settings.browserLayout = $0.settings.browserLayout == .list ? .grid : .list }
                } label: {
                    Image(systemName: app.store.config.settings.browserLayout == .list ? BrowserLayout.grid.symbol : BrowserLayout.list.symbol)
                }.accessibilityLabel(app.store.config.settings.browserLayout == .list ? "网格显示" : "列表显示")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Section("排序") {
                        ForEach(BrowserSort.allCases) { sort in
                            Button { app.store.update { $0.settings.sort = sort } } label: {
                                if app.store.config.settings.sort == sort { Label(sort.title, systemImage: "checkmark") }
                                else { Text(sort.title) }
                            }
                        }
                    }
                    Section("类型") {
                        ForEach(BrowserFilter.allCases) { filter in
                            Button { app.store.update { $0.settings.filter = filter } } label: {
                                if app.store.config.settings.filter == filter { Label(filter.title, systemImage: "checkmark") }
                                else { Text(filter.title) }
                            }
                        }
                    }
                    Section("视频观看状态") {
                        ForEach(WatchFilter.allCases) { filter in
                            Button { app.store.update { $0.settings.watchFilter = filter == .all ? nil : filter } } label: {
                                if app.store.config.settings.videoWatchFilter == filter { Label(filter.title, systemImage: "checkmark") }
                                else { Text(filter.title) }
                            }
                        }
                    }
                    Button("刷新", systemImage: "arrow.clockwise") { Task { await load() } }
                } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel("排序、筛选与刷新")
            }
        }
        .task(id: location) { await load() }
        .refreshable { await load() }
        .sheet(item: $selectedInfo) { item in
            NavigationStack {
                Form {
                    LabeledContent("名称", value: item.name)
                    LabeledContent("共享路径", value: item.reference.path)
                    if let size = item.size { LabeledContent("大小", value: ByteCountFormatter.string(fromByteCount: size, countStyle: .file)) }
                    if let date = item.modified { LabeledContent("修改日期") { Text(date, format: .dateTime.year().month().day().hour().minute()) } }
                    if item.kind == .subtitle { Text("可在播放视频时，从字幕面板添加此文件。").foregroundStyle(.secondary) }
                }
                .navigationTitle("文件信息")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { selectedInfo = nil } } }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private var listContent: some View {
        let items = displayed
        let lookup = records
        let last = latest
        return List {
            if loading || errorMessage != nil || items.isEmpty { directoryStatus }
            ForEach(items) { item in
                let isLast = item.kind == .video && WatchPresentation.appearance(for: item.reference, record: lookup[item.reference], latest: last) == .lastWatched
                Button { select(item) } label: {
                    MediaFileRow(app: app, item: item, record: lookup[item.reference], isLast: isLast)
                }
                .listRowBackground(isLast ? Color.accentColor.opacity(0.10) : Color.clear)
                .contextMenu { actions(item) }
            }
            if !items.isEmpty { Text("\(items.count) 个项目").font(.footnote).foregroundStyle(.secondary) }
        }
    }

    private var gridContent: some View {
        let items = displayed
        let lookup = records
        let last = latest
        return ScrollView {
            if loading || errorMessage != nil || items.isEmpty { directoryStatus.padding(.horizontal) }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 108), spacing: 12, alignment: .top)], alignment: .leading, spacing: 18) {
                ForEach(items) { item in
                    let isLast = item.kind == .video && WatchPresentation.appearance(for: item.reference, record: lookup[item.reference], latest: last) == .lastWatched
                    Button { select(item) } label: {
                        MediaGridCell(app: app, item: item, record: lookup[item.reference], isLast: isLast)
                    }
                    .buttonStyle(.plain)
                    .contextMenu { actions(item) }
                }
            }.padding(.horizontal, 12).padding(.vertical, 8)
            if !items.isEmpty { Text("\(items.count) 个项目").font(.footnote).foregroundStyle(.secondary).padding(.bottom, 12) }
        }
    }
    @ViewBuilder private func actions(_ item: MediaItem) -> some View {
        if item.kind == .video { VideoFileActions(app: app, item: item, record: records[item.reference]) }
        Button("文件信息", systemImage: "info.circle") { selectedInfo = item }
    }

    @ViewBuilder private var directoryStatus: some View {
        if loading && entries.isEmpty {
            ProgressView("正在读取目录…").frame(maxWidth: .infinity).padding(.vertical, 20)
        } else if let errorMessage {
            VStack(alignment: .leading, spacing: 8) {
                Text(errorMessage).font(.subheadline).foregroundStyle(.secondary)
                Button("重新加载") { Task { await load() } }
            }.padding(.vertical, 8)
        } else if displayed.isEmpty && !loading {
            ContentUnavailableView(search.isEmpty ? "没有文件" : "未找到匹配文件", systemImage: "folder", description: Text("可以调整筛选条件或下拉刷新。"))
        }
    }

    private func select(_ item: MediaItem) {
        switch item.kind {
        case .folder:
            openFolder(DirectoryLocation(serverID: location.serverID, share: location.share, path: item.reference.path))
        case .video: app.open(item.reference, item: item)
        case .image: app.openGallery(visible, startingAt: item.reference)
        default: selectedInfo = item
        }
    }
    @MainActor private func load() async {
        let token = UUID()
        let restoreRevision = app.store.restoreRevision
        generation = token
        loading = true
        errorMessage = nil
        defer { if generation == token { loading = false } }
        do {
            let result = try await app.client(for: location.serverID).list(location)
            guard generation == token, restoreRevision == app.store.restoreRevision, !Task.isCancelled else { return }
            entries = result
            app.updateVideoMetadata(result)
        } catch is CancellationError {} catch {
            if generation == token { errorMessage = "读取目录失败：\(error.localizedDescription)" }
        }
    }
}

private struct VideoFileActions: View {
    let app: AppState
    let item: MediaItem
    let record: VideoRecord?
    var body: some View {
        Button("从头播放", systemImage: "play") { app.open(item.reference, item: item, fromStart: true) }
        if record?.isCompleted != true {
            Button("标记为已看完", systemImage: "checkmark.circle") { app.markVideo(item, completed: true) }
        }
        if record?.isWatched == true {
            Button("标记为未观看", systemImage: "eye.slash") { app.markVideo(item, completed: false) }
        }
        Button("重新生成自动封面", systemImage: "arrow.clockwise") { app.regenerateCover(item) }
    }
}

private struct MediaFileRow: View {
    let app: AppState
    let item: MediaItem
    let record: VideoRecord?
    var isLast = false
    var body: some View {
        HStack(spacing: 12) {
            if item.kind == .video || item.kind == .image {
                MediaPreview(app: app, item: item, record: record)
                    .frame(width: 112, height: 64).clipShape(RoundedRectangle(cornerRadius: 7))
                    .overlay(alignment: .bottom) {
                        if let record, record.isWatched, record.progress > 0 {
                            ProgressView(value: record.progress).tint(isLast ? Color.accentColor : Color.white.opacity(0.85)).padding(4)
                        }
                    }
            } else {
                Image(systemName: item.kind.symbol).font(.title2).frame(width: 32)
                    .foregroundStyle(item.kind == .folder ? Color.accentColor : Color.secondary)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(item.name).foregroundStyle(isLast ? Color.accentColor : record?.isWatched == true ? Color.secondary : Color.primary).lineLimit(2)
                if item.kind == .video {
                    HStack(spacing: 5) {
                        Text(isLast ? "上次观看 · \(record?.watchDescription ?? "已观看")" : record?.watchDescription ?? "未观看").foregroundStyle(isLast || record?.isWatched != true ? Color.accentColor : Color.secondary)
                        if isLast, let record, record.position > 0, !record.isCompleted {
                            Text("· 继续 \(timeString(record.position, precise: false))").foregroundStyle(.secondary)
                        }
                    }.font(.caption).lineLimit(1)
                }
                HStack(spacing: 6) {
                    if item.kind != .folder, let size = item.size { Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)) }
                    if let record, !record.segments.isEmpty { Text("\(record.segments.count) 个精选") }
                }.font(.caption2).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if item.kind == .folder { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary) }
            else if isLast { Image(systemName: "play.circle.fill").foregroundStyle(.tint) }
            else if record?.isCompleted == true { Image(systemName: "checkmark.circle.fill").foregroundStyle(.secondary) }
            else if item.kind == .video && record?.isWatched != true { Circle().fill(Color.accentColor).frame(width: 8, height: 8) }
        }
        .contentShape(Rectangle())
    }
}

private struct MediaGridCell: View {
    let app: AppState
    let item: MediaItem
    let record: VideoRecord?
    var isLast = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            MediaPreview(app: app, item: item, record: record)
                .aspectRatio(item.kind == .video ? 16.0 / 9.0 : 1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(alignment: .bottom) {
                    if let record, record.isWatched, record.progress > 0 {
                        ProgressView(value: record.progress).tint(isLast ? Color.accentColor : Color.white.opacity(0.85)).padding(4)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if record?.isCompleted == true || isLast {
                        Image(systemName: isLast ? "play.circle.fill" : "checkmark.circle.fill")
                            .font(.system(size: 16)).foregroundStyle(isLast ? Color.accentColor : Color.white).shadow(radius: 3).padding(5)
                    } else if item.kind == .video && record?.isWatched != true {
                        Circle().fill(Color.accentColor).frame(width: 9, height: 9).padding(6)
                    }
                }
            Text(item.name).font(.caption.weight(.medium)).foregroundStyle(isLast ? Color.accentColor : record?.isWatched == true ? Color.secondary : Color.primary).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            if item.kind == .video {
                Text(isLast ? "上次观看 · \(record?.watchDescription ?? "已观看")" : record?.watchDescription ?? "未观看").font(.caption2)
                    .foregroundStyle(isLast || record?.isWatched != true ? Color.accentColor : Color.secondary)
            }
            if let record, !record.segments.isEmpty {
                Text("\(record.segments.count) 个精选").font(.caption2).foregroundStyle(.secondary)
            } else if item.kind != .folder, let size = item.size {
                Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)).font(.caption2).foregroundStyle(.secondary)
            }
        }.padding(4).background(isLast ? Color.accentColor.opacity(0.10) : Color.clear, in: RoundedRectangle(cornerRadius: 10)).contentShape(Rectangle())
    }
}
