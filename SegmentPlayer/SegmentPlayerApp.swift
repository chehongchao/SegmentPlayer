import SwiftUI
import AVFoundation

@main
@MainActor
struct SegmentPlayerApp: App {
    init() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}
