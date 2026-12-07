import SwiftUI
import Observation
import UIKit
import MediaPlayer
import AVFoundation

/// Public MPVolumeView hosts the system volume slider. No private volume API is used.
@MainActor @Observable
final class PlayerVolume {
    @ObservationIgnored weak var slider: UISlider?
    var value: Double { Double(slider?.value ?? AVAudioSession.sharedInstance().outputVolume) }
    func set(_ value: Double) {
        guard let slider else { return }
        slider.setValue(Float(min(1, max(0, value))), animated: false)
        slider.sendActions(for: .valueChanged)
    }
}

struct VolumeHost: UIViewRepresentable {
    let controller: PlayerVolume
    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: .zero)
        view.showsVolumeSlider = true
        view.showsRouteButton = false
        view.alpha = 0.01
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ view: MPVolumeView, context: Context) {
        if let slider = view.subviews.compactMap({ $0 as? UISlider }).first {
            controller.slider = slider
        } else {
            DispatchQueue.main.async { [weak view] in
                controller.slider = view?.subviews.compactMap { $0 as? UISlider }.first
            }
        }
    }
}

struct GestureFeedback: Equatable {
    var icon: String
    var text: String
}

/// A drag locks to its first dominant axis. Horizontal gestures preview a seek;
/// vertical gestures control brightness (left) or system volume (right).
struct PlayerGestureLayer: View {
    let session: PlaybackSession
    let size: CGSize
    let volume: PlayerVolume
    let onTap: () -> Void
    let onActivity: () -> Void
    let onDragging: (Bool) -> Void
    let onFeedback: (GestureFeedback?) -> Void
    @State private var drag: DragMode?
    @State private var target: Double?

    private enum DragMode {
        case seek(Double), brightness(Double), volume(Double)
    }
    private var screen: UIScreen {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })?.screen ?? UIScreen.main
    }
    var body: some View {
        Color.clear.contentShape(Rectangle())
            .gesture(SpatialTapGesture(count: 2).exclusively(before: SpatialTapGesture(count: 1))
                .onEnded { tap in
                    switch tap {
                    case .first(let value):
                        let forward = value.location.x >= size.width / 2
                        let seconds = Double(session.preferences.seekInterval)
                        session.jump(forward ? seconds : -seconds)
                        onActivity()
                        onFeedback(GestureFeedback(icon: forward ? "goforward" : "gobackward", text: "\(forward ? "+" : "−")\(session.preferences.seekInterval) 秒"))
                        onDragging(false)
                    case .second: onTap()
                    }
                })
            .simultaneousGesture(DragGesture(minimumDistance: 16)
                .onChanged { value in
                    if drag == nil {
                        if abs(value.translation.width) >= abs(value.translation.height) {
                            guard session.engine.seekable, session.engine.duration > 0 else { return }
                            drag = .seek(session.engine.position)
                        } else if value.startLocation.x < size.width / 2 {
                            drag = .brightness(Double(screen.brightness))
                        } else {
                            drag = .volume(volume.value)
                        }
                        onDragging(true)
                        onActivity()
                    }
                    guard let drag else { return }
                    switch drag {
                    case .seek(let start):
                        let span = min(180, max(20, session.engine.duration / 4))
                        let next = min(session.engine.duration, max(0, start + Double(value.translation.width / max(1, size.width)) * span))
                        target = next
                        onFeedback(GestureFeedback(icon: "arrow.left.and.right", text: timeString(next, precise: false)))
                    case .brightness(let initial):
                        let next = min(1, max(0.03, initial - Double(value.translation.height / max(100, size.height)) * 1.6))
                        screen.brightness = CGFloat(next)
                        onFeedback(GestureFeedback(icon: "sun.max", text: "\(Int(next * 100))%"))
                    case .volume(let initial):
                        let next = min(1, max(0, initial - Double(value.translation.height / max(100, size.height)) * 1.6))
                        volume.set(next)
                        onFeedback(GestureFeedback(icon: "speaker.wave.2", text: "\(Int(next * 100))%"))
                    }
                }
                .onEnded { _ in
                    if let target { session.seek(to: target) }
                    target = nil
                    drag = nil
                    onDragging(false)
                })
            .accessibilityLabel("视频画面")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onTap() }
    }
}
