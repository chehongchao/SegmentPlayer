import Foundation

func check(_ condition: @autoclosure () -> Bool, _ label: String) {
    if !condition() { fatalError("FAIL: \(label)") }
    print("PASS: \(label)")
}


func makeSnapshot(_ config: AppConfig, passwords: [UUID: String] = [:]) -> ConfigSnapshot {
    var snapshot = ConfigSnapshot(config: config, passwords: passwords, modifiedAt: Date(timeIntervalSince1970: 1_765_000_000))
    snapshot.alignPasswords()
    return snapshot
}

func fullRoundTrip(_ config: AppConfig) throws -> AppConfig {
    try ConfigBackup.decode(ConfigBackup.encode(makeSnapshot(config), scope: .full)).snapshot.config
}

// Build a malformed external document directly, so decoding is tested independently of export validation.
func externalFullBackup(_ config: AppConfig) throws -> Data {
    let snapshot = makeSnapshot(config)
    let encoded = try JSONEncoder().encode(config)
    return try JSONSerialization.data(withJSONObject: [
        "scope": "full",
        "config": try JSONSerialization.jsonObject(with: encoded),
        "passwords": Dictionary(uniqueKeysWithValues: snapshot.passwords.map { ($0.key.uuidString, $0.value) })
    ])
}

check(parseTime("01:02:03.456") == 3723.456, "timecode parsing")
check(parseTime("12.5") == 12.5, "seconds parsing")
check(parseTime("01:60") == nil && parseTime("-1") == nil && parseTime("NaN") == nil, "invalid time rejected")
check(timeString(3723.456) == "01:02:03.456", "timecode formatting")
let srt = "1\r\n00:00:01,250 --> 00:00:03,500\r\n<i>你好</i>\r\nHello\r\n\r\n2\r\n00:00:04,000 --> 00:00:05,000\r\nBye\r\n"
var track = try SubtitleParser.parse(data: Data(srt.utf8), name: "test.srt")
check(track.cues.count == 2, "SRT parsing")
check(track.text(at: 2) == "你好\nHello", "SRT text and timing")
check(track.text(at: 3.5).isEmpty, "subtitle end excluded")
track.offset = 1
check(track.text(at: 1.5).isEmpty && track.text(at: 2.5) == "你好\nHello", "positive subtitle offset")
track.enabled = false
check(track.text(at: 3).isEmpty, "subtitle toggle")
let vtt = "WEBVTT\n\n00:01.000 --> 00:03.000 align:start\nHello &amp; world\n"
let v = try SubtitleParser.parse(data: Data(vtt.utf8), name: "test.vtt")
check(v.text(at: 1.5) == "Hello & world", "WebVTT cue settings and HTML entities")
let ass = "[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\nDialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,{\\i1}你好,hello\\Nworld\n"
let a = try SubtitleParser.parse(data: Data(ass.utf8), name: "test.ass")
check(a.text(at: 2) == "你好,hello\nworld", "ASS commas, overrides, and line break")
let utf16 = srt.data(using: .utf16)!
let utf16Track = try SubtitleParser.parse(data: utf16, name: "utf16.srt")
check(utf16Track.cues.count == 2, "UTF-16 subtitle")
let server = try SMBServer(name: "  PC  ", host: " 192.168.1.22 ", username: "alice").normalized()
check(server.name == "PC" && server.host == "192.168.1.22", "server normalization")
let windowsLogin = try SMBServer(host: "192.168.1.22", username: "PC\\alice").normalized()
check(windowsLogin.username == "alice" && windowsLogin.domain == "PC", "Windows domain account normalization")
check((try? SMBServer(host: "smb://192.168.1.22").normalized()) == nil, "reject malformed host")
check((try? SMBServer(host: "localhost", port: 0).normalized()) == nil, "reject invalid port")
let url = try server.mediaURL(share: "视频 #1", path: "电影/我的片段 100%.mkv")
check(url.scheme == "smb" && url.host == server.host && url.path == "/视频 #1/电影/我的片段 100%.mkv", "SMB Unicode and reserved URL characters")
check(url.absoluteString.contains("%23") && url.absoluteString.contains("%25") && url.user == nil && url.password == nil, "SMB URL escaping without credentials")
check((try? SMBPath.child("Movies", "../escape")) == nil && (try? SMBPath.canonical("Movies/../Other")) == nil, "reject invalid relative paths")
check((try? SMBPath.child("/Movies/", "A.mkv")) == "Movies/A.mkv" && SMBPath.parent("Movies/A.mkv") == "Movies", "canonical directory paths")
let ref = MediaReference.smb(serverID: server.id, share: "Videos", path: "A/Movie.mkv")
let ref2 = MediaReference.smb(serverID: server.id, share: "Videos", path: "B/Movie.mkv")
let ref3 = MediaReference.smb(serverID: UUID(), share: "Videos", path: "A/Movie.mkv")
check(ref != ref2 && ref != ref3 && ref.name == "Movie.mkv", "video identity includes server and path")
check(MediaKind.classify("clip.MKV") == .video && MediaKind.classify("photo.webp") == .image && MediaKind.classify("movie.zh.srt") == .subtitle, "media classification")
check(MediaKind.classify("film.mp4", isDirectory: true) == .folder && MediaKind.classify("notes.pdf") == .other, "folders and unknown formats")
let folder = MediaItem(reference: .smb(serverID: server.id, share: "Videos", path: "Folder"), kind: .folder)
let first = MediaItem(reference: .smb(serverID: server.id, share: "Videos", path: "Movie2.mp4"), kind: .video, size: 10)
let second = MediaItem(reference: .smb(serverID: server.id, share: "Videos", path: "Movie10.mp4"), kind: .video, size: 20)
let photo = MediaItem(reference: .smb(serverID: server.id, share: "Videos", path: "Photo.png"), kind: .image, size: 1)
check(BrowserSort.name.sorted([second, first, folder]).map(\.name) == ["Folder", "Movie2.mp4", "Movie10.mp4"], "natural sorting and folders first")
check(BrowserSort.size.sorted([first, folder, second]).map(\.name) == ["Folder", "Movie10.mp4", "Movie2.mp4"], "size sorting")
check([photo, folder, first].filter(BrowserFilter.images.includes).map(\.kind) == [.image, .folder], "image filter retains folders")
let segment = Segment(number: 1, title: "经典对白", start: 10, end: 20, repeats: 3, speed: 0.75)
check(segment.isValid && segment.displayName(video: ref) == "Movie - 经典对白", "segment naming")
check(Segment(number: 2, start: 10, end: 20).displayName(video: ref) == "Movie - 片段 002", "automatic segment name")
check(!Segment(number: 1, start: 20, end: 10).isValid && !Segment(number: 1, start: 1, end: 2, repeats: 0).isValid, "invalid segment rejected")
var config = AppConfig()
config.upsert(server)
let id = config.rememberVideo(ref)
let differentID = config.rememberVideo(ref2)
check(id != differentID && config.rememberVideo(ref) == id && config.videos.count == 2, "stable persisted record identity")
config.updateVideo(id) { $0.segments = [segment]; $0.subtitles = [v]; $0.position = 10; $0.duration = 60 }
var edited = server; edited.host = "192.168.1.33"; config.upsert(edited)
check(config.servers.count == 1 && config.video(ref)?.id == id && config.video(ref)?.segments == [segment], "changing server IP preserves video and segment association")
let localID = config.rememberVideo(.local(path: "/local/file.mp4"), bookmark: Data([1, 2, 3]))
config.lastDirectory = DirectoryLocation(serverID: server.id, share: "Videos", path: "A")
check(config.settings.orientation == .portrait, "portrait by default")
let saved = try JSONEncoder().encode(config)
let restored = try JSONDecoder().decode(AppConfig.self, from: saved)
check(restored == config, "complete configuration roundtrip")
let portable = config.portableCopy()
check(portable.videos.first { $0.id == localID }?.bookmark == nil && portable.video(ref)?.subtitles == [v], "portable config strips device bookmarks only")

