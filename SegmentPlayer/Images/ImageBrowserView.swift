import SwiftUI
import UIKit

/// Small cells request only thumbnails; cancellation follows the lazy grid's lifecycle.
struct ImageThumbnail: View {
    let app: AppState
    let item: MediaItem
    var localURL: URL? = nil
    @State private var image: UIImage?

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.secondary.opacity(0.10)
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height).clipped()
                } else {
                    Image(systemName: item.kind.symbol).font(.title2)
                        .foregroundStyle(item.kind == .folder ? Color.accentColor : Color.secondary)
                }
            }
        }
        .clipped()
        .task(id: item) {
            image = nil
            guard item.kind == .image else { return }
            do {
                let loaded = try await app.loadImage(item, rendition: .thumbnail, localURL: localURL)
                try Task.checkCancellation()
                image = loaded.image
            } catch { /* Keep the file icon; the viewer reports explicit load errors. */ }
        }
        .onDisappear { image = nil }
        .accessibilityHidden(true)
    }
}

struct ImageBrowserView: View {
    let app: AppState
    let gallery: ImageGallery
    let close: () -> Void
    @Environment(\.scenePhase) private var scenePhase
    @State private var index: Int
    @State private var orientation: PlayerOrientation
    @State private var mediaScene: UIWindowScene?
    @State private var controlsVisible = true
    @State private var result: DecodedImage?
    @State private var loadedReference: MediaReference?
    @State private var errorMessage: String?
    @State private var rotationError: String?
    @State private var retry = UUID()
    @State private var showInfo = false
    @State private var showGrid = false

    init(app: AppState, gallery: ImageGallery, close: @escaping () -> Void) {
        self.app = app
        self.gallery = gallery
        self.close = close
        _index = State(initialValue: gallery.initialIndex)
        _orientation = State(initialValue: app.store.config.settings.imageOrientation)
    }
    private var item: MediaItem { gallery.items[index] }
    private var currentImage: DecodedImage? { loadedReference == item.reference ? result : nil }
    private struct LoadID: Hashable { let reference: MediaReference; let retry: UUID }

