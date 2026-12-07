import SwiftUI
import UIKit

struct PlayerView: View {
    let session: PlaybackSession
    let close: () -> Void
    @Environment(\.scenePhase) private var scenePhase
    @State private var controlsVisible = true
    @State private var activity = Date()
    @State private var interacting = false
    @State private var feedback: GestureFeedback?
    @State private var feedbackUntil = Date.distantPast
    @State private var volume = PlayerVolume()
    @State private var panel: PlayerPanel?
    private var engine: VLCPlayerEngine { session.engine }
    private enum PlayerPanel: String, Identifiable {
        case subtitles, interval, segments, queue
        var id: Self { self }
    }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let landscape = size.width > size.height
            let rect = videoRect(in: size)
            ZStack {
                Color.black.ignoresSafeArea()
                // This representable is never conditionally replaced when the device rotates.
                VLCVideoSurface(engine: engine)
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
                SubtitleOverlay(subtitles: session.subtitles, engine: engine,
                                videoRect: rect.intersection(CGRect(origin: .zero, size: size)))
                PlayerGestureLayer(session: session, size: size, volume: volume,
                                   onTap: toggleControls, onActivity: touch,
                                   onDragging: setInteracting, onFeedback: showFeedback)
                if controlsVisible {
                    controlChrome(landscape: landscape)
                        .transition(.opacity)
                    if (engine.canToggle || session.queueFinished) && engine.errorMessage == nil {
                        TransportControls(session: session, onActivity: touch)
                            .position(x: size.width / 2, y: size.height / 2)
                    }
                }
                if engine.loading {
                    // Keep transport controls usable while the network input opens/buffers.
                    HStack(spacing: 8) {
                        ProgressView().tint(.white)
                        Text(engine.status == .opening ? "正在打开…" : "缓冲中…").font(.caption)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(.black.opacity(0.75), in: Capsule())
                    .position(x: size.width / 2, y: max(44, size.height / 2 - (controlsVisible ? 70 : 0)))
                    .allowsHitTesting(false)
                }
                if let message = engine.errorMessage {
                    VStack(spacing: 14) {
                        Image(systemName: "exclamationmark.circle").font(.largeTitle)
                        Text(message).multilineTextAlignment(.center).font(.subheadline)
                        Button("返回", action: close).buttonStyle(.bordered)
                    }.padding(24).background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 16))
                }
                if let feedback {
                    VStack(spacing: 8) {
                        Image(systemName: feedback.icon).font(.title2)
                        Text(feedback.text).font(.headline.monospacedDigit())
                    }.padding(18).background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 14))
                        .allowsHitTesting(false)
                }
                VolumeHost(controller: volume).frame(width: 44, height: 20)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            .clipped()
        }
        .background(.black)
        .preferredColorScheme(.dark)
        .foregroundStyle(.white)
        .statusBarHidden(!controlsVisible)
        .sheet(item: $panel, onDismiss: touch) { value in
            switch value {
            case .subtitles: SubtitleSettingsView(session: session)
            case .interval: SegmentEditorView(session: session)
            case .segments: CurrentSegmentsView(session: session)
            case .queue: SegmentQueueView(session: session)
            }
        }
        .alert("提示", isPresented: Binding(get: { session.errorMessage != nil }, set: { if !$0 { session.errorMessage = nil } })) {
            Button("好", role: .cancel) { session.errorMessage = nil }
        } message: { Text(session.errorMessage ?? "") }
        .task {
            session.start()
            UIApplication.shared.isIdleTimerDisabled = true
            await Task.yield()
            applyOrientation()
            while !Task.isCancelled {
                session.tick()
                do { try await Task.sleep(for: .milliseconds(50)) } catch { break }
            }
        }
        .task(id: session.mediaRevision) {
            let subtitles = session.subtitles
            await subtitles.discover()
        }
        .onChange(of: session.mediaRevision) { _, _ in
            if panel != .queue { panel = nil }
            touch()
        }
        .task {
            // UI auto-hide is slower than the video clock and never invalidates the video surface.
            while !Task.isCancelled {
                if !interacting, feedback != nil, Date() >= feedbackUntil { feedback = nil }
                if controlsVisible, session.preferences.autoHideControls, engine.status == .playing,
                   panel == nil, !interacting, Date().timeIntervalSince(activity) >= 3.5 {
                    withAnimation(.easeInOut(duration: 0.2)) { controlsVisible = false }
                }
                do { try await Task.sleep(for: .milliseconds(200)) } catch { break }
            }
        }
        .onChange(of: session.orientation) { _, _ in applyOrientation(); touch() }
        .onChange(of: engine.status) { _, status in
            if status == .ended || status == .paused || status == .failed { touch() }
        }
        .onChange(of: engine.wantsPlayback) { _, playing in
            UIApplication.shared.isIdleTimerDisabled = playing
            if !playing { touch() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { applyOrientation() }
            else { session.checkpoint() }
        }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    private func videoRect(in size: CGSize) -> CGRect {
        let native = engine.videoSize.width > 0 && engine.videoSize.height > 0 ? engine.videoSize.width / engine.videoSize.height : 16.0 / 9.0
        let ratio: CGFloat = engine.aspect == .widescreen ? 16.0 / 9.0 : engine.aspect == .standard ? 4.0 / 3.0 : native
        let fit = min(size.width, size.height * ratio)
        let width = engine.aspect == .fill ? max(size.width, size.height * ratio) : fit
        let height = width / max(0.001, ratio)
        return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
    }

    private func controlChrome(landscape: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                MediaIconButton(icon: "chevron.down", title: "关闭播放器", action: close)
                Text(session.record.reference.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Menu {
                    Button("将当前画面设为封面", systemImage: "photo.badge.plus") {
                        touch()
                        Task {
                            do {
                                try await session.setCurrentCover()
                                showFeedback(GestureFeedback(icon: "checkmark.circle", text: "已设为视频封面"))
                            } catch is CancellationError {} catch { session.errorMessage = error.localizedDescription }
                        }
                    }.disabled(!engine.hasFrame || session.savingCover)
                    Section("画面比例") {
                        ForEach(VideoAspect.allCases) { aspect in
                            Button { session.setAspect(aspect); touch() } label: {
                                if engine.aspect == aspect { Label(aspect.title, systemImage: "checkmark") } else { Text(aspect.title) }
                            }
                        }
                    }
                    if !engine.audioTracks.isEmpty {
                        Section("音轨") {
                            ForEach(engine.audioTracks) { track in
                                Button { session.selectAudio(track.id); touch() } label: {
                                    if engine.audioID == track.id { Label(track.name, systemImage: "checkmark") } else { Text(track.name) }
                                }
                            }
                        }
                    }
                    Section("屏幕方向") {
                        ForEach(PlayerOrientation.allCases) { direction in
                            Button { session.setOrientation(direction); touch() } label: {
                                if session.orientation == direction { Label(direction.title, systemImage: "checkmark") } else { Text(direction.title) }
                            }
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis").font(.title3).frame(width: 44, height: 44)
                }.accessibilityLabel("更多播放设置")
            }
            .padding(.horizontal, 8)
            .background(alignment: .top) {
                LinearGradient(colors: [.black.opacity(0.8), .clear], startPoint: .top, endPoint: .bottom)
                    .padding(.bottom, -24).allowsHitTesting(false)
            }
            Spacer(minLength: 0).allowsHitTesting(false)
            VStack(spacing: 3) {
                if session.queue != nil || session.loop.range != nil {
                    HStack(spacing: 6) {
                        Image(systemName: "repeat").foregroundStyle(.blue)
                        Text(session.activeSegmentName ?? "A-B 循环").lineLimit(1)
                        if let queue = session.queue {
                            Text("\(queue.index + 1)/\(queue.count) · \(min(session.loop.completed + 1, queue.current.segment.repeats))/\(queue.current.segment.repeats) 次")
                                .foregroundStyle(.white.opacity(0.7)).layoutPriority(1)
                            Button { session.nextQueueItem(); touch() } label: { Image(systemName: "forward.end.fill") }.accessibilityLabel("下一片段")
                        } else {
                            Text("第 \(session.loop.completed + 1) 次").foregroundStyle(.white.opacity(0.7)).layoutPriority(1)
                        }
                        Spacer(minLength: 4)
                        Button("结束") { session.stopLoop(); touch() }.font(.caption.weight(.medium)).foregroundStyle(.blue)
                    }.font(.caption).padding(.top, 4)
                }
                if session.queueFinished {
                    Label("精选队列播放完成", systemImage: "checkmark.circle")
                        .font(.caption).foregroundStyle(.white.opacity(0.8))
                }
                PlaybackTimeline(session: session, onActivity: touch, onDragging: setInteracting)
                HStack(spacing: landscape ? 12 : 0) {
                    MediaIconButton(icon: engine.wantsPlayback ? "pause.fill" : "play.fill", title: engine.wantsPlayback ? "暂停" : "播放") {
                        session.togglePlayback(); touch()
                    }.disabled(!engine.canToggle && !session.queueFinished)
                    Spacer(minLength: 0)
                    Menu {
                        ForEach([0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 2.5, 3], id: \.self) { speed in
                            Button { session.setSpeed(speed); touch() } label: {
                                if engine.speed == speed { Label(rateLabel(speed), systemImage: "checkmark") } else { Text(rateLabel(speed)) }
                            }
                        }
                    } label: { Text(rateLabel(engine.speed)).font(.subheadline.weight(.semibold)).frame(minWidth: 46, minHeight: 44) }
                    Spacer(minLength: 0)
                    MediaIconButton(icon: "captions.bubble", title: "字幕", highlighted: session.subtitles.hasVisibleTracks) { panel = .subtitles; touch() }
                    Spacer(minLength: 0)
                    Menu {
                        Button("标记 A 点", systemImage: "a.circle") { session.markA(); touch() }
                        Button("标记 B 点", systemImage: "b.circle") { session.markB(); touch() }
                        Button("编辑区间", systemImage: "slider.horizontal.3") { panel = .interval; touch() }
                        if session.loop.range != nil {
                            Button("停止循环", systemImage: "stop.circle") { session.stopLoop(); touch() }
                        } else {
                            Button("开始循环", systemImage: "repeat") {
                                do { try session.startLoop() } catch { session.errorMessage = error.localizedDescription }; touch()
                            }.disabled(session.activeRange == nil)
                        }
                        Button("清除区间", systemImage: "xmark.circle", role: .destructive) { session.clearRange(); touch() }
                    } label: {
                        Image(systemName: "repeat").font(.system(size: 21, weight: .medium))
                            .foregroundStyle(session.loop.range != nil || session.abStart != nil ? Color.blue : Color.white)
                            .frame(minWidth: 44, minHeight: 44)
                    }.accessibilityLabel("A-B 区间").disabled(!engine.seekable || engine.duration <= 0)
                    Spacer(minLength: 0)
                    MediaIconButton(icon: "bookmark", title: "收藏当前区间") { panel = .interval; touch() }
                        .disabled(!engine.seekable || engine.duration <= 0)
                    Spacer(minLength: 0)
                    MediaIconButton(icon: "list.bullet", title: session.queue == nil ? "精选片段" : "精选队列") { panel = session.queue == nil ? .segments : .queue; touch() }
                    Spacer(minLength: 0)
                    MediaIconButton(icon: landscape ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", title: landscape ? "切换竖屏" : "切换横屏") {
                        session.setOrientation(landscape ? .portrait : .landscape); touch()
                    }
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, landscape ? 24 : 8)
            .padding(.bottom, 6)
            .background(alignment: .bottom) {
                LinearGradient(colors: [.clear, .black.opacity(0.84)], startPoint: .top, endPoint: .bottom)
                    .padding(.top, -20).allowsHitTesting(false)
            }
        }
    }

    private func toggleControls() {
        withAnimation(.easeInOut(duration: 0.18)) { controlsVisible.toggle() }
        activity = Date()
    }
    private func touch() { activity = Date(); if !controlsVisible { withAnimation(.easeInOut(duration: 0.18)) { controlsVisible = true } } }
    private func setInteracting(_ value: Bool) {
        interacting = value
        activity = Date()
        if !value { feedbackUntil = Date().addingTimeInterval(0.8) }
    }
    private func showFeedback(_ value: GestureFeedback?) {
        feedback = value
        feedbackUntil = Date().addingTimeInterval(0.9)
    }
    private func applyOrientation() {
        OrientationController.apply(session.orientation) { session.errorMessage = $0 }
    }
}
