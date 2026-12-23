import AVFoundation
import IrisCore
import SwiftUI

struct PlayerView: View {
    let name: String
    let player: DiscPlayer
    @State private var controls = false
    @State private var remote = false
    @State private var activity = 0
    @State private var scrub: Double?
    @State private var waiting = false
    @State private var showingSubtitles = false
    @State private var liftAtDragStart: Double?
    @AppStorage("subtitles.enabled") private var subtitlesEnabled = true
    @AppStorage("subtitles.automatic") private var automaticSubtitles = true
    @AppStorage("subtitles.size") private var customSize: Int?
    @AppStorage("subtitles.lift") private var subtitleLift = 0.0
    @State private var transportHeight: CGFloat = 0
    private var phone: Bool { UIDevice.current.userInterfaceIdiom == .phone }
    private let verticalMargin: CGFloat = 16
    @ScaledMetric(relativeTo: .title3) private var defaultEm = UIFont.preferredFont(
        forTextStyle: .title3, compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)
    ).pointSize
    private let controlDelay: Duration = .seconds(4)
    let browse: () -> Void
    let dismiss: () -> Void
    @Environment(\.scenePhase) private var phase

    var body: some View {
        GeometryReader { space in
            // Text may use the side margins. Menus and their hit targets stay on the picture.
            let canvas = fit(player.engine.canvasSize, in: space.size)
            let picture = fit(player.videoSize, in: canvas)
            ZStack {
                Color.black
                VideoSurface(layer: player.engine.layer).frame(width: canvas.width, height: canvas.height)
                    .onChange(of: subtitleEm / max(1, canvas.height), initial: true) { _, em in
                        if phone { player.engine.setSubtitleSize(em: em) }
                    }
                    .onChange(of: max(subtitleLift, transportHeight / max(1, canvas.height)), initial: true) { _, fraction in
                        if phone { player.engine.setSubtitleInset(fraction) }
                    }
                if let overlay = player.overlay {
                    Image(decorative: overlay, scale: 1).resizable().frame(width: picture.width, height: picture.height)
                }
            }
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { tap in
                let point = CGPoint(x: (tap.location.x - (space.size.width - picture.width) / 2) / picture.width,
                                    y: (tap.location.y - (space.size.height - picture.height) / 2) / picture.height)
                if player.menuVisible, !controls, CGRect(x: 0, y: 0, width: 1, height: 1).contains(point) { player.tap(point) } else { toggleControls() }
            })
        }
        .ignoresSafeArea()
        .overlay {
            if (waiting || player.isOpening), player.failure == nil {
                ProgressView(waiting ? "正在等待 NAS 返回数据" : player.loadingJavaMenu ? "正在加载蓝光 Java 菜单" : "正在读碟")
                    .tint(.white).foregroundStyle(.white).padding().background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 12))
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .topTrailing) {
            if showingSubtitles {
                // Keep the slider under the finger until the drag has ended.
                let above = (liftAtDragStart ?? subtitleLift) >= 0.5
                ZStack(alignment: above ? .bottomTrailing : .topTrailing) {
                    Color.clear.ignoresSafeArea().contentShape(Rectangle())
                        .onTapGesture { withAnimation { showingSubtitles = false } }
                    subtitlePanel
                }
                .transition(.opacity)
            } else if controls || player.isOpening || waiting {
                controlLayer.transition(.opacity)
            }
        }
        .onChange(of: subtitleMode, initial: true) { _, mode in
            if player.subtitleMode != mode { player.chooseSubtitles(mode) }
        }
        .onChange(of: subtitleAvailable) { if !subtitleAvailable { showingSubtitles = false } }
        .overlay(alignment: .trailing) { if remote { RemotePad { player.press($0) } close: { remote = false }.padding(24) } }
        .overlay { if let failure = player.failure { failureView(failure) } }
        .background(.black)
        .preferredColorScheme(.dark)
        .statusBarHidden().persistentSystemOverlays(.hidden)
        .onChange(of: player.missedTaps) { toggleControls() }
        .task(id: player.waitingForSource) {
            waiting = false
            guard player.waitingForSource else { return }
            try? await Task.sleep(for: controlDelay)
            if !Task.isCancelled { waiting = true }
        }
        .task(id: activity) {
            guard controls else { return }
            try? await Task.sleep(for: controlDelay)
            if !Task.isCancelled, scrub == nil, !player.isPaused { withAnimation { controls = false } }
        }
        .onChange(of: phase) { if phase == .background, !player.isPaused { player.togglePause() } }
        .onAppear { try? AVAudioSession.sharedInstance().setActive(true) }
    }

    private var subtitleMode: DiscPlayer.SubtitleMode {
        guard subtitlesEnabled else { return .off }
        return automaticSubtitles ? .automatic : .disc
    }

    private var subtitleAvailable: Bool {
        player.playlist >= 0 && !player.inTopMenu && !player.chapters.isEmpty
    }

    private var subtitleEm: CGFloat { customSize.map { CGFloat($0) } ?? defaultEm }

    private var subtitlePanel: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Text("字幕").font(.headline)
                if subtitlesEnabled, automaticSubtitles, player.matchedLanguage != nil || player.hasChineseTrack {
                    Text(subtitleStatus).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if phone, subtitlesEnabled, player.matchedLanguage != nil {
                    Button("恢复默认") {
                        customSize = nil
                        subtitleLift = 0
                    }
                    .font(.footnote).buttonStyle(.plain)
                    .accessibilityLabel("恢复默认字号和位置")
                    .disabled(customSize == nil && subtitleLift == 0)
                }
                Toggle("显示字幕", isOn: $subtitlesEnabled).labelsHidden()
            }
            Picker("字幕来源", selection: $automaticSubtitles) {
                Text("自动匹配中文").tag(true)
                Text("跟随原盘").tag(false)
            }
            .pickerStyle(.segmented)
            .disabled(!subtitlesEnabled)

            if phone && subtitlesEnabled {
                if !automaticSubtitles || player.matchedLanguage == nil {
                    Text("字号和位置仅适用于外挂文字字幕").font(.footnote).foregroundStyle(.secondary)
                } else {
                    let size = Int(subtitleEm.rounded())
                    // Keep the system text-size range, including the current user setting.
                    let lower = min(size, Int(UIFont.preferredFont(forTextStyle: .footnote).pointSize))
                    let upper = max(size, Int(UIFont.preferredFont(forTextStyle: .largeTitle).pointSize))
                    Stepper(value: Binding(get: { size }, set: { customSize = $0 }), in: lower...upper) {
                        Text("字号  \(size)").monospacedDigit()
                    }
                    HStack(spacing: 10) {
                        Text("位置")
                        Slider(value: $subtitleLift, in: 0...1) {
                            Text("字幕高度")
                        } minimumValueLabel: { Image(systemName: "arrow.down") }
                          maximumValueLabel: { Image(systemName: "arrow.up") }
                          onEditingChanged: { liftAtDragStart = $0 ? subtitleLift : nil }
                        .tint(.white)
                    }
                }
            }
        }
        .font(.subheadline)
        .tint(.blue)
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(width: 300)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .opacity(liftAtDragStart == nil ? 1 : 0.18)
        .animation(.easeOut(duration: 0.15), value: liftAtDragStart != nil)
        .onDisappear { liftAtDragStart = nil }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .accessibilityAction(.escape) { showingSubtitles = false }
    }

    private var subtitleStatus: String {
        switch player.subtitleMode {
        case .off: return "字幕已关闭"
        case .disc: return "跟随原盘"
        case .automatic:
            if let language = player.matchedLanguage { return language == "zh-Hant" ? "外挂 · 繁体中文" : "外挂 · 简体中文" }
            return player.hasChineseTrack ? "原盘 · 中文" : "自动匹配中文"
        }
    }

    private var controlLayer: some View {
        VStack {
            HStack(spacing: 16) {
                Button("关闭", systemImage: "xmark") { dismiss() }
                VStack(alignment: .leading) {
                    Text(player.discTitle ?? name).font(.headline).lineLimit(1).truncationMode(.middle)
                    if player.skippedJavaMenus { Text("这张碟的菜单需要 Java，已直接播放正片").font(.footnote) }
                }
                Spacer()
                Button("片源", systemImage: "folder") {
                    controls = false
                    browse()
                }
                if subtitleAvailable {
                    Button {
                        withAnimation(.easeOut(duration: 0.15)) {
                            controls = false
                            showingSubtitles = true
                        }
                    } label: { Label("字幕", systemImage: "captions.bubble") }
                    .accessibilityValue(subtitleStatus)
                }
                if player.hasMenus {
                    if player.popupAvailable { Button("弹出菜单", systemImage: "list.bullet.rectangle") { act { player.press(.popup) }; controls = false } }
                    Button("主菜单", systemImage: "opticaldisc") { act { player.press(.topMenu) }; controls = false }
                    Button("方向键", systemImage: "dpad") { remote.toggle(); controls = false }
                }
            }
            Spacer()
            if !player.isOpening, player.duration > 0, !(player.menuVisible && !player.popupAvailable) {
                HStack(spacing: 16) {
                    Button(player.isPaused ? "播放" : "暂停", systemImage: player.isPaused ? "play.fill" : "pause.fill") { act { player.togglePause() } }
                    if player.chapters.count > 1 { Button("上一章", systemImage: "backward.end.fill") { act { chapter(-1) } } }
                    Text(clock(scrub ?? player.time)).monospacedDigit().font(.footnote)
                    Slider(value: Binding { scrub ?? player.time } set: { scrub = $0 }, in: 0...max(player.duration, 1)) { editing in
                        if !editing, let target = scrub { act { player.seek(to: target) }; scrub = nil }
                    }
                    .tint(.white).accessibilityLabel("进度")
                    Text(clock(player.duration)).monospacedDigit().font(.footnote)
                    if player.chapters.count > 1 { Button("下一章", systemImage: "forward.end.fill") { act { chapter(1) } } }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { transportHeight = $0 + verticalMargin }
                .onDisappear { transportHeight = 0 }
            }
        }
        .labelStyle(.iconOnly).buttonStyle(RoundButton()).foregroundStyle(.white)
        .padding(.horizontal, 24).padding(.vertical, verticalMargin)
        .background {
            LinearGradient(colors: [.black.opacity(0.7), .clear, .clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea().allowsHitTesting(false)
        }
    }

    private func failureView(_ failure: PlayerFailure) -> some View {
        ContentUnavailableView {
            Label("放不了这张碟", systemImage: "opticaldisc")
        } description: {
            Text(reason(failure))
        } actions: { Button("返回") { dismiss() }.buttonStyle(.borderedProminent) }
        .background(.black)
    }

    private func reason(_ failure: PlayerFailure) -> String {
        switch failure {
        case .cannotOpen: "读不到完整的蓝光目录，请确认文件夹里的 BDMV 是完整的。"
        case .encrypted: "这张碟还带着加密，需要先在 NAS 上解密。"
        case .reading: "读取中断了，请检查 NAS 连接和光盘状态，返回后重新播放。"
        case .navigation: "碟里的菜单程序出错了。可以进入 BDMV › STREAM，直接播放里面的 m2ts 文件。"
        }
    }
    private func toggleControls() { withAnimation(.easeOut(duration: 0.15)) { controls.toggle() }; activity += 1 }
    private func act(_ action: () -> Void) { action(); activity += 1 }
    private func chapter(_ step: Int) {
        let now = player.chapters.lastIndex { $0 <= player.time + 0.5 } ?? 0
        player.chapter(max(0, min(now + step, player.chapters.count - 1)))
    }
    private func fit(_ size: CGSize, in space: CGSize) -> CGSize {
        let scale = min(space.width / size.width, space.height / size.height)
        return CGSize(width: size.width * scale, height: size.height * scale)
    }
    private func clock(_ seconds: Double) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: player.duration >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }
}

private struct RoundButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.title3).frame(width: 44, height: 44).contentShape(Rectangle()).opacity(configuration.isPressed ? 0.5 : 1)
    }
}