    var body: some View {
        GeometryReader { geometry in
            let landscape = geometry.size.width > geometry.size.height
            ZStack {
                Color.black.ignoresSafeArea()
                ZoomImageView(image: currentImage?.image, onTap: toggleControls, onPage: move)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .ignoresSafeArea()
                if currentImage == nil {
                    if let errorMessage {
                        VStack(spacing: 12) {
                            Image(systemName: "exclamationmark.circle").font(.largeTitle)
                            Text(errorMessage).font(.subheadline).multilineTextAlignment(.center)
                            Button("重新加载") { retry = UUID() }.buttonStyle(.bordered)
                        }.padding(24)
                    } else { ProgressView("正在读取图片…").tint(.white).allowsHitTesting(false) }
                }
                if controlsVisible {
                    VStack(spacing: 0) {
                        header
                        Spacer(minLength: 0).allowsHitTesting(false)
                        footer(landscape: landscape)
                    }.transition(.opacity)
                }
            }
        }
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .background(.black)
        .statusBarHidden(!controlsVisible)
        .task(id: LoadID(reference: item.reference, retry: retry)) { await load(index) }
        .background {
            MediaAppearanceObserver { scene in
                guard mediaScene == nil else { return }
                mediaScene = scene
                applyOrientation()
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .onChange(of: orientation) { _, _ in applyOrientation() }
        .onChange(of: scenePhase) { _, value in if value == .active { applyOrientation() } }
        .sheet(isPresented: $showInfo, onDismiss: applyOrientation) { information }
        .sheet(isPresented: $showGrid, onDismiss: applyOrientation) { picker }
        .alert("屏幕方向", isPresented: Binding(get: { rotationError != nil }, set: { if !$0 { rotationError = nil } })) {
            Button("好", role: .cancel) { rotationError = nil }
        } message: { Text(rotationError ?? "") }
    }

    private var header: some View {
        HStack(spacing: 8) {
            MediaIconButton(icon: "chevron.down", title: "关闭图片", action: close)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text("\(index + 1) / \(gallery.items.count)").font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.7))
            }.frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                Section("屏幕方向") {
                    ForEach(PlayerOrientation.allCases) { direction in
                        Button { orientation = direction } label: {
                            if orientation == direction { Label(direction.title, systemImage: "checkmark") }
                            else { Text(direction.title) }
                        }
                    }
                }
                Button("图片信息", systemImage: "info.circle") { showInfo = true }
            } label: { Image(systemName: "ellipsis.circle").font(.title2).frame(width: 44, height: 44) }
            .accessibilityLabel("图片选项")
        }
        .padding(.horizontal, 8)
        .background(.black.opacity(0.75))
    }

    private func footer(landscape: Bool) -> some View {
        VStack(spacing: 4) {
            if gallery.items.count > 1 && !landscape {
                HStack(spacing: 4) {
                    ForEach(Array(gallery.strip(around: index)), id: \.self) { i in
                        Button { select(i) } label: {
                            ImageThumbnail(app: app, item: gallery.items[i], localURL: gallery.localURL)
                                .frame(width: 44, height: 44).clipShape(RoundedRectangle(cornerRadius: 5))
                                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(i == index ? Color.white : .clear, lineWidth: 2))
                        }.buttonStyle(.plain).accessibilityLabel(gallery.items[i].name)
                        .accessibilityAddTraits(i == index ? .isSelected : [])
                    }
                }
            }
            HStack {
                MediaIconButton(icon: "chevron.left", title: "上一张") { move(-1) }.disabled(index == 0).opacity(index == 0 ? 0.35 : 1)
                Spacer()
                MediaIconButton(icon: "info.circle", title: "图片信息") { showInfo = true }
                if gallery.items.count > 1 {
                    MediaIconButton(icon: "square.grid.2x2", title: "图片网格") { showGrid = true }
                }
                MediaIconButton(icon: "rotate.right", title: "切换横竖屏") {
                    orientation = landscape ? .portrait : .landscape
                }
                Spacer()
                MediaIconButton(icon: "chevron.right", title: "下一张") { move(1) }.disabled(index + 1 == gallery.items.count).opacity(index + 1 == gallery.items.count ? 0.35 : 1)
            }.padding(.horizontal, 8)
        }
        .padding(.vertical, 5).background(.black.opacity(0.75))
    }

    private var information: some View {
        NavigationStack {
            Form {
                LabeledContent("文件名", value: item.name)
                if let size = item.size { LabeledContent("文件大小", value: ByteCountFormatter.string(fromByteCount: size, countStyle: .file)) }
                if let date = item.modified { LabeledContent("修改日期") { Text(date, format: .dateTime.year().month().day().hour().minute()) } }
                if let currentImage {
                    LabeledContent("像素尺寸", value: "\(currentImage.pixelWidth) × \(currentImage.pixelHeight)")
                    if currentImage.frameCount > 1 { LabeledContent("GIF 帧数", value: String(currentImage.frameCount)) }
                }
                LabeledContent("路径", value: item.reference.path)
            }
            .navigationTitle("图片信息").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { showInfo = false } } }
        }.presentationDetents([.medium, .large])
    }

    private var picker: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 3)], spacing: 3) {
                        ForEach(gallery.items.indices, id: \.self) { i in
                            Button {
                                select(i); showGrid = false
                            } label: {
                                ImageThumbnail(app: app, item: gallery.items[i], localURL: gallery.localURL)
                                    .aspectRatio(1, contentMode: .fit)
                                    .overlay(alignment: .bottomTrailing) {
                                        if i == index { Image(systemName: "checkmark.circle.fill").foregroundStyle(.white, .blue).padding(5) }
                                    }
                            }.buttonStyle(.plain).id(i).accessibilityLabel(gallery.items[i].name)
                        }
                    }.padding(3)
                }
                .onAppear { proxy.scrollTo(index, anchor: .center) }
            }
            .navigationTitle("图片 · \(gallery.items.count)").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { showGrid = false } } }
        }
    }

    private func toggleControls() { withAnimation(.easeInOut(duration: 0.2)) { controlsVisible.toggle() } }
    private func select(_ value: Int) {
        guard gallery.items.indices.contains(value), value != index else { return }
        result = nil; loadedReference = nil; errorMessage = nil
        index = value
    }
    private func move(_ offset: Int) { select(index + offset) }
    private func applyOrientation() {
        guard app.presentation?.id == gallery.id, !showInfo, !showGrid,
              let scene = mediaScene, scene.activationState == .foregroundActive else { return }
        OrientationController.apply(orientation, scene: scene) { message in
            if app.presentation?.id == gallery.id { rotationError = message }
        }
    }

    @MainActor private func load(_ target: Int) async {
        let requested = gallery.items[target]
        errorMessage = nil
        do {
            let loaded = try await app.loadImage(requested, rendition: .display, localURL: gallery.localURL, priority: true)
            try Task.checkCancellation()
            guard index == target else { return }
            result = loaded; loadedReference = requested.reference
            // The task is cancelled when a different image is selected or the viewer closes.
            // Only two neighbours are requested, never the entire directory.
            await withTaskGroup(of: Void.self) { group in
                for neighbor in gallery.adjacent(to: target) {
                    let next = gallery.items[neighbor]
                    group.addTask { _ = try? await app.loadImage(next, rendition: .display, localURL: gallery.localURL) }
                }
            }
        } catch is CancellationError { }
        catch {
            if index == target && !Task.isCancelled { errorMessage = "读取图片失败：\(error.localizedDescription)" }
        }
    }
}
