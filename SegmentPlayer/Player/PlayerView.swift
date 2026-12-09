import SwiftUI
import UIKit

struct PlayerView: View {
    let session: PlaybackSession
    let close: () -> Void
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var controlsVisible = true
    @State private var activity = Date()
    @State private var interacting = false
    @State private var feedback: GestureFeedback?
    @State private var feedbackUntil = Date.distantPast
    @State private var volume = PlayerVolume()
    @State private var panel: PlayerPanel?
    @State private var panelPresented = false
    @State private var pendingOrientation: PlayerOrientation?
    @State private var mediaScene: UIWindowScene?
    @State private var closing = false
    private var engine: VLCPlayerEngine { session.engine }
    private enum PlayerPanel: String, Identifiable {
        case subtitles, interval, segments, queue, speed, ab, options
        var id: Self { self }
    }

    var body: some View {
        ZStack {
            videoCanvas
                .ignoresSafeArea(.container)
            // Chrome and HUD use the safe-area proposal, while the canvas always
            // measures the entire window. Toggling status cannot resize the video.
            GeometryReader { geo in
                let landscape = geo.size.width > geo.size.height
                Color.clear.allowsHitTesting(false)
                    .overlay(alignment: .topLeading) {
                        if controlsVisible { topBar }
                    }
                    .overlay(alignment: .bottom) {
                        if controlsVisible { bottomBar(landscape: landscape) }
                    }
                    .overlay(alignment: .top) {
                        if let feedback, feedback.level != nil {
                            PlayerGestureHUD(feedback: feedback)
                                .padding(.top, controlsVisible ? 52 : 12)
                                .allowsHitTesting(false)
                        }
                    }
                    .overlay {
                        if let feedback, feedback.level == nil {
                            PlayerGestureHUD(feedback: feedback)
                                .position(x: geo.size.width / 2, y: max(62, geo.size.height / 2 - 105))
                                .allowsHitTesting(false)
                        }
                    }
            }
        }
        .background(.black)
        .preferredColorScheme(.dark)
        .foregroundStyle(.white)
        .statusBarHidden(!controlsVisible || usesCompactStatus)
        .persistentSystemOverlays(controlsVisible || panelPresented || closing ? .visible : .hidden)
        .background {
            MediaAppearanceObserver { scene in
                guard mediaScene == nil, !closing else { return }
                mediaScene = scene
                applyOrientation()
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .sheet(item: $panel, onDismiss: panelDidDismiss) { value in
            switch value {
            case .subtitles: SubtitleSettingsView(session: session)
            case .interval: SegmentEditorView(session: session)
            case .segments: CurrentSegmentsView(session: session)
            case .queue: SegmentQueueView(session: session)
            case .speed: actionSheet(title: "播放速度") { speedActions }
            case .ab: actionSheet(title: "A-B 区间") { abActions }
            case .options: actionSheet(title: "播放设置") { moreActions }
            }
        }
        .alert("提示", isPresented: Binding(get: { session.errorMessage != nil }, set: { if !$0 { session.errorMessage = nil } })) {
            Button("好", role: .cancel) { session.errorMessage = nil; touch() }
        } message: { Text(session.errorMessage ?? "") }
        .task {
            session.start()
            UIApplication.shared.isIdleTimerDisabled = true
            while !Task.isCancelled && !closing {
                session.tick()
                do { try await Task.sleep(for: .milliseconds(50)) } catch { break }
            }
        }
        .task(id: session.mediaRevision) { await session.subtitles.discover() }
        .onChange(of: session.mediaRevision) { _, _ in
            if panel != .queue { panel = nil }
            touch()
        }
        .task {
            while !Task.isCancelled && !closing {
                if !interacting, feedback != nil, Date() >= feedbackUntil { feedback = nil }
                if controlsVisible, session.preferences.autoHideControls,
                   engine.status == .playing, engine.wantsPlayback, !engine.seeking,
                   panel == nil, session.errorMessage == nil, !interacting,
                   Date().timeIntervalSince(activity) >= Double(session.preferences.hideDelay) {
                    controlsVisible = false
                }
                do { try await Task.sleep(for: .milliseconds(200)) } catch { break }
            }
        }
        .onChange(of: engine.audioSelectionResult) { _, result in
            guard let result, result.request.userInitiated, !closing else { return }
            let name = engine.audioTracks.first { $0.id == result.request.id }?.name ?? "音轨"
            showFeedback(GestureFeedback(icon: result.confirmed ? "speaker.wave.2" : "exclamationmark.circle",
                                         text: result.confirmed ? name : "未能切换至 \(name)"))
        }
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
        .accessibilityAction(named: Text("显示播放控制")) { touch() }
    }

    private var usesCompactStatus: Bool {
        UIDevice.current.userInterfaceIdiom == .phone && verticalSizeClass == .compact
    }

    private var videoCanvas: some View {
        GeometryReader { geo in
            let size = geo.size
            let rect = videoRect(in: size)
            ZStack {
                Color.black.ignoresSafeArea()
                VLCVideoSurface(engine: engine)
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
                    .allowsHitTesting(false)
                SubtitleOverlay(subtitles: session.subtitles, engine: engine,
                    videoRect: rect.intersection(CGRect(origin: .zero, size: size)))
                    .allowsHitTesting(false)
                PlayerGestureLayer(session: session, volume: volume,
                    onTap: toggleControls, onActivity: recordActivity, onDragging: setInteracting, onFeedback: showFeedback)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if controlsVisible && engine.errorMessage == nil {
                    // A fixed-size sibling: no full-screen stack or transparent button overlay.
                    TransportControls(session: session, onToggle: togglePlayback, onJump: jump)
                        .fixedSize()
                }
                if engine.loading || engine.seeking {
                    HStack(spacing: 8) {
                        ProgressView().tint(.white)
                        Text(engine.seeking ? "正在定位…" : engine.status == .opening ? "正在打开…" : "缓冲中…").font(.caption)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(.black.opacity(0.75), in: Capsule())
                    .position(x: size.width / 2, y: max(44, size.height / 2 - 70))
                    .allowsHitTesting(false)
                }
                if let message = engine.errorMessage {
                    VStack(spacing: 14) {
                        Image(systemName: "exclamationmark.circle").font(.largeTitle)
                        Text(message).multilineTextAlignment(.center).font(.subheadline)
                        Button("返回", action: exitPlayer).buttonStyle(.bordered)
                    }.padding(24).background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 16))
                }
                VolumeHost(controller: volume).frame(width: 44, height: 20)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            .clipped()
        }
    }

    private func videoRect(in size: CGSize) -> CGRect {
        let native = engine.videoSize.width > 0 && engine.videoSize.height > 0 ? engine.videoSize.width / engine.videoSize.height : 16.0 / 9.0
        let ratio: CGFloat = engine.aspect == .widescreen ? 16.0 / 9.0 : engine.aspect == .standard ? 4.0 / 3.0 : native
        let fit = min(size.width, size.height * ratio)
        let width = engine.aspect == .fill ? max(size.width, size.height * ratio) : fit
        let height = width / max(0.001, ratio)
        return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
    }

    @ViewBuilder private var topBar: some View {
        if controlsVisible {
            HStack(spacing: 4) {
                MediaIconButton(icon: "chevron.left", title: "返回", action: exitPlayer)
                Text(session.record.reference.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading).allowsHitTesting(false)
                if usesCompactStatus { PlayerDeviceStatus() }
                MediaIconButton(icon: "ellipsis", title: "更多播放设置") { open(.options) }
            }.padding(.horizontal, 8)
                .background(alignment: .top) {
                    LinearGradient(colors: [.black.opacity(0.8), .clear], startPoint: .top, endPoint: .bottom)
                        .padding(.bottom, -16).ignoresSafeArea(edges: .top).allowsHitTesting(false)
                }
        }
    }

    private func bottomBar(landscape: Bool) -> some View {
        VStack(spacing: 3) {
            if session.queue != nil || session.loop.range != nil {
                HStack(spacing: 6) {
                    Image(systemName: "repeat").foregroundStyle(.blue)
                    Text(session.activeSegmentName ?? "A-B 循环").lineLimit(1)
                    if let queue = session.queue {
                        Text("\(queue.index + 1)/\(queue.count) · \(min(session.loop.completed + 1, queue.current.segment.repeats))/\(queue.current.segment.repeats) 次")
                            .foregroundStyle(.white.opacity(0.7)).layoutPriority(1)
                        MediaIconButton(icon: "forward.end.fill", title: "下一片段") {
                            acknowledge("下一片段", icon: "forward.end.fill"); session.nextQueueItem()
                        }
                    } else { Text("第 \(session.loop.completed + 1) 次").foregroundStyle(.white.opacity(0.7)) }
                    Spacer(minLength: 4)
                    Button("结束") { session.stopLoop(); acknowledge("已停止循环", icon: "stop.circle") }
                        .frame(minWidth: 44, minHeight: 44).buttonStyle(MediaPressStyle()).foregroundStyle(.blue)
                }.font(.caption)
            }
            if session.queueFinished { Label("精选队列播放完成", systemImage: "checkmark.circle").font(.caption) }
            NetworkPlaybackStatus(session: session)
            PlaybackTimeline(session: session, onActivity: touch, onDragging: setInteracting, onFeedback: { value in
                acknowledge(value.text, icon: value.icon)
            })
            HStack(spacing: 0) {
                MediaIconButton(icon: engine.wantsPlayback ? "pause.fill" : "play.fill", title: engine.wantsPlayback ? "暂停" : "播放", action: togglePlayback)
                Spacer(minLength: 0)
                Button { open(.speed) } label: {
                    Text(rateLabel(engine.speed)).font(.subheadline.weight(.semibold)).frame(width: 44, height: 44).contentShape(Rectangle())
                }.buttonStyle(MediaPressStyle()).accessibilityLabel("播放速度")
                Spacer(minLength: 0)
                MediaIconButton(icon: "captions.bubble", title: "字幕", highlighted: session.subtitles.hasVisibleTracks) { open(.subtitles) }
                Spacer(minLength: 0)
                MediaIconButton(icon: "repeat", title: "A-B 区间", highlighted: session.loop.range != nil || session.abStart != nil) { open(.ab) }
                Spacer(minLength: 0)
                MediaIconButton(icon: "bookmark", title: "收藏当前区间") { openInterval() }
                Spacer(minLength: 0)
                MediaIconButton(icon: "list.bullet", title: "精选列表") { open(session.queue == nil ? .segments : .queue) }
                Spacer(minLength: 0)
                MediaIconButton(icon: landscape ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", title: landscape ? "切换竖屏" : "切换横屏") {
                    changeOrientation(landscape ? .portrait : .landscape)
                }
            }
        }
        .padding(.horizontal, landscape ? 24 : 8).padding(.bottom, 6)
        .background(alignment: .bottom) {
            LinearGradient(colors: [.clear, .black.opacity(0.9)], startPoint: .top, endPoint: .bottom)
                .padding(.top, -20).ignoresSafeArea(edges: .bottom).allowsHitTesting(false)
        }
    }

    private func actionSheet<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        NavigationStack {
            List { content() }
                .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { panel = nil; touch() } } }
        }.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }
    private var speedActions: some View {
        ForEach([0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 2.5, 3], id: \.self) { speed in
            Button {
                session.setSpeed(speed); panel = nil; acknowledge(rateLabel(speed), icon: "speedometer")
            } label: {
                if engine.speed == speed { Label(rateLabel(speed), systemImage: "checkmark") } else { Text(rateLabel(speed)) }
            }
        }
    }
    @ViewBuilder private var abActions: some View {
        Section {
            Button("标记 A 点", systemImage: "a.circle") {
                panel = nil; session.markA()
                if let a = session.abStart, session.errorMessage == nil { acknowledge("A 点 · \(timeString(a))", icon: "a.circle") }
            }
            Button("标记 B 点", systemImage: "b.circle") {
                panel = nil; session.markB()
                if let range = session.activeRange, session.errorMessage == nil { acknowledge("区间 · \(timeString(range.end - range.start))", icon: "b.circle") }
            }
            Button("编辑区间", systemImage: "slider.horizontal.3") { openInterval() }
            if session.loop.range != nil {
                Button("停止循环", systemImage: "stop.circle") { panel = nil; session.stopLoop(); acknowledge("已停止循环", icon: "stop.circle") }
            } else {
                Button("开始循环", systemImage: "repeat") {
                    panel = nil
                    do { try session.startLoop(); acknowledge("已开始循环", icon: "repeat") }
                    catch { session.errorMessage = error.localizedDescription }
                }
            }
            Button("清除区间", systemImage: "xmark.circle", role: .destructive) { panel = nil; session.clearRange(); acknowledge("已清除区间", icon: "xmark.circle") }
        } header: { EmptyView() } footer: {
            Text("A：\(session.abStart.map { timeString($0) } ?? "未设置")  B：\(session.abEnd.map { timeString($0) } ?? "未设置")")
        }
    }
    @ViewBuilder private var moreActions: some View {
        Section {
            Button("将当前画面设为封面", systemImage: "photo.badge.plus") {
                panel = nil
                guard engine.hasFrame, !session.savingCover else { acknowledge("请等待视频画面就绪", icon: "exclamationmark.circle"); return }
                acknowledge("正在截取封面…", icon: "photo")
                Task {
                    do { try await session.setCurrentCover(); acknowledge("已设为视频封面", icon: "checkmark.circle") }
                    catch is CancellationError {} catch { session.errorMessage = error.localizedDescription }
                }
            }
        }
        Section("画面比例") {
            ForEach(VideoAspect.allCases) { aspect in
                Button { session.setAspect(aspect); panel = nil; acknowledge(aspect.title, icon: "rectangle") } label: {
                    if engine.aspect == aspect { Label(aspect.title, systemImage: "checkmark") } else { Text(aspect.title) }
                }
            }
        }
        if !engine.audioTracks.isEmpty {
            Section("音轨") {
                ForEach(engine.audioTracks) { track in
                    Button {
                        session.selectAudio(track.id)
                        panel = nil
                        recordActivity()
                        haptic()
                        showFeedback(GestureFeedback(icon: "speaker.wave.2", text: "正在切换音轨…"))
                    } label: {
                        HStack {
                            if engine.audioID == track.id { Label(track.name, systemImage: "checkmark") }
                            else { Text(track.name) }
                            if engine.pendingAudioID == track.id { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(!engine.ready || engine.status == .ended)
                }
            }
        }
        Section("屏幕方向") {
            ForEach(PlayerOrientation.allCases) { direction in
                Button {
                    pendingOrientation = direction
                    panel = nil
                } label: {
                    if session.orientation == direction { Label(direction.title, systemImage: "checkmark") } else { Text(direction.title) }
                }
            }
        }
        Section {
            ShareLink(item: engine.audioDiagnosticReport(), subject: Text("SegmentPlayer 音频诊断")) {
                Label("分享音频诊断", systemImage: "square.and.arrow.up")
            }
        } header: {
            EmptyView()
        } footer: {
            Text("音轨选中不等于解码成功。若音轨无声，可分享本次播放的音频日志。")
        }
    }

    private func open(_ value: PlayerPanel) {
        touch(); haptic()
        panelPresented = true
        panel = value
    }
    private func panelDidDismiss() {
        panelPresented = false
        let direction = pendingOrientation
        pendingOrientation = nil
        guard !closing else { return }
        if let direction { changeOrientation(direction) }
        else { touch(); applyOrientation() }
    }
    private func openInterval() {
        guard engine.ready, engine.seekable, engine.duration > 0 else {
            panel = nil; acknowledge("视频尚未就绪，无法设置区间", icon: "exclamationmark.circle"); return
        }
        open(.interval)
    }
    private func exitPlayer() {
        guard !closing else { return }
        closing = true
        haptic()
        close()
    }
    private func togglePlayback() {
        guard engine.canToggle || session.queueFinished else { acknowledge("视频尚未就绪", icon: "exclamationmark.circle"); return }
        session.togglePlayback()
        acknowledge(engine.wantsPlayback ? "继续播放" : "暂停", icon: engine.wantsPlayback ? "play.fill" : "pause.fill")
    }
    private func jump(_ forward: Bool) {
        guard engine.seekable, engine.duration > 0 else { acknowledge("视频尚不能定位", icon: "exclamationmark.circle"); return }
        let interval = session.preferences.seekInterval
        acknowledge("\(forward ? "+" : "−")\(interval) 秒", icon: forward ? "goforward" : "gobackward")
        session.jump(Double(forward ? interval : -interval))
    }
    private func changeOrientation(_ direction: PlayerOrientation) {
        acknowledge(direction.title, icon: "iphone")
        session.setOrientation(direction)
        applyOrientation()
    }
    private func toggleControls() { controlsVisible.toggle(); recordActivity() }
    private func recordActivity() { activity = Date() }
    private func touch() { recordActivity(); controlsVisible = true }
    private func setInteracting(_ value: Bool) {
        interacting = value; recordActivity()
        if !value { feedbackUntil = Date().addingTimeInterval(0.9) }
    }
    private func showFeedback(_ value: GestureFeedback?) { feedback = value; feedbackUntil = Date().addingTimeInterval(1.1) }
    private func haptic() { if session.preferences.hapticsEnabled { UIImpactFeedbackGenerator(style: .light).impactOccurred() } }
    private func acknowledge(_ message: String, icon: String) { touch(); haptic(); showFeedback(GestureFeedback(icon: icon, text: message)) }
    private func applyOrientation() {
        // Initial rotation waits for UIKit appearance; sheet actions wait for dismissal.
        guard !closing, !panelPresented, let scene = mediaScene,
              scene.activationState == .foregroundActive else { return }
        OrientationController.apply(session.orientation, scene: scene) { message in
            if !closing { session.errorMessage = message }
        }
    }
}
