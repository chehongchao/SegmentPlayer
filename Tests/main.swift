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
let segment = Segment(name: "经典片段", start: 10, end: 20, repeats: 0, speed: 0.75)
check(segment.isValid, "valid saved segment")
check(!Segment(name: "invalid", start: 20, end: 10).isValid, "invalid segment rejected")
check(!Segment(name: "invalid", start: 0, end: 10, repeats: -1).isValid, "negative repeats rejected")
let backup = SegmentBackup(video: "movie.mp4", segments: [segment])
let data = try JSONEncoder().encode(backup)
let decoded = try JSONDecoder().decode(SegmentBackup.self, from: data)
check(decoded.segments == [segment] && decoded.video == "movie.mp4", "segment JSON roundtrip")
let record = VideoRecord(name: "movie.mp4", fingerprint: "movie.mp4|1234", segments: [segment], subtitles: [v])
let library = LibraryData(videos: [record])
let saved = try JSONEncoder().encode(library)
let restored = try JSONDecoder().decode(LibraryData.self, from: saved)
check(restored.videos[0].segments == [segment] && restored.videos[0].subtitles == [v], "persistent library roundtrip")
print("All core tests passed.")
