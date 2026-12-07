import Foundation

func check(_ condition: @autoclosure () -> Bool, _ label: String) {
    if !condition() { fatalError("FAIL: \(label)") }
    print("PASS: \(label)")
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
    check(try! disk.loadConfig() == AppConfig(), "initial empty config")
    try disk.saveConfig(config)
    try disk.saveCredentials([server.id: "sample-test-password"])
    let reopened = ConfigDisk(directory: dir)
    let reloaded = try reopened.loadConfig()
    check(reloaded == config && reloaded.video(ref)?.segments == [segment], "atomic disk config reload")
    let credentials = try reopened.loadCredentials()
    check(credentials[server.id] == "sample-test-password", "separate credential reload")
    let text = try String(contentsOf: dir.appendingPathComponent("config.json"), encoding: .utf8)
    check(!text.contains("sample-test-password"), "config excludes passwords")
    var next = reloaded
    next.updateVideo(id) { $0.position = 11 }
    try disk.saveConfig(next)
    let updated = try disk.loadConfig()
    check(updated.video(ref)?.position == 11, "atomic checkpoint replacement")
    try Data("broken".utf8).write(to: dir.appendingPathComponent("config.json"))
    check((try? disk.loadConfig()) == nil, "corrupt config detected")
}
try testDisk()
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
let backupData = try ConfigBackup.encode(library)
let backupText = String(decoding: backupData, as: UTF8.self)
let recovered = try ConfigBackup.decode(backupData)
check(recovered == library.portableCopy(), "full backup roundtrip includes all preferences and order")
check(!backupText.contains("\"bookmark\"") && !backupText.contains("\"password\""), "backup excludes device authorization and passwords")
check(recovered.video(movieA)?.subtitles == [styled] && recovered.video(movieA)?.embeddedSubtitleID == 4, "backup includes subtitle cues and selected track")
check(recovered.favorites().map(\.id) == library.favorites().map(\.id) && recovered.lastDirectory == library.lastDirectory, "backup retains cross-video associations and navigation")
var relinked = recovered
try relinked.relinkLocal(videoID: restoredLocalID, reference: .local(path: "/new/device/Local.mp4"), bookmark: Data([7]))
check(relinked.videos.first(where: { $0.id == restoredLocalID })?.bookmark == Data([7]) && relinked.favorites().last?.name == "Local - 本地", "local relink retains segment record")
check((try? relinked.relinkLocal(videoID: videoA, reference: .local(path: "/a.mp4"), bookmark: Data())) == nil, "relink cannot replace remote identity")
check((try? ConfigBackup.decode(Data("not json".utf8))) == nil, "malformed backup rejected")
var invalidBackup = recovered
invalidBackup.videos.append(invalidBackup.videos[0])
check((try? ConfigBackup.decode(ConfigBackup.encode(invalidBackup))) == nil, "duplicate video identity rejected on restore")
invalidBackup = recovered; invalidBackup.segmentOrder.append(UUID())
check((try? ConfigBackup.decode(ConfigBackup.encode(invalidBackup))) == nil, "dangling order ID rejected on restore")
invalidBackup = recovered; invalidBackup.collections = []
check((try? ConfigBackup.decode(ConfigBackup.encode(invalidBackup))) == nil, "dangling collection rejected on restore")
invalidBackup = recovered; invalidBackup.servers = []
check((try? ConfigBackup.decode(ConfigBackup.encode(invalidBackup))) == nil, "missing server rejected on restore")
invalidBackup = recovered; invalidBackup.settings.playbackSpeed = 9
check((try? ConfigBackup.decode(ConfigBackup.encode(invalidBackup))) == nil, "invalid playback preference rejected on restore")
func testBackupDisk() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let disk = ConfigDisk(directory: directory)
    try disk.saveConfig(AppConfig())
    try disk.saveCredentials([edited.id: "test-secret"])
    let decoded = try ConfigBackup.decode(backupData)
    try disk.saveConfig(decoded)
    check(try! disk.loadConfig() == recovered, "full restore persists as one config replacement")
    check(try! disk.loadCredentials()[edited.id] == "test-secret", "restoring business config leaves device credentials unchanged")
    let original = try disk.loadConfig()
    do { try disk.saveConfig(ConfigBackup.decode(Data("bad".utf8))) } catch { }
    check(try! disk.loadConfig() == original, "invalid backup cannot overwrite existing config")
}
try testBackupDisk()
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
let restoredImages = try ConfigBackup.decode(ConfigBackup.encode(imageConfig))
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
let watchBackup = try ConfigBackup.encode(watchConfig)
let restoredWatch = try ConfigBackup.decode(watchBackup)
check(restoredWatch == watchConfig && restoredWatch.settings.videoWatchFilter == .watched, "complete JSON roundtrip preserves watch state cover time and filter")
check(restoredWatch.video(first.reference)?.coverTime == 24 && restoredWatch.video(manual.reference)?.isCompleted == true, "portable backup retains chosen cover and completed history")
var malformedCover = watchConfig
malformedCover.updateVideo(watchedID) { $0.coverTime = -2 }
check((try? ConfigBackup.decode(ConfigBackup.encode(malformedCover))) == nil, "invalid custom cover time rejected by backup validation")
// Interaction and network preferences are portable; old optional values use defaults.
check(Preferences().hideDelay == 5 && Preferences().hapticsEnabled, "five-second auto-hide and haptics defaults")
check(Preferences().cacheSeconds == 5 && Preferences().networkSpeedEnabled && Preferences().bufferStatusEnabled, "network defaults")
var newPrefs = watchConfig
newPrefs.settings.controlHideSeconds = 8
newPrefs.settings.hapticFeedback = false
newPrefs.settings.networkCacheSeconds = 15
newPrefs.settings.showNetworkSpeed = false
newPrefs.settings.showBufferStatus = false
let prefsBack = try ConfigBackup.decode(ConfigBackup.encode(newPrefs))
check(prefsBack == newPrefs && prefsBack.settings.hideDelay == 8 && !prefsBack.settings.hapticsEnabled && prefsBack.settings.cacheSeconds == 15 && !prefsBack.settings.networkSpeedEnabled && !prefsBack.settings.bufferStatusEnabled, "all interaction and cache settings round-trip")
var invalidPrefs = newPrefs
invalidPrefs.settings.networkCacheSeconds = 999
check((try? ConfigBackup.decode(ConfigBackup.encode(invalidPrefs))) == nil, "invalid cache duration rejected")
invalidPrefs = newPrefs; invalidPrefs.settings.controlHideSeconds = 0
check((try? ConfigBackup.decode(ConfigBackup.encode(invalidPrefs))) == nil, "invalid auto-hide duration rejected")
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
    writer.submit(watchConfig) { _ in }
    writer.submit(newPrefs) { _ in }
    writer.flush()
    check(try! disk.loadConfig() == newPrefs, "ordered background writes persist latest snapshot")
    writer.submit(newPrefs) { _ in }
    try writer.restore(watchConfig)
    check(try! disk.loadConfig() == watchConfig, "restore barrier prevents stale writes replacing restored data")
}
print("All core tests passed.")
