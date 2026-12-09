import SwiftUI
import UIKit
import AVFoundation

@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    // Browsing is portrait; the active player can temporarily change this mask.
    static var orientationMask: UIInterfaceOrientationMask = .portrait
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        Self.orientationMask
    }
}

@main @MainActor
struct SegmentPlayerApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var app = AppState()
    init() { try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback) }
    var body: some Scene {
        WindowGroup { RootView(app: app) }
    }
}

private struct RootView: View {
    let app: AppState
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        TabView {
            FileBrowserView(app: app).id(app.store.restoreRevision).tabItem { Label("文件", systemImage: "folder") }
            FavoritesView(app: app).id(app.store.restoreRevision).tabItem { Label("精选", systemImage: "bookmark") }
            SettingsView(app: app).tabItem { Label("设置", systemImage: "gearshape") }
        }
        .fullScreenCover(item: Binding(get: { app.presentation }, set: { if $0 == nil { app.closeMedia() } }),
                         onDismiss: { if app.presentation == nil { OrientationController.apply(.portrait) } }) { media in
            switch media {
            case .video(let session): PlayerView(session: session, close: { app.closeMedia() })
            case .images(let gallery): ImageBrowserView(app: app, gallery: gallery, close: { app.closeMedia() })
            }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { app.cloud.activate() }
            else if phase == .background { app.cloud.enterBackground() }
        }
        .onChange(of: app.store.snapshot.modifiedAt) { _, _ in app.cloud.localChanged() }
        .onChange(of: app.presentation?.id) { _, id in if id == nil { app.cloud.mediaClosed() } }
        .onChange(of: app.store.restoreRevision) { _, _ in
            app.cloud.mediaClosed()
            Task { await app.refreshAfterRestore() }
        }
        .alert("提示", isPresented: Binding(get: { app.errorMessage != nil || app.store.errorMessage != nil }, set: { if !$0 { app.errorMessage = nil; app.store.errorMessage = nil } })) {
            Button("好", role: .cancel) { app.errorMessage = nil; app.store.errorMessage = nil }
        } message: { Text(app.errorMessage ?? app.store.errorMessage ?? "") }
    }
}
