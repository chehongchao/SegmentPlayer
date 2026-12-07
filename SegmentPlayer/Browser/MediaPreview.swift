import SwiftUI
import UIKit

/// The same video cover appears in the directory list, grid, and recent-played section.
struct MediaPreview: View {
    let app: AppState
    let item: MediaItem
    var record: VideoRecord?

    var body: some View {
        if item.kind == .video { VideoCoverThumbnail(app: app, item: item, record: record) }
        else { ImageThumbnail(app: app, item: item) }
    }
}

private struct VideoCoverThumbnail: View {
    let app: AppState
    let item: MediaItem
    let record: VideoRecord?
    @State private var image: UIImage?
    @State private var loadedKey: VideoCoverKey?
    private var key: VideoCoverKey { VideoCoverKey(item: item, record: record) }
    private struct LoadID: Hashable {
        let key: VideoCoverKey
        let revision: UUID
        let showingMedia: Bool
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.secondary.opacity(0.12)
                if let image, loadedKey == key {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height).clipped()
                } else {
                    Image(systemName: "film").font(.title2).foregroundStyle(.secondary)
                }
            }
        }
        .clipped()
        .task(id: LoadID(key: key, revision: app.coverLoader.revision, showingMedia: app.presentation != nil)) {
            let requestedKey = key
            if app.presentation != nil { return }
            image = nil
            do {
                let loaded = try await app.coverLoader.load(requestedKey, duration: record?.duration ?? 0) {
                    try app.coverSource(item.reference)
                }
                try Task.checkCancellation()
                loadedKey = requestedKey
                image = loaded
            } catch { /* Show a film icon until a cover can be extracted; never block navigation. */ }
        }
        .accessibilityHidden(true)
    }
}