/// For menus whose buttons are too small to hit, or that want arrow keys.
private struct RemotePad: View {
    let press: (DiscKey) -> Void
    let close: () -> Void

    var body: some View {
        Grid(horizontalSpacing: 4, verticalSpacing: 4) {
            GridRow { key("收起", "xmark", action: close); key("上", "chevron.up") { press(.up) }; Color.clear.frame(width: 52, height: 52) }
            GridRow { key("左", "chevron.left") { press(.left) }; key("确定", "circle.fill") { press(.enter) }; key("右", "chevron.right") { press(.right) } }
            GridRow { Color.clear.frame(width: 52, height: 52); key("下", "chevron.down") { press(.down) }; Color.clear.frame(width: 52, height: 52) }
        }
        .padding(8).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
    }
    private func key(_ name: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(name, systemImage: symbol, action: action).labelStyle(.iconOnly).font(.title2).foregroundStyle(.white)
            .frame(width: 52, height: 52).contentShape(Rectangle())
    }
}

private struct VideoSurface: UIViewRepresentable {
    let layer: CALayer
    func makeUIView(context: Context) -> Host { Host(layer) }
    func updateUIView(_ view: Host, context: Context) {}

    final class Host: UIView {
        private let video: CALayer
        init(_ video: CALayer) {
            self.video = video
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            layer.addSublayer(video)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            video.frame = bounds
            // MoltenVK sizes its images by the layer's points times this scale.
            if let metal = video as? CAMetalLayer, bounds.width > 0 { metal.contentsScale = metal.drawableSize.width / bounds.width }
            CATransaction.commit()
        }
    }
}