func testDisk() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let disk = ConfigDisk(directory: dir)
    check(try! disk.load() == ConfigSnapshot(), "initial empty snapshot has no modification date")
    let original = makeSnapshot(config, passwords: [server.id: "sample-test-password"])
    try disk.save(original)
    let reopened = ConfigDisk(directory: dir)
    let reloaded = try reopened.load()
    check(reloaded == original && reloaded.config.video(ref)?.segments == [segment], "atomic disk snapshot reload includes configuration and password")
    check(reloaded.passwords[server.id] == "sample-test-password", "credentials reload in same snapshot")
    check(reloaded.config.video(.local(path: "/local/file.mp4"))?.bookmark == Data([1, 2, 3]), "local snapshot retains device authorization")
    var next = reloaded
    next.config.updateVideo(id) { $0.position = 11 }
    next.passwords[server.id] = "changed"
    try disk.save(next)
    let updated = try disk.load()
    check(updated.config.video(ref)?.position == 11 && updated.passwords[server.id] == "changed", "atomic checkpoint replaces configuration and passwords together")
    try Data("broken".utf8).write(to: dir.appendingPathComponent("state.json"))
    check((try? disk.load()) == nil, "corrupt snapshot detected")
}
try testDisk()

func testExistingLocalData() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let oldConfig = dir.appendingPathComponent("config.json")
    let oldPasswords = dir.appendingPathComponent("credentials.json")
    try JSONEncoder().encode(config).write(to: oldConfig)
    try JSONEncoder().encode([server.id: "old-password", UUID(): "orphan"]).write(to: oldPasswords)
    let disk = ConfigDisk(directory: dir)
    let loaded = try disk.load()
    check(loaded.config == config && loaded.passwords == [server.id: "old-password"], "existing installed data and matching passwords preserved")
    check(loaded.modifiedAt != nil && FileManager.default.fileExists(atPath: dir.appendingPathComponent("state.json").path), "existing data committed to one snapshot")
    check(!FileManager.default.fileExists(atPath: oldConfig.path) && !FileManager.default.fileExists(atPath: oldPasswords.path), "old storage removed after successful commit")
    check(try! disk.load() == loaded, "reopening uses committed snapshot")
    try JSONEncoder().encode(config).write(to: oldConfig)
    try Data("broken".utf8).write(to: dir.appendingPathComponent("state.json"))
    check((try? disk.load()) == nil, "corrupt current snapshot never falls back to old data")
    try FileManager.default.removeItem(at: dir.appendingPathComponent("state.json"))
    try Data("broken password file".utf8).write(to: oldPasswords)
    check((try? disk.load()) == nil && FileManager.default.fileExists(atPath: oldConfig.path), "unreadable existing credentials are not overwritten")
}
try testExistingLocalData()
// Round 2: interval scheduling, reliable subtitle identity and persistent player preferences.
let overlapping = CueIndex([
    Cue(start: 3, end: 4, text: "short"),
    Cue(start: 1, end: 10, text: "long"),
    Cue(start: 6, end: 7, text: "later")
])
check(overlapping.text(at: 0).isEmpty, "indexed subtitles before first cue")
check(overlapping.text(at: 3.5) == "long\nshort", "indexed subtitles preserve overlapping cues")
check(overlapping.text(at: 5) == "long", "long overlapping cue remains active")
check(overlapping.text(at: 6.5) == "long\nlater", "later overlapping cue")
check(overlapping.text(at: 10).isEmpty, "indexed subtitle end exclusive")
check(SubtitleMatching.matches(videoName: "电影.MKV", subtitleName: "电影.zh.SRT"), "Unicode and language suffix subtitle match")
check(SubtitleMatching.matches(videoName: "Movie.mp4", subtitleName: "MOVIE.ass"), "case insensitive exact subtitle match")
check(!SubtitleMatching.matches(videoName: "Movie.mp4", subtitleName: "Movie2.srt") && !SubtitleMatching.matches(videoName: "Movie.mp4", subtitleName: "Movie.jpg"), "unrelated siblings excluded")
check(SubtitleMatching.preferred(["Movie.zh.srt", "Movie2.srt", "Movie.en.srt", "Movie.ass"], videoName: "Movie.mkv") == ["Movie.ass", "Movie.en.srt", "Movie.zh.srt"], "exact subtitle preferred then natural order")
let range = ABRange(start: 10, end: 20)
check(range.isValid(duration: 20) && range.contains(10) && !range.contains(20), "AB range and exclusive end")
check(!range.isValid(duration: 19) && !ABRange(start: 2, end: 2.1).isValid(duration: 10), "invalid AB duration rejected")
check(ABRange(start: 1, end: 1.2).isValid(duration: 10), "minimum interval tolerates floating point rounding")
var loop = ABLoop()
loop.start(range)
check(loop.nextSeek(position: 23, playing: true, seeking: true, ended: false) == nil && loop.completed == 0, "loop waits for initial seek")
check(loop.nextSeek(position: 23, playing: false, seeking: false, ended: false) == nil && loop.waitingForSeek, "buffering cannot arm loop")
check(loop.nextSeek(position: 10.1, playing: true, seeking: false, ended: false) == nil && !loop.waitingForSeek, "loop arms at A")
check(loop.nextSeek(position: 20.1, playing: false, seeking: false, ended: false) == nil, "paused playback does not loop")
check(loop.nextSeek(position: 20.1, playing: true, seeking: false, ended: false) == 10 && loop.completed == 1, "B triggers one seek to A")
check(loop.nextSeek(position: 20.1, playing: true, seeking: true, ended: false) == nil && loop.completed == 1, "stale B does not retrigger")
check(loop.nextSeek(position: 10.2, playing: true, seeking: false, ended: false) == nil && !loop.waitingForSeek, "loop rearmed after seek")
check(loop.nextSeek(position: 20, playing: false, seeking: false, ended: true) == 10 && loop.completed == 2, "EOF at B restarts loop")
check(loop.nextSeek(position: 20, playing: false, seeking: false, ended: true) == 10 && loop.completed == 2, "EOF during pending seek does not count twice")
loop.stop()
check(loop.range == nil && loop.completed == 0 && loop.nextSeek(position: 20, playing: true, seeking: false, ended: false) == nil, "stopping AB restores ordinary playback")
var styled = v
styled.style = SubtitleStyle(color: .cyan, size: 28, verticalPosition: 0.65, background: true)
styled.source = .smb(serverID: server.id, share: "Videos", path: "A/Movie.en.srt")
styled.offset = -0.2
var nextConfig = config
nextConfig.settings.aspect = .fill
nextConfig.settings.orientation = .landscape
nextConfig.settings.seekInterval = 15
nextConfig.settings.autoHideControls = false
nextConfig.updateVideo(id) {
    $0.subtitles = [styled]
    $0.embeddedSubtitleID = 4
    $0.embeddedSubtitleDelay = 0.25
    $0.audioTrackID = 2
    $0.subtitleAutoLoaded = true
}
let round2JSON = try JSONEncoder().encode(nextConfig)
let round2Config = try JSONDecoder().decode(AppConfig.self, from: round2JSON)
check(round2Config == nextConfig, "round 2 settings and track selection JSON roundtrip")
check(round2Config.portableCopy().video(ref)?.subtitles.first?.style == styled.style, "portable settings preserve per-track style")
check(round2Config.video(ref)?.subtitles.first?.source == styled.source, "remote subtitle identity persists")
print("All round 2 tests passed.")
check(Segment(number: 1, start: 1, end: 1.2).isValid, "segment minimum interval shares AB rounding tolerance")

