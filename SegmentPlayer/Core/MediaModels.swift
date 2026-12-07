import Foundation

struct SMBServer: Codable, Hashable, Identifiable {
    var id = UUID()
    var name = "我的电脑"
    var host = ""
    var port = 445
    var username = ""
    var domain = ""

    var login: String { username.isEmpty ? "guest" : username }

    func normalized() throws -> Self {
        var value = self
        value.host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        value.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        value.username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        value.domain = domain.trimmingCharacters(in: .whitespacesAndNewlines)
        // Keep the domain and username identical for the directory client and VLC.
        for separator in ["\\", ";"] {
            let parts = value.username.components(separatedBy: separator)
            if parts.count == 2 && !parts[0].isEmpty && !parts[1].isEmpty {
                if value.domain.isEmpty { value.domain = parts[0] }
                value.username = parts[1]
                break
            }
        }
        if value.name.isEmpty { value.name = value.host }
        guard !value.host.isEmpty, !value.host.contains(where: { $0.isWhitespace || "/\\:@?#%".contains($0) }),
              (1...65535).contains(value.port), value.endpoint != nil else {
            throw AppFailure("请输入电脑的 IPv4 地址或主机名，以及有效端口。")
        }
        return value
    }

    var endpoint: URL? {
        guard !host.isEmpty, (1...65535).contains(port) else { return nil }
        var components = URLComponents()
        components.scheme = "smb"
        components.host = host
        if port != 445 { components.port = port }
        return components.url
    }

    func mediaURL(share: String, path: String) throws -> URL {
        guard let endpoint, var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false),
              SMBPath.isComponent(share) else { throw AppFailure("服务器或共享名称无效。") }
        components.path = "/" + share + (path.isEmpty ? "" : "/" + (try SMBPath.canonical(path)))
        guard let url = components.url else { throw AppFailure("无法生成视频地址。") }
        return url
    }
}

enum SMBPath {
    static func isComponent(_ value: String) -> Bool {
        !value.isEmpty && value != "." && value != ".." && !value.contains("/") && !value.contains("\\") && !value.contains("\0")
    }

    static func canonical(_ value: String) throws -> String {
        let components = value.split(separator: "/").map(String.init)
        guard components.allSatisfy(isComponent) else { throw AppFailure("共享路径无效。") }
        return components.joined(separator: "/")
    }

    static func child(_ parent: String, _ name: String) throws -> String {
        guard isComponent(name) else { throw AppFailure("文件名无效。") }
        let path = try canonical(parent)
        return path.isEmpty ? name : path + "/" + name
    }

    static func parent(_ value: String) -> String {
        value.split(separator: "/").dropLast().joined(separator: "/")
    }
}

/// Persistent identity. A server's address and credentials may change without changing its media IDs.
enum MediaReference: Codable, Hashable, Identifiable {
    case smb(serverID: UUID, share: String, path: String)
    case local(path: String)

    var id: Self { self }
    var path: String {
        switch self {
        case .smb(_, _, let path), .local(let path): return path
        }
    }
    var name: String { (path as NSString).lastPathComponent }
    var stem: String { (name as NSString).deletingPathExtension }
    var serverID: UUID? {
        if case .smb(let id, _, _) = self { return id }
        return nil
    }
}

enum MediaKind: String, Codable, CaseIterable {
    case folder, video, image, subtitle, other

    static func classify(_ name: String, isDirectory: Bool = false) -> Self {
        if isDirectory { return .folder }
        switch (name as NSString).pathExtension.lowercased() {
        case "mp4", "m4v", "mkv", "mov", "avi", "webm", "wmv", "flv", "rm", "rmvb", "ts", "m2ts", "mts", "mpg", "mpeg", "3gp", "vob", "asf", "ogv": return .video
        case "jpg", "jpeg", "png", "webp", "heic", "heif", "bmp", "gif", "tif", "tiff": return .image
        case "srt", "ass", "ssa", "vtt": return .subtitle
        default: return .other
        }
    }

    var symbol: String {
        switch self {
        case .folder: return "folder.fill"
        case .video: return "film"
        case .image: return "photo"
        case .subtitle: return "captions.bubble"
        case .other: return "doc"
        }
    }
}

struct MediaItem: Identifiable, Hashable {
    var reference: MediaReference
    var kind: MediaKind
    var size: Int64?
    var modified: Date?
    var id: MediaReference { reference }
    var name: String { reference.name }
}

struct ShareItem: Identifiable, Hashable {
    var name: String
    var comment: String
    var id: String { name }
}

struct DirectoryLocation: Codable, Hashable {
    var serverID: UUID
    var share: String
    var path: String = ""
}

enum BrowserSort: String, Codable, CaseIterable, Identifiable {
    case name, size, modified
    var id: Self { self }
    var title: String {
        switch self {
        case .name: return "名称"
        case .size: return "大小（从大到小）"
        case .modified: return "修改日期（从新到旧）"
        }
    }
    func sorted(_ items: [MediaItem]) -> [MediaItem] {
        items.sorted { a, b in
            if (a.kind == .folder) != (b.kind == .folder) { return a.kind == .folder }
            switch self {
            case .name: break
            case .size:
                if a.size != b.size { return (a.size ?? -1) > (b.size ?? -1) }
            case .modified:
                if a.modified != b.modified { return (a.modified ?? .distantPast) > (b.modified ?? .distantPast) }
            }
            let order = a.name.localizedStandardCompare(b.name)
            return order == .orderedSame ? a.name < b.name : order == .orderedAscending
        }
    }
}

enum BrowserFilter: String, Codable, CaseIterable, Identifiable {
    case all, videos, images
    var id: Self { self }
    var title: String {
        switch self {
        case .all: return "全部"
        case .videos: return "视频"
        case .images: return "图片"
        }
    }
    func includes(_ item: MediaItem) -> Bool {
        item.kind == .folder || self == .all || (self == .videos && item.kind == .video) || (self == .images && item.kind == .image)
    }
}


enum BrowserLayout: String, Codable, CaseIterable, Identifiable {
    case list, grid
    var id: Self { self }
    var title: String { self == .list ? "列表" : "网格" }
    var symbol: String { self == .list ? "list.bullet" : "square.grid.2x2" }
}
