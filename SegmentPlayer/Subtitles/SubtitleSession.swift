import Foundation
import Observation

/// Loads subtitles independently of video decoding. Text cues and user styles are durable
/// per-video data; remote file selection is read-only.
@MainActor @Observable
final class SubtitleSession {
    private(set) var tracks: [SubtitleTrack]
    private(set) var embeddedID: Int32
    private(set) var embeddedDelay: Double
    private(set) var automaticCandidates: [MediaItem] = []
    private(set) var discovering = false
    private(set) var loading = false
    var errorMessage: String?
    @ObservationIgnored private var indexes: [UUID: CueIndex] = [:]
    @ObservationIgnored private let store: ConfigStore
    @ObservationIgnored private let videoID: UUID
    @ObservationIgnored private let reference: MediaReference
    @ObservationIgnored private let localURL: URL?
    @ObservationIgnored private var autoLoaded: Bool
    @ObservationIgnored private var userChanged = false
    @ObservationIgnored private var closed = false

    init(record: VideoRecord, store: ConfigStore, localURL: URL?) {
        self.store = store
        videoID = record.id
        reference = record.reference
        self.localURL = localURL
        tracks = record.subtitles
        embeddedID = record.embeddedSubtitleID
        embeddedDelay = record.embeddedSubtitleDelay
        autoLoaded = record.subtitleAutoLoaded
        indexes = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, CueIndex($0.cues)) })
    }
    var globalPosition: Double { store.config.settings.subtitlePosition }
    func position(for track: SubtitleTrack) -> Double {
        let enabled = tracks.filter(\.enabled)
        return SubtitlePlacement.normalized(track.style.verticalPosition ?? SubtitlePlacement.nominal(
            global: globalPosition, index: enabled.firstIndex(where: { $0.id == track.id }) ?? 0,
            count: max(1, enabled.count), embedded: embeddedID >= 0))
    }
    var enabledCount: Int { tracks.filter(\.enabled).count + (embeddedID >= 0 ? 1 : 0) }
    var hasVisibleTracks: Bool { enabledCount > 0 }
    var remoteDirectory: DirectoryLocation? {
        guard case let .smb(id, share, path) = reference else { return nil }
        return DirectoryLocation(serverID: id, share: share, path: SMBPath.parent(path))
    }
    func client(for id: UUID) throws -> SMBClient {
        guard let server = store.config.server(id) else { throw AppFailure("找不到此服务器。") }
        return SMBClient(server: server, password: store.password(for: id))
    }
    func text(for track: SubtitleTrack, at time: Double) -> String {
        guard track.enabled else { return "" }
        return indexes[track.id]?.text(at: time - track.offset) ?? ""
    }
    func alreadyImported(_ reference: MediaReference) -> Bool { tracks.contains { $0.source == reference } }

    /// Discover matching siblings. Automatically import at most two only on the first
    /// successful discovery, respecting user changes made while network requests run.
    func discover() async {
        guard !discovering, !closed else { return }
        discovering = true
        defer { discovering = false }
        do {
            if let location = remoteDirectory {
                let client = try client(for: location.serverID)
                let entries = try await client.list(location)
                try Task.checkCancellation()
                guard !closed else { return }
                let matches = SubtitleMatching.preferred(entries.filter { $0.kind == .subtitle }.map(\.name), videoName: reference.name)
                automaticCandidates = matches.compactMap { name in entries.first { $0.name == name && $0.kind == .subtitle } }
                if !autoLoaded && !userChanged && tracks.isEmpty && embeddedID < 0 {
                    for item in automaticCandidates {
                        guard enabledCount < 2 else { break }
                        do {
                            let data = try await client.readFile(item.reference)
                            try Task.checkCancellation()
                            guard !closed, !userChanged else { return }
                            try append(data: data, name: item.name, source: item.reference)
                        } catch is CancellationError { return }
                        catch { errorMessage = "无法加载 \(item.name)：\(error.localizedDescription)" }
                    }
                }
            } else if let localURL {
                // A local file selection may not grant access to its parent directory.
                let directory = localURL.deletingLastPathComponent()
                let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
                let matches = SubtitleMatching.preferred(urls.map(\.lastPathComponent), videoName: reference.name)
                if !autoLoaded && !userChanged && tracks.isEmpty && embeddedID < 0 {
                    for name in matches {
                        guard enabledCount < 2 else { break }
                        try Task.checkCancellation()
                        guard !closed, !userChanged else { return }
                        do {
                            let url = directory.appendingPathComponent(name)
                            let data = try Data(contentsOf: url)
                            try append(data: data, name: name, source: .local(path: url.standardizedFileURL.path))
                        } catch { errorMessage = "无法加载 \(name)：\(error.localizedDescription)" }
                    }
                }
            }
            guard !closed else { return }
            if !autoLoaded && !tracks.isEmpty { autoLoaded = true; persist() }
        } catch is CancellationError { }
        catch {
            // Network subtitle discovery should not interrupt video playback.
            if !closed { errorMessage = "自动查找字幕失败：\(error.localizedDescription)" }
        }
    }
    func importRemote(_ item: MediaItem) async {
        guard item.kind == .subtitle, let id = item.reference.serverID, !loading, !closed else { return }
        userChanged = true
        autoLoaded = true
        errorMessage = nil
        loading = true
        defer { loading = false }
        do {
            let data = try await client(for: id).readFile(item.reference)
            try Task.checkCancellation()
            guard !closed else { return }
            try append(data: data, name: item.name, source: item.reference)
        } catch is CancellationError { }
        catch { if !closed { errorMessage = error.localizedDescription } }
    }
    func importLocal(_ url: URL) {
        guard !closed else { return }
        userChanged = true
        autoLoaded = true
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            guard MediaKind.classify(url.lastPathComponent) == .subtitle else { throw AppFailure("请选择 SRT、ASS、SSA 或 VTT 字幕。") }
            try append(data: Data(contentsOf: url), name: url.lastPathComponent, source: .local(path: url.standardizedFileURL.path))
        } catch { errorMessage = error.localizedDescription }
    }
    private func append(data: Data, name: String, source: MediaReference) throws {
        if let existing = tracks.first(where: { $0.source == source }) {
            enable(existing.id, true)
            return
        }
        var track = try SubtitleParser.parse(data: data, name: name)
        track.source = source
        track.style.size = store.config.settings.subtitleSize
        let second = tracks.contains(where: \.enabled) || embeddedID >= 0
        track.style.color = second ? .yellow : .white
        track.enabled = enabledCount < 2
        indexes[track.id] = CueIndex(track.cues)
        tracks.append(track)
        persist()
    }
    func enable(_ id: UUID, _ enabled: Bool) {
        guard let index = tracks.firstIndex(where: { $0.id == id }), tracks[index].enabled != enabled else { return }
        if enabled && enabledCount >= 2 {
            errorMessage = "最多同时显示两条字幕，请先关闭其中一条。"
            return
        }
        userChanged = true
        autoLoaded = true
        tracks[index].enabled = enabled
        persist()
    }
    func update(_ id: UUID, _ change: (inout SubtitleTrack) -> Void) {
        guard let index = tracks.firstIndex(where: { $0.id == id }) else { return }
        change(&tracks[index])
        persist()
    }
    func remove(_ id: UUID) {
        userChanged = true
        autoLoaded = true
        tracks.removeAll { $0.id == id }
        indexes.removeValue(forKey: id)
        persist()
    }
    func selectEmbedded(_ id: Int32) {
        if id >= 0 && embeddedID < 0 && enabledCount >= 2 {
            errorMessage = "最多同时显示两条字幕，请先关闭一条外挂字幕。"
            return
        }
        userChanged = true
        autoLoaded = true
        embeddedID = id
        persist()
    }
    func setEmbeddedDelay(_ value: Double) {
        embeddedDelay = min(60, max(-60, value.isFinite ? value : 0))
        persist()
    }
    func disableAll() {
        userChanged = true
        autoLoaded = true
        for index in tracks.indices { tracks[index].enabled = false }
        embeddedID = -1
        persist()
    }
    func close() { closed = true }
    private func persist() {
        guard !closed else { return }
        let tracks = tracks, id = embeddedID, delay = embeddedDelay, loaded = autoLoaded
        store.update { config in
            config.updateVideo(videoID) {
                $0.subtitles = tracks
                $0.embeddedSubtitleID = id
                $0.embeddedSubtitleDelay = delay
                $0.subtitleAutoLoaded = loaded
            }
        }
    }
}