// Round 3: global favorites, ordered cross-video queues, and portable full backups.
var library = AppConfig()
library.upsert(edited)
let movieA = MediaReference.smb(serverID: edited.id, share: "Videos", path: "电影/Movie A.mkv")
let movieB = MediaReference.smb(serverID: edited.id, share: "Videos", path: "剧集/Movie B.avi")
let videoA = library.rememberVideo(movieA)
let videoB = library.rememberVideo(movieB)
library.updateVideo(videoA) { $0.duration = 200; $0.subtitles = [styled]; $0.embeddedSubtitleID = 4; $0.position = 42.5 }
library.updateVideo(videoB) { $0.duration = 300; $0.position = 12.5 }
var dialogue = SegmentCollection(name: "  经典对白  ")
try library.saveCollection(dialogue)
check(library.collections.first?.name == "经典对白", "collection creation trims name")
check((try? library.saveCollection(SegmentCollection(name: "经典对白"))) == nil, "duplicate collection rejected")
dialogue.name = "学习"
try library.saveCollection(dialogue)
check(library.collections.count == 1 && library.collections[0].name == "学习", "collection rename retains ID")
let clipA = Segment(number: 1, title: "  开场 ", start: 10, end: 20, repeats: 3, speed: 0.75, collectionID: dialogue.id)
let clipB = Segment(number: 1, title: "结尾", start: 45, end: 55, repeats: 2, speed: 1.5, collectionID: dialogue.id)
let clipC = Segment(number: 1, start: 30, end: 40)
try library.saveSegment(videoID: videoA, segment: clipA)
try library.saveSegment(videoID: videoB, segment: clipB)
try library.saveSegment(videoID: videoA, segment: clipC)
check(library.favorites().map(\.id) == [clipA.id, clipB.id, clipC.id], "global insertion order crosses videos")
check(library.favorites().first?.name == "Movie A - 开场", "global name always includes filename")
check(library.favorites().last?.name == "Movie A - 片段 002", "automatic per-video numbering")
check(library.favorites(scope: .collection(dialogue.id)).map(\.id) == [clipA.id, clipB.id], "collection filter across videos")
check(library.favorites(scope: .unfiled).map(\.id) == [clipC.id], "unfiled filter")
check(library.favorites(query: "Movie B").map(\.id) == [clipB.id], "search by source filename")
check(library.favorites(query: "开场").map(\.id) == [clipA.id], "search by segment title")
check(library.favorites(query: "电影").count == 2, "search by relative path")
check(library.favorites(sort: .start).map(\.id) == [clipA.id, clipC.id, clipB.id], "sort by start time")
check(library.favorites(sort: .video).map(\.id) == [clipA.id, clipC.id, clipB.id], "sort by video then start")
library.reorderFavorites([clipB.id, clipC.id, clipA.id])
check(library.favorites().map(\.id) == [clipB.id, clipC.id, clipA.id], "manual global reorder")
library.reorderFavorites([clipA.id, clipB.id])
check(library.favorites().map(\.id) == [clipA.id, clipC.id, clipB.id], "reorder folder preserves hidden item slots")
var changedClip = clipA
changedClip.title = "新标题"; changedClip.speed = 1.25; changedClip.repeats = 4
try library.saveSegment(videoID: videoA, segment: changedClip)
check(library.favorites().first?.segment.repeats == 4 && library.favorites().first?.segment.speed == 1.25, "offline segment update")
check(library.favorites().first?.segment.number == 1, "editing preserves original numbering")
var outside = clipA; outside.end = 201
check((try? library.saveSegment(videoID: videoA, segment: outside)) == nil, "offline edit rejects end beyond known duration")
try library.moveSegment(clipC.id, to: dialogue.id)
check(library.favorites(scope: .collection(dialogue.id)).count == 3, "move into collection")
try library.moveSegment(clipC.id, to: nil)
check(library.favorites(scope: .unfiled).count == 1, "move out of collection")
var removed = library
removed.deleteCollection(dialogue.id)
check(removed.collections.isEmpty && removed.favorites(scope: .unfiled).count == 3, "deleting folder retains all its favorites")
removed.deleteSegment(clipC.id)
check(!removed.segmentOrder.contains(clipC.id) && removed.favorites().count == 2, "deleting favorite prunes order")
let clipD = Segment(number: 1, start: 70, end: 80)
try removed.saveSegment(videoID: videoA, segment: clipD)
check(removed.favorites().last?.segment.number == 3, "deleted number is never reused")
check((try? removed.saveSegment(videoID: videoB, segment: clipA)) == nil, "duplicate segment IDs across videos rejected")

let entries = library.favorites()
check(SegmentQueue(entries: [], mode: .sequential) == nil, "empty queue rejected")
var sequential = SegmentQueue(entries: entries, mode: .sequential)!
check(sequential.current.videoID == videoA && sequential.index == 0 && sequential.count == 3, "queue begins with displayed order")
check(!sequential.shouldAdvance(completedPasses: 3) && sequential.shouldAdvance(completedPasses: 4), "queue waits for independent segment repeat count")
check(sequential.advance()?.id == clipC.id && sequential.advance()?.videoID == videoB, "queue advances across video boundary")
check(sequential.advance() == nil, "sequential queue terminates")
check(sequential.select(0)?.id == clipA.id && sequential.select(-1) == nil && sequential.select(3) == nil, "queue manual jump bounds")
var repeating = SegmentQueue(entries: entries, mode: .repeatAll)!
_ = repeating.advance(); _ = repeating.advance()
check(repeating.advance()?.id == clipA.id && repeating.index == 0, "repeat all wraps")
var shuffled = SegmentQueue(entries: entries, mode: .shuffle)!
var shuffleValid = true
for _ in 0..<30 {
    var visited = [shuffled.current.id]
    for _ in 1..<entries.count { visited.append(shuffled.advance()!.id) }
    if Set(visited) != Set(entries.map(\.id)) { shuffleValid = false }
    let last = shuffled.current.id
    if shuffled.advance()?.id == last { shuffleValid = false }
}
check(shuffleValid, "shuffle visits each item once and avoids immediate boundary repeat")
var singleton = SegmentQueue(entries: [entries[0]], mode: .shuffle)!
check(singleton.advance()?.id == entries[0].id, "one-item shuffle remains valid")
// Combine the existing seek latch with finite queue passes, including repeated stale timestamps.
var finiteLoop = ABLoop()
finiteLoop.start(ABRange(start: 10, end: 20))
var advanceAt = 0
for pass in 1...4 {
    _ = finiteLoop.nextSeek(position: 10.01, playing: true, seeking: false, ended: false)
    _ = finiteLoop.nextSeek(position: 20.1, playing: true, seeking: false, ended: false)
    _ = finiteLoop.nextSeek(position: 20.1, playing: true, seeking: true, ended: false)
    if sequential.shouldAdvance(completedPasses: finiteLoop.completed) { advanceAt = pass; break }
}
check(advanceAt == 4 && finiteLoop.completed == 4, "finite repeats integrate with stale seek protection")

