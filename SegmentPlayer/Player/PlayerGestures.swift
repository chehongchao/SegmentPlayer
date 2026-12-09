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
    var level: Double? = nil
    var placement: Placement = .center
    enum Placement { case center, brightness, volume }
}

/// UIKit owns only the video-plane hit area. SwiftUI chrome is a sibling above it,
/// never a child of the tap/pan recognizers. Center taps are immediate; side taps
/// allow double-tap seeking in either controls state.
struct PlayerGestureLayer: UIViewRepresentable {
    let session: PlaybackSession
    let volume: PlayerVolume
    let onTap: () -> Void
    let onActivity: () -> Void
    let onDragging: (Bool) -> Void
    let onFeedback: (GestureFeedback?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        let c = context.coordinator
        let immediate = UITapGestureRecognizer(target: c, action: #selector(Coordinator.tap(_:)))
        let side = UITapGestureRecognizer(target: c, action: #selector(Coordinator.tap(_:)))
        let double = UITapGestureRecognizer(target: c, action: #selector(Coordinator.doubleTap(_:)))
        double.numberOfTapsRequired = 2
        side.require(toFail: double)
        let pan = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.pan(_:)))
        pan.maximumNumberOfTouches = 1
        c.immediate = immediate
        c.side = side
        c.double = double
        for gesture in [immediate, side, double, pan] as [UIGestureRecognizer] {
            gesture.delegate = c
            view.addGestureRecognizer(gesture)
        }
        view.isAccessibilityElement = true
        view.accessibilityLabel = "视频画面"
        view.accessibilityTraits = .button
        return view
    }
    func updateUIView(_ uiView: UIView, context: Context) { context.coordinator.parent = self }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: PlayerGestureLayer
        weak var immediate: UITapGestureRecognizer?
        weak var side: UITapGestureRecognizer?
        weak var double: UITapGestureRecognizer?
        private enum DragMode { case seek(Double), brightness(Double), volume(Double) }
        private var drag: DragMode?
        private var target: Double?
        init(_ parent: PlayerGestureLayer) { self.parent = parent }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let view = gestureRecognizer.view else { return false }
            let x = touch.location(in: view).x / max(1, view.bounds.width)
            let immediateTap = x >= 0.32 && x <= 0.68
            if gestureRecognizer === immediate { return immediateTap }
            if gestureRecognizer === side || gestureRecognizer === double { return !immediateTap }
            return true
        }
        @objc func tap(_ gesture: UITapGestureRecognizer) { parent.onTap() }
        @objc func doubleTap(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view else { return }
            parent.onActivity()
            guard parent.session.engine.seekable else {
                parent.onFeedback(GestureFeedback(icon: "exclamationmark.circle", text: "视频尚不能定位")); return
            }
            let forward = gesture.location(in: view).x >= view.bounds.midX
            let interval = parent.session.preferences.seekInterval
            parent.session.jump(Double(forward ? interval : -interval))
            parent.onFeedback(GestureFeedback(icon: forward ? "goforward" : "gobackward", text: "\(forward ? "+" : "−")\(interval) 秒"))
            if parent.session.preferences.hapticsEnabled { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        }
        @objc func pan(_ gesture: UIPanGestureRecognizer) {
            guard let view = gesture.view else { return }
            let size = view.bounds.size
            let delta = gesture.translation(in: view)
            let screen = view.window?.windowScene?.screen ?? UIScreen.main
            switch gesture.state {
            case .began:
                let velocity = gesture.velocity(in: view)
                target = nil
                drag = nil
                parent.onDragging(true)
                parent.onActivity()
                if abs(velocity.x) >= abs(velocity.y) {
                    guard parent.session.engine.seekable, parent.session.engine.duration > 0 else {
                        parent.onFeedback(GestureFeedback(icon: "exclamationmark.circle", text: "视频尚不能定位")); return
                    }
                    drag = .seek(parent.session.engine.position)
                } else if gesture.location(in: view).x - delta.x < size.width / 2 {
                    let initial = Double(screen.brightness)
                    drag = .brightness(initial)
                    parent.onFeedback(GestureFeedback(icon: "sun.max", text: "\(Int(initial * 100))%", level: initial, placement: .brightness))
                } else {
                    let initial = parent.volume.value
                    drag = .volume(initial)
                    parent.onFeedback(GestureFeedback(icon: "speaker.wave.2", text: "\(Int(initial * 100))%", level: initial, placement: .volume))
                }
            case .changed:
                guard let drag else { return }
                switch drag {
                case .seek(let start):
                    let duration = parent.session.engine.duration
                    let span = min(180, max(20, duration / 4))
                    let next = min(duration, max(0, start + Double(delta.x / max(1, size.width)) * span))
                    target = next
                    parent.onFeedback(GestureFeedback(icon: "arrow.left.and.right", text: timeString(next, precise: false)))
                case .brightness(let initial):
                    let next = min(1, max(0.03, initial - Double(delta.y / max(100, size.height)) * 1.6))
                    screen.brightness = CGFloat(next)
                    parent.onFeedback(GestureFeedback(icon: "sun.max", text: "\(Int(next * 100))%", level: next, placement: .brightness))
                case .volume(let initial):
                    let next = min(1, max(0, initial - Double(delta.y / max(100, size.height)) * 1.6))
                    parent.volume.set(next)
                    parent.onFeedback(GestureFeedback(icon: next == 0 ? "speaker.slash" : "speaker.wave.2", text: "\(Int(next * 100))%", level: next, placement: .volume))
                }
            case .ended, .cancelled, .failed:
                if gesture.state == .ended, let target { parent.session.seek(to: target) }
                drag = nil; target = nil
                parent.onDragging(false)
            default: break
            }
        }
    }
}
