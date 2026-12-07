import SwiftUI

func rateLabel(_ value: Double) -> String {
    "\(value.formatted(.number.precision(.fractionLength(0...2))))×"
}

/// Progress scrubbing commits once at gesture end; the playback clock continues in the meantime.
struct PlaybackTimeline: View {
    let session: PlaybackSession
    let onActivity: () -> Void
    let onDragging: (Bool) -> Void
    @State private var scrubbing = false
    @State private var preview = 0.0
    private var engine: VLCPlayerEngine { session.engine }
    private var duration: Double { max(0, engine.duration) }
    private var displayed: Double { scrubbing ? preview : engine.position }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                let width = max(1, geo.size.width - 14)
                let progress = duration > 0 ? min(1, max(0, displayed / duration)) : 0
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.25)).frame(width: width, height: 4)
                    Capsule().fill(.white.opacity(0.85)).frame(width: width * CGFloat(progress), height: 4)
                    if let a = session.abStart, duration > 0 {
                        let start = min(1, max(0, a / duration))
                        if let b = session.abEnd, b > a {
                            let end = min(1, max(start, b / duration))
                            Capsule().fill(.blue.opacity(0.95))
                                .frame(width: width * CGFloat(end - start), height: 7)
                                .offset(x: width * CGFloat(start))
                            Rectangle().fill(.blue).frame(width: 2, height: 13).offset(x: width * CGFloat(end) - 1)
                        }
                        Rectangle().fill(.blue).frame(width: 2, height: 13).offset(x: width * CGFloat(start) - 1)
                    }
                    Circle().fill(.white).frame(width: scrubbing ? 17 : 13, height: scrubbing ? 17 : 13)
                        .shadow(radius: 2).offset(x: width * CGFloat(progress) - (scrubbing ? 8.5 : 6.5))
                }
                .padding(.horizontal, 7)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                    guard engine.seekable, duration > 0 else { return }
                    if !scrubbing { scrubbing = true; onDragging(true) }
                    preview = min(1, max(0, Double((event.location.x - 7) / width))) * duration
                    onActivity()
                }.onEnded { _ in
                    if scrubbing { session.seek(to: preview) }
                    scrubbing = false
                    onDragging(false)
                })
            }
            .frame(height: 32)
            .accessibilityLabel("播放进度")
            .accessibilityValue(timeString(displayed, precise: false))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: session.jump(Double(session.preferences.seekInterval))
                case .decrement: session.jump(-Double(session.preferences.seekInterval))
                @unknown default: break
                }
                onActivity()
            }
            HStack {
                Text(timeString(displayed, precise: false))
                Spacer()
                Text(timeString(duration, precise: false))
            }
            .font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.8))
        }
    }
}

struct TransportControls: View {
    let session: PlaybackSession
    let onActivity: () -> Void
    private var interval: Int { session.preferences.seekInterval }
    var body: some View {
        HStack(spacing: 38) {
            Button {
                session.jump(-Double(interval)); onActivity()
            } label: {
                ZStack {
                    Image(systemName: "gobackward").font(.system(size: 34))
                    Text("\(interval)").font(.system(size: 10, weight: .bold, design: .rounded)).padding(.top, 4)
                }.frame(width: 54, height: 54)
            }.disabled(!session.engine.seekable).accessibilityLabel("后退\(interval)秒")
            Button {
                session.togglePlayback(); onActivity()
            } label: {
                Image(systemName: session.engine.wantsPlayback ? "pause.fill" : "play.fill")
                    .font(.system(size: 36, weight: .medium)).frame(width: 70, height: 70)
            }.disabled(!session.engine.canToggle && !session.queueFinished).accessibilityLabel(session.engine.wantsPlayback ? "暂停" : "播放")
            Button {
                session.jump(Double(interval)); onActivity()
            } label: {
                ZStack {
                    Image(systemName: "goforward").font(.system(size: 34))
                    Text("\(interval)").font(.system(size: 10, weight: .bold, design: .rounded)).padding(.top, 4)
                }.frame(width: 54, height: 54)
            }.disabled(!session.engine.seekable).accessibilityLabel("前进\(interval)秒")
        }
        .buttonStyle(.plain)
        .shadow(color: .black.opacity(0.75), radius: 6)
    }
}