let restoredLocalID = library.rememberVideo(.local(path: "/old/device/Local.mp4"), bookmark: Data([8, 9]))
try library.saveSegment(videoID: restoredLocalID, segment: Segment(number: 1, title: "本地", start: 5, end: 8))
library.lastDirectory = DirectoryLocation(serverID: edited.id, share: "Videos", path: "电影")
library.settings.favoriteSort = .video
library.settings.orientation = .landscape
library.settings.subtitleSize = 27
library.settings.seekInterval = 15
library.updateVideo(videoA) { $0.audioTrackID = 5 }
let librarySnapshot = makeSnapshot(library, passwords: [edited.id: #"test-secret-密码!\""#])
let backupData = try ConfigBackup.encode(librarySnapshot, scope: .full)
let backupText = String(decoding: backupData, as: UTF8.self)
let fullBackup = try ConfigBackup.decode(backupData)
let recovered = fullBackup.snapshot.config
check(recovered == library.portableCopy(), "full backup roundtrip includes all preferences and order")
check(!backupText.contains("\"bookmark\"") && fullBackup.snapshot.passwords == librarySnapshot.passwords, "full backup excludes device authorization and includes exact passwords")
check(fullBackup.scope == .full && fullBackup.snapshot.modifiedAt == librarySnapshot.modifiedAt, "full backup carries scope and snapshot modification time")
check(recovered.video(movieA)?.subtitles == [styled] && recovered.video(movieA)?.embeddedSubtitleID == 4 && recovered.video(movieA)?.audioTrackID == 5, "backup includes subtitle cues and selected subtitle/audio tracks")
check(fullBackup.restoring(over: ConfigSnapshot()).config.video(.local(path: "/old/device/Local.mp4"))?.bookmark == nil, "restoring on a new device never copies local file access authorization")
check(recovered.favorites().map(\.id) == library.favorites().map(\.id) && recovered.lastDirectory == library.lastDirectory, "backup retains cross-video associations and navigation")
var relinked = recovered
try relinked.relinkLocal(videoID: restoredLocalID, reference: .local(path: "/new/device/Local.mp4"), bookmark: Data([7]))
check(relinked.videos.first(where: { $0.id == restoredLocalID })?.bookmark == Data([7]) && relinked.favorites().last?.name == "Local - 本地", "local relink retains segment record")
check((try? relinked.relinkLocal(videoID: videoA, reference: .local(path: "/a.mp4"), bookmark: Data())) == nil, "relink cannot replace remote identity")
check((try? ConfigBackup.decode(Data("not json".utf8))) == nil, "malformed backup rejected")
var invalidBackup = recovered
invalidBackup.videos.append(invalidBackup.videos[0])
check((try? ConfigBackup.decode(externalFullBackup(invalidBackup))) == nil, "duplicate video identity rejected on restore")
invalidBackup = recovered; invalidBackup.segmentOrder.append(UUID())
check((try? ConfigBackup.decode(externalFullBackup(invalidBackup))) == nil, "dangling order ID rejected on restore")
invalidBackup = recovered; invalidBackup.collections = []
check((try? ConfigBackup.decode(externalFullBackup(invalidBackup))) == nil, "dangling collection rejected on restore")
invalidBackup = recovered; invalidBackup.servers = []
check((try? ConfigBackup.decode(externalFullBackup(invalidBackup))) == nil, "missing server rejected on restore")
invalidBackup = recovered; invalidBackup.settings.playbackSpeed = 9
check((try? ConfigBackup.decode(externalFullBackup(invalidBackup))) == nil, "invalid playback preference rejected on restore")
func testBackupDisk() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let disk = ConfigDisk(directory: directory)
    var current = makeSnapshot(library, passwords: [edited.id: "old-secret"])
    let unrelated = SMBServer(name: "Unrelated", host: "other.local")
    current.config.upsert(unrelated)
    current.passwords[unrelated.id] = "obsolete"
    try disk.save(current)
    let restored = fullBackup.restoring(over: current)
    try disk.save(restored)
    check(try! disk.load() == restored && restored.config == library, "full restore persists one snapshot and retains matching local bookmark")
    check(restored.passwords == librarySnapshot.passwords && restored.passwords[unrelated.id] == nil, "full restore replaces credentials including removing orphan passwords")
    let original = try disk.load()
    do { try disk.save(ConfigBackup.decode(Data("bad".utf8)).snapshot) } catch { }
    check(try! disk.load() == original, "invalid backup cannot overwrite existing data")
}
try testBackupDisk()

let connectionsData = try ConfigBackup.encode(librarySnapshot, scope: .connections)
let connectionsBackup = try ConfigBackup.decode(connectionsData)
let connectionsJSON = try JSONSerialization.jsonObject(with: connectionsData) as! [String: Any]
check(connectionsBackup.scope == .connections && connectionsBackup.snapshot.config.servers == library.servers, "connection backup retains all server UUIDs and fields")
check(connectionsJSON["config"] == nil && connectionsBackup.snapshot.config.videos.isEmpty && connectionsBackup.snapshot.config.collections.isEmpty, "connection backup excludes the library entirely")
check(connectionsBackup.snapshot.passwords == librarySnapshot.passwords && connectionsBackup.snapshot.modifiedAt == librarySnapshot.modifiedAt, "connection backup contains exact passwords and modification time")

// Cloud policy is intentionally separate from the iOS-only transport and UI.
func testCloudBackupPolicy() throws {
    let empty = ConfigSnapshot()
    let original = librarySnapshot
    func decide(_ local: ConfigSnapshot, readable: Bool = true, full: ConfigBackup? = nil,
                connections: ConfigBackup? = nil, protect: Bool = false) -> CloudBackupPolicy.Decision {
        CloudBackupPolicy.decide(local: local, readable: readable, full: full, connections: connections, protectNewInstall: protect)
    }
    func backup(_ snapshot: ConfigSnapshot, _ scope: ConfigBackup.Scope) throws -> ConfigBackup {
        try ConfigBackup.decode(ConfigBackup.encode(snapshot, scope: scope))
    }
    check(CloudBackupPolicy.isPristine(empty), "untouched installation is pristine")
    check(!CloudBackupPolicy.isPristine(original), "saved configuration is not pristine")
    check(decide(empty) == .idle, "never upload initial empty configuration")
    check(decide(original) == .upload, "existing local data creates first cloud backup")
    check(decide(empty, full: fullBackup, connections: connectionsBackup, protect: true) == .restore, "fresh installation restores full cloud backup")
    check(decide(empty, connections: connectionsBackup, protect: true) == .restore, "fresh installation restores independent connection backup")
    check(decide(empty, readable: false, full: fullBackup) == .review, "unreadable local data is never silently overwritten")
    check(decide(original, full: fullBackup, connections: connectionsBackup) == .idle, "identical cloud payload ignores local-only bookmarks and timestamps")
    check(decide(original, full: fullBackup) == .upload, "missing connection backup is repaired")
    check(decide(original, connections: connectionsBackup) == .upload, "missing full backup is created")
    var newer = original
    newer.config.settings.seekInterval = 42
    newer.modifiedAt = original.modifiedAt!.addingTimeInterval(30)
    let newerBackup = try backup(newer, .full)
    check(decide(newer, full: fullBackup, connections: connectionsBackup) == .upload, "newer established local data is backed up automatically")
    check(decide(newer, full: fullBackup, connections: connectionsBackup, protect: true) == .review, "edits made before first discovery cannot overwrite older cloud data automatically")
    check(decide(original, full: newerBackup, connections: connectionsBackup) == .review, "older local data cannot overwrite newer cloud data")
    var sameDate = newer
    sameDate.modifiedAt = original.modifiedAt
    check(decide(sameDate, full: fullBackup, connections: connectionsBackup) == .review, "equal timestamp and different payload require review")
    var changedConnection = original
    changedConnection.passwords[edited.id] = "new-connection-password"
    changedConnection.modifiedAt = newer.modifiedAt
    let newerConnection = try backup(changedConnection, .connections)
    check(decide(empty, full: fullBackup, connections: newerConnection) == .review, "conflicting newer connection file blocks automatic full restore")
    check(decide(changedConnection, full: fullBackup, connections: newerConnection) == .review, "inconsistent remote pair requires confirmation before writing")
    let updatedFull = try backup(changedConnection, .full)
    check(decide(changedConnection, full: updatedFull, connections: connectionsBackup) == .upload, "interrupted two-file upload repairs older connection backup")
    var deleted = empty
    deleted.modifiedAt = newer.modifiedAt
    check(decide(deleted, full: fullBackup, connections: connectionsBackup) == .upload, "intentional deletion is distinct from uninitialized configuration")
    check(decide(deleted, full: fullBackup, connections: connectionsBackup, protect: true) == .review, "uninitialized device cannot replace cloud with edited empty data")
    check(CloudBackupPolicy.matches(newer, connectionsBackup), "ordinary playback and setting changes do not rewrite connection backup")
    check(!CloudBackupPolicy.matches(changedConnection, connectionsBackup), "password change triggers connection backup")
}
try testCloudBackupPolicy()

func testConnectionMerge() throws {
    let other = SMBServer(name: "Other", host: "other.local", username: "someone")
    var target = makeSnapshot(library, passwords: [edited.id: "old"])
    target.config.upsert(other)
    target.passwords[other.id] = "other-pass"
    var changed = edited
    changed.host = "new-host.local"
    let new = SMBServer(name: "Guest", host: "guest.local")
    let source = makeSnapshot(AppConfig(servers: [changed, new]), passwords: [changed.id: "new-pass", new.id: ""])
    let incoming = try ConfigBackup.decode(ConfigBackup.encode(source, scope: .connections))
    let merged = incoming.restoring(over: target)
    var expectedConfig = target.config
    expectedConfig.upsert(changed); expectedConfig.upsert(new)
    check(merged.config == expectedConfig, "connection import updates by UUID without replacing other business data")
    check(merged.passwords[changed.id] == "new-pass" && merged.passwords[other.id] == "other-pass" && merged.passwords[new.id] == "", "connection import adds and updates credentials including guest empty password")
    check(merged.config.video(movieA)?.id == videoA && merged.config.favorites() == target.config.favorites(), "connection import preserves video associations and favorites")
    check(merged.config.lastDirectory == target.config.lastDirectory && merged.config.settings == target.config.settings, "connection import preserves navigation and settings")
}
try testConnectionMerge()

func testBadBackupDocuments() throws {
    func rejected(_ object: [String: Any]) -> Bool {
        (try? ConfigBackup.decode(JSONSerialization.data(withJSONObject: object))) == nil
    }
    var bad = connectionsJSON
    bad["passwords"] = [String: String]()
    check(rejected(bad), "missing password entry rejected")
    bad = connectionsJSON; bad["passwords"] = [edited.id.uuidString: "p", UUID().uuidString: "orphan"]
    check(rejected(bad), "orphan password entry rejected")
    bad = connectionsJSON; bad["passwords"] = ["not-a-uuid": "p"]
    check(rejected(bad), "invalid password identity rejected")
    bad = connectionsJSON; bad["passwords"] = [edited.id.uuidString: "p", edited.id.uuidString.lowercased(): "p2"]
    check(rejected(bad), "duplicate credential UUID spelling rejected")
    bad = connectionsJSON; bad["scope"] = "full"
    check(rejected(bad), "wrong scope rejected")
    bad = connectionsJSON; bad["servers"] = (connectionsJSON["servers"] as! [[String: Any]]) + (connectionsJSON["servers"] as! [[String: Any]])
    check(rejected(bad), "duplicate server UUID rejected")
    bad = connectionsJSON; var servers = bad["servers"] as! [[String: Any]]; servers[0]["host"] = ""; bad["servers"] = servers
    check(rejected(bad), "invalid SMB server rejected")
    bad = connectionsJSON; bad["config"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(library))
    check(rejected(bad), "ambiguous mixed backup payload rejected")
    check((try? ConfigBackup.decode(JSONEncoder().encode(library))) == nil, "unsupported old manual backup is rejected")
}
try testBadBackupDocuments()

@MainActor func testStore() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let disk = ConfigDisk(directory: directory)
    let store = ConfigStore(directory: directory)
    check(store.isReadable && store.snapshot.modifiedAt == nil, "new store is empty and ready for restore")
    try store.restoreBackup(fullBackup, preserveCloudDate: true)
    check(store.snapshot.modifiedAt == fullBackup.snapshot.modifiedAt, "automatic cloud restore preserves the original data timestamp")
    let revision = store.restoreRevision
    check(store.config == recovered && store.password(for: edited.id) == librarySnapshot.passwords[edited.id], "full store restore updates observable config and password")
    let restored = try disk.load()
    check(restored == store.snapshot && restored.modifiedAt != nil, "confirmed restore immediately commits full snapshot")
    store.update { $0.settings.seekInterval = 30 }
    try store.saveServer(edited, password: "changed-only")
    check(store.password(for: edited.id) == "changed-only" && store.config.settings.seekInterval == 30, "password-only edit preserves queued preferences")
    check(try! disk.load() == store.snapshot, "server write is barrier after prior settings update")
    let unchanged = store.snapshot
    try store.saveServer(edited, password: "changed-only")
    check(store.snapshot == unchanged, "no-op edit does not create another checkpoint")
    let beforeMerge = store.config
    try store.restoreBackup(connectionsBackup)
    check(store.config == beforeMerge && store.password(for: edited.id) == librarySnapshot.passwords[edited.id] && store.restoreRevision != revision, "connection restore changes credentials and publishes revision without replacing library")
    let exported = try ConfigBackup.decode(store.exportBackup(scope: .full))
    check(exported.snapshot.config == store.config.portableCopy() && exported.snapshot.passwords == store.snapshot.passwords, "export reads latest in-memory snapshot")
    try store.removeServer(edited.id)
    check(store.config.servers.isEmpty && store.snapshot.passwords.isEmpty && !store.config.videos.contains { $0.reference.serverID == edited.id }, "server removal removes matching credentials and associated remote records")
    check(try! disk.load() == store.snapshot, "server removal is one atomic transaction")
    store.update { $0.settings.seekInterval = 60 }
    try store.restoreBackup(fullBackup)
    store.flush()
    check(try! disk.load() == store.snapshot && store.config.settings.seekInterval == library.settings.seekInterval, "restore barrier defeats queued stale settings")
    try Data("broken".utf8).write(to: directory.appendingPathComponent("state.json"))
    let broken = ConfigStore(directory: directory)
    check(!broken.isReadable && (try? broken.exportBackup(scope: .full)) == nil, "unreadable data cannot export a blank replacement")
    check((try? broken.restoreBackup(connectionsBackup)) == nil, "connection restore cannot erase unreadable library")
    try broken.restoreBackup(fullBackup)
    check(broken.isReadable && broken.config == recovered && broken.snapshot.passwords == fullBackup.snapshot.passwords, "full backup repairs unreadable storage")
}
try MainActor.assumeIsolated { try testStore() }

