import Foundation
import CoreFoundation

enum SubtitleParser {
    static func parse(data: Data, name: String) throws -> SubtitleTrack {
        // UTF-8, UTF-16 (BOM), GB18030, Big5. Reject empty / unrecognized input.
        var text: String?
        if data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]) {
            text = String(data: data, encoding: .utf16)
        } else {
            text = String(data: data, encoding: .utf8)
            if text == nil || text?.contains("\0") == true {
                for encoding in [String.Encoding.utf16LittleEndian, .utf16BigEndian] {
                    if let candidate = String(data: data, encoding: encoding), candidate.contains("-->") || candidate.contains("Dialogue:") {
                        text = candidate; break
                    }
                }
            }
            if text == nil {
                for encoding in [CFStringEncodings.GB_18030_2000, CFStringEncodings.big5] {
                    let ns = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(encoding.rawValue))
                    if let candidate = String(data: data, encoding: String.Encoding(rawValue: ns)) {
                        text = candidate; break
                    }
                }
            }
        }
        guard let text else { throw AppFailure("无法识别字幕编码，请转换为 UTF-8 后再导入。") }
        let normalized = text.replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let ext = (name as NSString).pathExtension.lowercased()
        let cues = (ext == "ass" || ext == "ssa" || normalized.contains("[Events]")) ? parseASS(normalized) : parseTimed(normalized)
        guard !cues.isEmpty else { throw AppFailure("没有找到有效字幕。支持 SRT、VTT、ASS/SSA（纯文本）。") }
        return SubtitleTrack(name: name, cues: cues.sorted { $0.start < $1.start })
    }

    private static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\{[^}]*\\}", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\N", with: "\n").replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\h", with: " ")
            .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func parseTimed(_ input: String) -> [Cue] {
        let lines = input.components(separatedBy: "\n")
        var result: [Cue] = []
        var i = 0
        while i < lines.count {
            let row = lines[i].components(separatedBy: "-->")
            guard row.count == 2, let start = parseTime(row[0]),
                  let right = row[1].split(whereSeparator: { $0.isWhitespace }).first,
                  let end = parseTime(String(right)), end > start else { i += 1; continue }
            i += 1
            var body: [String] = []
            while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).isEmpty && !lines[i].contains("-->") {
                // Recover malformed SRT where an index precedes the next timestamp without a blank line.
                if i + 1 < lines.count && lines[i+1].contains("-->") && Int(lines[i].trimmingCharacters(in: .whitespaces)) != nil { break }
                body.append(lines[i]); i += 1
            }
            let value = clean(body.joined(separator: "\n"))
            if !value.isEmpty { result.append(Cue(start: start, end: end, text: value)) }
        }
        return result
    }

    private static func parseASS(_ input: String) -> [Cue] {
        var inEvents = false
        var columns = ["layer", "start", "end", "style", "name", "marginl", "marginr", "marginv", "effect", "text"]
        var result: [Cue] = []
        for line in input.components(separatedBy: "\n") {
            let row = line.trimmingCharacters(in: .whitespaces)
            if row.hasPrefix("[") { inEvents = row.lowercased() == "[events]"; continue }
            guard inEvents else { continue }
            if row.lowercased().hasPrefix("format:") {
                columns = row.dropFirst(7).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            }
            guard row.lowercased().hasPrefix("dialogue:"),
                  let s = columns.firstIndex(of: "start"), let e = columns.firstIndex(of: "end"),
                  let t = columns.firstIndex(of: "text"), t == columns.count - 1 else { continue }
            let parts = row.dropFirst(9).split(separator: ",", maxSplits: columns.count - 1, omittingEmptySubsequences: false)
            guard parts.count == columns.count, let start = parseTime(String(parts[s])),
                  let end = parseTime(String(parts[e])), end > start else { continue }
            let value = clean(String(parts[t]))
            if !value.isEmpty { result.append(Cue(start: start, end: end, text: value)) }
        }
        return result
    }
}