@MainActor func testFailedCommit() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = ConfigStore(directory: directory)
    try store.saveServer(edited, password: "original")
    let before = store.snapshot
    try FileManager.default.removeItem(at: directory)
    try Data("not a directory".utf8).write(to: directory)
    check((try? store.saveServer(edited, password: "new")) == nil && store.snapshot == before, "failed atomic server save cannot change the live password")
    check((try? store.restoreBackup(fullBackup)) == nil && store.snapshot == before, "failed restore cannot replace live configuration or credentials")
}
try MainActor.assumeIsolated { try testFailedCommit() }
// Gallery order, file recognition, and portable image preferences.
let photo2 = MediaItem(reference: .smb(serverID: server.id, share: "Videos", path: "Photo2.gif"), kind: .image, size: 10)
let photo3 = MediaItem(reference: .smb(serverID: server.id, share: "Videos", path: "Photo3.heic"), kind: .image, size: 20)
let imageGallery = ImageGallery(items: [folder, photo3, first, photo, photo2, photo], startingAt: photo.reference)!
check(imageGallery.items == [photo3, photo, photo2] && imageGallery.initialIndex == 1, "image gallery follows filtered directory order and deduplicates")
check(imageGallery.adjacent(to: 1) == [0, 2] && imageGallery.adjacent(to: 0) == [1] && imageGallery.adjacent(to: 2) == [1], "adjacent image prefetch stays within gallery")
check(imageGallery.adjacent(to: -1).isEmpty && imageGallery.strip(around: 3).isEmpty, "invalid gallery index rejected")
check(ImageGallery(items: [first, folder], startingAt: first.reference) == nil, "non-image cannot open gallery")
check(Array(imageGallery.strip(around: 0)) == [0, 1, 2], "thumbnail strip for small gallery")
let manyImages = (0..<12).map { MediaItem(reference: .smb(serverID: server.id, share: "Videos", path: "Photo\($0).jpg"), kind: .image) }
let largeGallery = ImageGallery(items: manyImages, startingAt: manyImages[6].reference)!
check(Array(largeGallery.strip(around: 6)) == [4,5,6,7,8] && Array(largeGallery.strip(around: 11)) == [7,8,9,10,11], "thumbnail strip centers and clamps")
check(Array(largeGallery.strip(around: 0)) == [0,1,2,3,4] && largeGallery.strip(around: 6, count: 0).isEmpty, "thumbnail strip start boundary")
let localPhoto = MediaItem(reference: .local(path: "/tmp/Photo.png"), kind: .image)
check(ImageGallery(items: [localPhoto], startingAt: localPhoto.reference, localURL: URL(fileURLWithPath: "/tmp/Photo.png"))?.localURL?.path == "/tmp/Photo.png", "local image retains source URL")
check(["jpg", "jpeg", "png", "webp", "heic", "heif", "bmp", "gif", "tif", "tiff"].allSatisfy { MediaKind.classify("photo." + $0.uppercased()) == .image }, "common image extensions recognized")
let thumbnailKey = ImageCacheKey(item: photo, rendition: .thumbnail)
check(thumbnailKey == ImageCacheKey(item: photo, rendition: .thumbnail) && thumbnailKey != ImageCacheKey(item: photo, rendition: .display), "thumbnail and display cache keys separated")
var changedPhoto = photo; changedPhoto.modified = Date(timeIntervalSince1970: 5)
check(thumbnailKey != ImageCacheKey(item: changedPhoto, rendition: .thumbnail), "changed image metadata invalidates cache key")
changedPhoto = photo; changedPhoto.size = 99
check(thumbnailKey != ImageCacheKey(item: changedPhoto, rendition: .thumbnail), "changed file size invalidates cache key")
let gif = GIFTimeline(delays: [0.1, 0.3, 0.2])
check(abs(gif.duration - 0.6) < 0.000001 && gif.frames.map(\.index) == [0, 1, 2] && gif.frames.map(\.slots) == [5, 15, 10], "GIF preserves variable frame durations")
let invalidGIF = GIFTimeline(delays: [0, .nan, -1, 0.01, 0.2])
check(abs(invalidGIF.duration - 0.6) < 0.000001 && invalidGIF.frames.allSatisfy { $0.slots > 0 }, "GIF invalid delays use reasonable default")
let longGIF = GIFTimeline(delays: Array(repeating: 0.08, count: 1000))
check(longGIF.frames.count == 120 && abs(longGIF.duration - 80) < 0.0001 && longGIF.frames.first?.index == 0, "long GIF grouped to bounded frame budget")
check(longGIF.frames.reduce(0) { $0 + $1.slots } <= 720 && GIFTimeline(delays: []).frames.isEmpty, "animation slot budget and empty source")
var imageConfig = recovered
imageConfig.settings.browserLayout = .grid
imageConfig.settings.imageOrientation = .automatic
let restoredImages = try fullRoundTrip(imageConfig)
check(restoredImages.settings.browserLayout == .grid && restoredImages.settings.imageOrientation == .automatic && restoredImages == imageConfig, "portable backup retains image and grid preferences")
check(Preferences().browserLayout == .list && Preferences().imageOrientation == .portrait && Preferences().orientation == .portrait, "portrait and list defaults")
// Native playback reconciliation: a buffering event must not override an advancing clock.
var clock = PlaybackClock()
clock.reset(at: 100)
check(clock.observe(raw: .buffering, nativePlaying: false, hasVideo: false, wantsPlayback: true, time: 0, seeking: false, rate: 1, now: 100) == .opening, "opening before media actually starts")
check(clock.observe(raw: .buffering, nativePlaying: false, hasVideo: true, wantsPlayback: true, time: 0.3, seeking: false, rate: 1, now: 100.3) == .playing && clock.started, "clock motion overrides stale native buffering event")
check(clock.observe(raw: .buffering, nativePlaying: false, hasVideo: true, wantsPlayback: true, time: 0.3, seeking: false, rate: 1, now: 100.8) == .playing, "short native clock gap does not show spinner")
check(clock.observe(raw: .playing, nativePlaying: true, hasVideo: true, wantsPlayback: true, time: 0.3, seeking: false, rate: 1, now: 102) == .buffering, "stalled native clock triggers buffering even with playing event")
check(clock.observe(raw: .buffering, nativePlaying: true, hasVideo: true, wantsPlayback: false, time: 0.4, seeking: false, rate: 1, now: 102.1) == .paused, "pause intent overrides stale native playback state")
clock.commanded(at: 103)
check(clock.observe(raw: .buffering, nativePlaying: false, hasVideo: true, wantsPlayback: true, time: 0.4, seeking: false, rate: 1, now: 103) == .buffering, "resume waits for native activity")
for i in 1...12 {
    _ = clock.observe(raw: .buffering, nativePlaying: false, hasVideo: true, wantsPlayback: true, time: 0.4 + Double(i) * 0.25, seeking: false, rate: 1, now: 103 + Double(i) * 0.25)
}
check(clock.playedSeconds > 2 && clock.playedSeconds < 3, "actual playback accumulates confirmed watching time")
let watchedTime = clock.playedSeconds
clock.commanded(at: 107)
_ = clock.observe(raw: .buffering, nativePlaying: true, hasVideo: true, wantsPlayback: true, time: 3.4, seeking: true, rate: 1, now: 107)
_ = clock.observe(raw: .playing, nativePlaying: true, hasVideo: true, wantsPlayback: true, time: 800, seeking: true, rate: 1, now: 107.1)
check(clock.playedSeconds == watchedTime, "seek does not count as watched media")
clock.commanded(at: 107.2)
_ = clock.observe(raw: .playing, nativePlaying: true, hasVideo: true, wantsPlayback: true, time: 800, seeking: false, rate: 1, now: 107.2)
_ = clock.observe(raw: .playing, nativePlaying: true, hasVideo: true, wantsPlayback: true, time: 800.5, seeking: false, rate: 1, now: 107.7)
_ = clock.observe(raw: .playing, nativePlaying: true, hasVideo: true, wantsPlayback: true, time: 801, seeking: false, rate: 1, now: 108.2)
check(abs(clock.playedSeconds - watchedTime - 0.5) < 0.00001, "watch clock resumes after seeking without counting jump")
check(clock.observe(raw: .ended, nativePlaying: false, hasVideo: false, wantsPlayback: true, time: 801, seeking: false, rate: 1, now: 108.4) == .ended, "native completion overrides recent motion")
check(clock.observe(raw: .failed, nativePlaying: false, hasVideo: false, wantsPlayback: false, time: nil, seeking: false, rate: 1, now: 108.5) == .failed, "native error overrides pause intent")
clock.reset(at: 200)
check(!clock.started && clock.playedSeconds == 0, "new video resets playback observation")
_ = clock.observe(raw: .buffering, nativePlaying: false, hasVideo: true, wantsPlayback: true, time: 0, seeking: true, rate: 1, now: 200)
_ = clock.observe(raw: .buffering, nativePlaying: false, hasVideo: true, wantsPlayback: true, time: 1, seeking: true, rate: 1, now: 201)
check(clock.started && clock.playedSeconds == 0, "pending resume can become ready without counting viewing")
// Watching history and directory groups. Records from unrelated folders cannot be pinned.
var watchConfig = AppConfig()
watchConfig.upsert(server)
let watchedID = watchConfig.rememberVideo(first.reference)
check(watchConfig.video(first.reference)?.lastPlayed == nil && watchConfig.video(first.reference)?.isWatched == false, "opening or remembering a file is not a viewing event")
watchConfig.updateVideo(watchedID) { $0.duration = 100; $0.position = 35; $0.markWatched(at: Date(timeIntervalSince1970: 10)) }
check(watchConfig.video(first.reference)?.watchDescription == "已播放 35%", "watched record shows accurate progress")
let olderID = watchConfig.rememberVideo(second.reference)
watchConfig.updateVideo(olderID) { $0.markWatched(at: Date(timeIntervalSince1970: 5)) }
let manual = MediaItem(reference: .smb(serverID: server.id, share: "Videos", path: "Manual.mp4"), kind: .video)
let manualID = watchConfig.rememberVideo(manual.reference)
watchConfig.updateVideo(manualID) { $0.markCompleted(at: Date(timeIntervalSince1970: 1000), recordPlayback: false) }
check(watchConfig.video(manual.reference)?.isCompleted == true && watchConfig.video(manual.reference)?.lastPlayed == nil, "manual completed marking is not a real last-played event")
let unseen = MediaItem(reference: .smb(serverID: server.id, share: "Videos", path: "Unseen.mkv"), kind: .video)
let otherDir = MediaItem(reference: ref2, kind: .video)
let outsideID = watchConfig.rememberVideo(otherDir.reference)
watchConfig.updateVideo(outsideID) { $0.markWatched(at: Date(timeIntervalSince1970: 2000)) }
let directory = [folder, first, second, manual, unseen, photo]
let watchRecords = Dictionary(uniqueKeysWithValues: watchConfig.videos.map { ($0.reference, $0) })
let latestWatch = WatchPresentation.latest(in: directory, records: watchRecords)
check(latestWatch == first.reference, "latest watch is scoped to directory, not manually marked or other folders")
check(WatchPresentation.filtered(directory, records: watchRecords, filter: .all) == directory, "watch state does not change file order")
check(WatchPresentation.filtered(Array(directory.reversed()), records: watchRecords, filter: .all) == Array(directory.reversed()), "watch appearance preserves descending sort")
check(WatchPresentation.appearance(for: first.reference, record: watchRecords[first.reference], latest: latestWatch) == .lastWatched, "latest video has distinct appearance")
check(WatchPresentation.appearance(for: second.reference, record: watchRecords[second.reference], latest: latestWatch) == .watched, "hidden latest does not relabel another video")
check(WatchPresentation.appearance(for: manual.reference, record: watchRecords[manual.reference], latest: latestWatch) == .completed, "completed has distinct appearance")
check(WatchPresentation.appearance(for: unseen.reference, record: nil, latest: latestWatch) == .unwatched, "unwatched has distinct appearance")
let unread = WatchPresentation.filtered(directory, records: watchRecords, filter: .unwatched)
check(unread == [folder, unseen, photo], "unwatched filter retains nonvideo items in order")
let viewed = WatchPresentation.filtered(directory, records: watchRecords, filter: .watched)
check(viewed == [folder, first, second, manual, photo], "watched filter retains completed and latest in original order")
watchConfig.updateVideo(watchedID) { $0.markCompleted(at: Date(timeIntervalSince1970: 30)) }
check(watchConfig.video(first.reference)?.progress == 1 && watchConfig.video(first.reference)?.position == 0, "natural completion retains completed status and resets resume")
watchConfig.updateVideo(watchedID) { $0.markUnwatched() }
check(watchConfig.video(first.reference)?.isWatched == false && watchConfig.video(first.reference)?.completedAt == nil && watchConfig.video(first.reference)?.lastPlayed == nil, "mark unread clears playback history")
// Cover generation target and cache identity, plus portable JSON state.
check(VideoCoverKey.automaticTime(duration: 60) == 6 && VideoCoverKey.automaticTime(duration: 6600) == 300, "automatic cover targets 10 percent with five-minute cap")
check(VideoCoverKey.automaticTime(duration: 0) == 0 && VideoCoverKey.automaticTime(duration: .nan) == 0, "invalid duration rejected for cover target")
let autoCover = VideoCoverKey(item: first, record: nil)
var replacement = first; replacement.size = 999
check(autoCover != VideoCoverKey(item: replacement, record: nil), "video replacement size invalidates cover")
replacement = first; replacement.modified = Date(timeIntervalSince1970: 4)
check(autoCover != VideoCoverKey(item: replacement, record: nil), "video modification time invalidates cover")
watchConfig.updateVideo(watchedID) { $0.updateMetadata(first); $0.setCover(at: 24); $0.markWatched(at: Date(timeIntervalSince1970: 40)) }
let customized = watchConfig.video(first.reference)!
let customKey = VideoCoverKey(item: first, record: customized)
check(customKey != autoCover && customKey.time == 24, "chosen cover changes cache identity")
check(customKey == VideoCoverKey(item: customized.mediaItem, record: customized), "browser and player generate same cover key")
var regenerated = customized; regenerated.setCover(at: nil)
check(VideoCoverKey(item: first, record: regenerated) != autoCover, "manual regeneration invalidates prior automatic cache")
watchConfig.settings.watchFilter = .watched
let restoredWatch = try fullRoundTrip(watchConfig)
check(restoredWatch == watchConfig && restoredWatch.settings.videoWatchFilter == .watched, "complete JSON roundtrip preserves watch state cover time and filter")
check(restoredWatch.video(first.reference)?.coverTime == 24 && restoredWatch.video(manual.reference)?.isCompleted == true, "portable backup retains chosen cover and completed history")
var malformedCover = watchConfig
malformedCover.updateVideo(watchedID) { $0.coverTime = -2 }
check((try? ConfigBackup.decode(externalFullBackup(malformedCover))) == nil, "invalid custom cover time rejected by backup validation")
// Interaction and network preferences are portable; old optional values use defaults.
check(Preferences().hideDelay == 5 && Preferences().hapticsEnabled, "five-second auto-hide and haptics defaults")
check(Preferences().cacheSeconds == 5 && Preferences().networkSpeedEnabled && Preferences().bufferStatusEnabled, "network defaults")
var newPrefs = watchConfig
newPrefs.settings.controlHideSeconds = 8
newPrefs.settings.hapticFeedback = false
newPrefs.settings.networkCacheSeconds = 15
newPrefs.settings.showNetworkSpeed = false
newPrefs.settings.showBufferStatus = false
let prefsBack = try fullRoundTrip(newPrefs)
check(prefsBack == newPrefs && prefsBack.settings.hideDelay == 8 && !prefsBack.settings.hapticsEnabled && prefsBack.settings.cacheSeconds == 15 && !prefsBack.settings.networkSpeedEnabled && !prefsBack.settings.bufferStatusEnabled, "all interaction and cache settings round-trip")
var invalidPrefs = newPrefs
invalidPrefs.settings.networkCacheSeconds = 999
check((try? ConfigBackup.decode(externalFullBackup(invalidPrefs))) == nil, "invalid cache duration rejected")
invalidPrefs = newPrefs; invalidPrefs.settings.controlHideSeconds = 0
check((try? ConfigBackup.decode(externalFullBackup(invalidPrefs))) == nil, "invalid auto-hide duration rejected")
var meter = NetworkReadMeter()
check(meter.observe(bytes: 10, at: 1) == nil, "first input count establishes baseline")
check(meter.observe(bytes: 2_000_010, at: 2) == 2_000_000, "measured network bytes per second")
check(meter.observe(bytes: 2_000_010, at: 3) == 0, "zero read rate is legitimate when cache is full")
check(meter.observe(bytes: 1, at: 4) == nil, "reset or wrap never generates bogus huge transfer rate")
check(meter.observe(bytes: 2_001, at: 6) == 1000, "network rate follows new baseline")
// Serial writer must not let a slow older checkpoint overwrite newer data or a restore.
let writerDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
do {
    defer { try? FileManager.default.removeItem(at: writerDir) }
    let disk = ConfigDisk(directory: writerDir)
    let writer = ConfigWriter(disk: disk)
    writer.submit(makeSnapshot(watchConfig, passwords: [server.id: "old"])) { _ in }
    writer.submit(makeSnapshot(newPrefs, passwords: [server.id: "new"])) { _ in }
    writer.flush()
    check(try! disk.load() == makeSnapshot(newPrefs, passwords: [server.id: "new"]), "ordered background writes persist latest snapshot")
    writer.submit(makeSnapshot(newPrefs, passwords: [server.id: "new"])) { _ in }
    try writer.restore(makeSnapshot(watchConfig, passwords: [server.id: "restored"]))
    check(try! disk.load() == makeSnapshot(watchConfig, passwords: [server.id: "restored"]), "restore barrier prevents stale writes replacing restored data")
}
// Audio switching is asynchronous: a setter is not proof of selection.
var selection = AudioTrackSelection()
selection.begin(1, userInitiated: true)
check(selection.command(available: [2], at: 0) == nil && selection.result == nil, "audio waits for discovery")
let firstAudio = selection.command(available: [1, 2], at: 1)!
check(selection.command(available: [1, 2], at: 1.1) == nil, "audio dispatches once")
selection.observe(current: 1, at: 1.2)
check(selection.result == nil, "audio cannot confirm before setter executes")
selection.didExecute(firstAudio, current: 2, at: 2)
check(selection.pending?.id == 1 && selection.result == nil, "audio waits for native selection")
selection.observe(current: 1, at: 3)
check(selection.result?.confirmed == true && selection.pending == nil, "audio confirms actual selected ID")
selection.begin(2, userInitiated: true)
let secondAudio = selection.command(available: [1, 2], at: 4)!
selection.begin(1, userInitiated: true)
let thirdAudio = selection.command(available: [1, 2], at: 4.1)!
selection.didExecute(secondAudio, current: 2, at: 4.2)
check(selection.pending == thirdAudio && selection.result == nil, "superseded audio callback cannot change latest selection")
selection.didExecute(thirdAudio, current: 2, at: 5)
selection.observe(current: 2, at: 9.99)
check(selection.result == nil, "audio confirmation allows native delay")
selection.observe(current: 2, at: 10)
check(selection.result?.confirmed == false && selection.pending == nil, "audio timeout does not claim success")
selection.begin(9, userInitiated: false)
check(selection.command(available: [], at: 20) == nil && selection.result == nil, "saved audio waits for tracks")
check(selection.command(available: [1, 2], at: 25) == nil && selection.result?.confirmed == false && selection.result?.request.userInitiated == false, "missing saved audio ends discovery")
selection.begin(2, userInitiated: true)
let fourthAudio = selection.command(available: [1, 2], at: 30)!
selection.didExecute(fourthAudio, current: 2, at: 30.1)
check(selection.result?.confirmed == true && selection.result?.request.id == 2, "audio already selected confirms immediately")
// Global subtitle placement, measured dual-track spacing and portable persistence.
check(Preferences().subtitlePosition == 0.86 && SubtitleStyle().verticalPosition == nil, "global subtitle default is 86 percent and new tracks follow it")
check(SubtitlePlacement.normalized(.nan) == 0.86 && SubtitlePlacement.normalized(-1) == 0.06 && SubtitlePlacement.normalized(2) == 0.94, "subtitle position clamps and handles nonfinite input")
check(SubtitlePlacement.percent(0.86) == 86 && SubtitlePlacement.percent(0.735) == 74, "native option uses rounded whole percent")
let single = SubtitlePlacement.centers(height: 300, heights: [28], overrides: [nil], global: 0.86, embedded: false)
check(single.count == 1 && abs(single[0] - 258) < 0.001, "single subtitle anchored at global center")
let pair = SubtitlePlacement.centers(height: 300, heights: [48, 36], overrides: [nil, nil], global: 0.86, embedded: false)
check(pair.count == 2 && abs(pair[1] - 258) < 0.001 && pair[0] + 24 + SubtitlePlacement.gap <= pair[1] - 18, "dual subtitles use actual heights and do not overlap")
let nearTop = SubtitlePlacement.centers(height: 150, heights: [40, 60], overrides: [nil, nil], global: 0.06, embedded: false)
check(nearTop[0] - 20 >= 0 && nearTop[1] + 30 <= 150 && nearTop[0] + 20 + SubtitlePlacement.gap <= nearTop[1] - 30, "dual subtitles clamp group near upper edge")
let nearBottom = SubtitlePlacement.centers(height: 150, heights: [40, 60], overrides: [nil, nil], global: 0.94, embedded: false)
check(nearBottom[1] + 30 <= 150 && nearBottom[0] - 20 >= 0, "dual subtitles clamp group near bottom edge")
let manualCenter = SubtitlePlacement.centers(height: 300, heights: [28], overrides: [0.4], global: 0.86, embedded: false)
check(manualCenter == [120], "individual subtitle position overrides global")
let companion = SubtitlePlacement.centers(height: 300, heights: [28], overrides: [nil], global: 0.86, embedded: true)
check(companion.count == 1 && companion[0] < single[0], "external companion leaves room above embedded subtitle")
var globalConfig = nextConfig
globalConfig.updateVideo(differentID) { $0.subtitles = [styled] }
globalConfig.segmentOrder = globalConfig.favorites().map(\.id)
let previous = globalConfig
globalConfig.applySubtitlePosition(0.73)
check(globalConfig.settings.subtitlePosition == 0.73 && globalConfig.videos.flatMap(\.subtitles).allSatisfy { $0.style.verticalPosition == nil }, "global apply clears vertical overrides in every record")
var expected = previous
expected.settings.subtitleVerticalPosition = 0.73
for i in expected.videos.indices {
    for j in expected.videos[i].subtitles.indices { expected.videos[i].subtitles[j].style.verticalPosition = nil }
}
check(globalConfig == expected, "global apply leaves all other styles and business data intact")
check(try! fullRoundTrip(globalConfig) == globalConfig.portableCopy(), "full portable and iCloud backup preserves global subtitle position")
var sameValue = globalConfig
sameValue.updateVideo(id) { $0.subtitles[0].style.verticalPosition = 0.5 }
sameValue.applySubtitlePosition(0.73)
check(sameValue == globalConfig, "applying unchanged global value still resets manual override")
var invalidPosition = globalConfig
invalidPosition.settings.subtitleVerticalPosition = 0.99
check((try? ConfigBackup.decode(externalFullBackup(invalidPosition))) == nil, "out-of-range global position backup rejected")
let oldPrefs = try JSONEncoder().encode(Preferences())
let decodedPrefs = try JSONDecoder().decode(Preferences.self, from: oldPrefs)
check(decodedPrefs.subtitlePosition == 0.86, "missing global position in saved data uses 86 percent")
print("All core tests passed.")
