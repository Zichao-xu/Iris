import AVFoundation
import IrisCore
import SwiftUI
import AVKit
import IrisMPV
import Network
import UniformTypeIdentifiers

struct PlayerView: View {
    let name: String
    let player: DiscPlayer
    @State private var routeVolume = RouteVolume()
    @State private var systemPlayback = SystemPlayback()
    @AppStorage("player.backgroundAudio") private var backgroundAudio = false
    @State private var controls = false
    @State private var remote = RemotePage.dot
    @State private var dotBounds = CGRect.null
    @AppStorage("remote.enabled") private var remoteEnabled = true
    @State private var activity = 0
    @State private var scrub: Double?
    @State private var waiting = false
    let engine: MPVEngine
    let client: WebDAVClient
    private enum Panel: String {
        case pair = "字幕样式", settings = "设置", advanced = "高级设置", speed = "倍速", audio = "音频", subtitles = "字幕"
        case online = "搜索下载字幕", cast = "DLNA 投屏"
        case add = "选择添加字幕方式", adjust = "字幕调整", nas = "添加 NAS 字幕文件", info = "播放详细信息"
        var parent: Panel? {
            switch self {
            case .advanced, .cast: .settings
            case .pair, .adjust, .add: .subtitles
            case .nas, .online: .add
            default: nil
            }
        }
    }
    @State private var panel: Panel?
    @State private var locked = false
    @AppStorage("player.speed") private var speed = 1.0
    @AppStorage("player.ahead") private var ahead = WebDAVDiscSource.defaultAheadMiB
    @State private var bufferSeconds = 0.0
    @State private var audioDelay = 0.0
    @State private var zoom = 1.0
    /// Nil while disc graphics are on: they may sit in the bars or at the edge, and must stay whole.
    @State private var bars: BlackBars?
    @State private var lastTap: (time: Date, place: CGPoint)?
    @GestureState private var holding = false
    private var activeSpeed: Double { player.menuVisible ? 1 : (temporarySpeed ? 2 : speed) }
    private var temporarySpeed: Bool {
        holding && phase == .active && canManipulate && !player.isPaused && speed < 2 && motion == nil
    }
    @State private var feedback: String?
    @State private var volumeFeedback = false
    @State private var feedbackTask: Task<Void, Never>?
    @State private var motion: Movement?
    private enum Movement { case seek(Double), brightness(Double), volume(Double) }
    @GestureState private var touching = false
    @GestureState private var pinch: CGFloat = 1
    @AppStorage("player.jump") private var jump = 10.0
    @State private var offset = 0.0
    @State private var localPicker = false
    @State private var storedSubtitle = false
    @State private var deleteConfirmation = false
    @State private var customSpeed = ""
    @State private var customOffset = ""
    @State private var captionStyle = MPVEngine.CaptionStyle()
    @State private var bitmap = MPVEngine.BitmapLayout()
    @State private var editingBitmap = false
    @State private var editingSpeed = false
    @State private var editingOffset = false
    @AppStorage("player.language") private var audioLanguage = ""
    private var preferenceKey: String? { player.mediaKey.map { "iris.preferences." + $0 } }
    private func saveChoice(_ suffix: String, _ value: Any?) {
        if let key = preferenceKey { UserDefaults.standard.set(value, forKey: key + suffix) }
    }
    @State private var subtitleID: String?
    @State private var secondaryID: String?
    @State private var tracks: [MPVEngine.Track] = []
    @State private var folder = ""
    @State private var entries: [SourceEntry]?
    @State private var message: String?
    @State private var importTask: Task<Void, Never>?
    @AppStorage("player.landscape") private var landscape = true
    @AppStorage("player.hw") private var hardware = true
    static let detailsKey = "player.info"
    @AppStorage(PlayerView.detailsKey) private var details = false
    @AppStorage("player.aspect") private var aspect = "适应"
    @AppStorage("player.adaptsAspect") private var adaptsAspect = true
    @AppStorage("player.lookInterval") private var lookInterval = 5.0
    @AppStorage("player.fillsScreen") private var fillsScreen = true
    @State private var liftAtDragStart: Double?
    @State private var subtitlesEnabled = true
    @State private var automaticSubtitles = true
    @State private var discCaptions: [DiscCaption] = []
    @AppStorage("subtitles.size") private var customSize: Int?
    @AppStorage("subtitles.lift") private var subtitleLift = 0.0
    @State private var transportHeight: CGFloat = 0
    @State private var previewHeight: CGFloat = 0
    private var phone: Bool { UIDevice.current.userInterfaceIdiom == .phone }
    private let verticalMargin: CGFloat = 16
    private let margin: CGFloat = 10
    @ScaledMetric(relativeTo: .title3) private var defaultEm = UIFont.preferredFont(
        forTextStyle: .title3, compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)
    ).pointSize
    private let controlDelay: Duration = .seconds(4)
    let browse: () -> Void
    let dismiss: () -> Void
    let returnToLogin: () -> Void
    let hasDirectory: Bool
    @Environment(\.playerCamera) private var camera
    var rotate: () -> Void = {}
    var lastRecovery: Double?
    var versionFolder: String?
    var switchVersion: (VideoVersion) async throws -> Void
    var retry: (Bool) async -> DiscPlayer.Recovery = { _ in .unavailable }
    @State private var interruptions = PlaybackInterruptions()
    @State private var leftForeground = false
    @State private var stopRecovery = false
    @State private var network = ""
    @State private var networkAvailable = true
    @State private var reconnecting = false
    @State private var mediaChanged = false
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Menus map touches to the whole frame, and the other ratios are explicit choices.
    private var fitsBars: Bool { commentary == nil && adaptsAspect && aspect == "适应" && !player.menuVisible && !player.isOpening && player.failure == nil }
    private var controlsVisible: Bool { panel == nil && (controls || player.isOpening || waiting) }

    private var surface: some View {
        GeometryReader { space in
            let (canvas, picture) = MPVEngine.presentation(player.menuVisible ? "适应" : aspect,
                source: player.videoSize, canvas: engine.canvasSize, window: space.size)
            let height = max(1, canvas.height)
            let text = CGSize(width: min(1, space.size.width / max(1, canvas.width)), height: subtitleEm / height)
            let bottom = (canvas.height - space.size.height) / 2
            let covered = controlsVisible && !locked ? transportHeight + previewHeight : 0
            let inset = max(subtitleLift * min(height, space.size.height) + max(0, bottom), bottom + covered)
            let fit = fitsBars ? bars?.zoom(picture: picture, window: space.size, canvas: canvas, filling: fillsScreen) ?? 1 : 1
            ZStack {
                Color.black
                VideoSurface(layer: player.engine.layer).frame(width: canvas.width, height: canvas.height)
                    .onChange(of: text, initial: true) { _, size in
                        player.engine.setSubtitleSize(em: size.height, visibleWidth: size.width)
                    }
                    .background {
                        Color.clear.modifier(Glide(value: inset / height) { player.engine.setSubtitleInset($0) })
                            .animation(.iris, value: inset / height)
                    }
                    .background {
                        let hand = player.menuVisible ? 1 : zoom * pinch
                        Color.clear.modifier(Glide(value: fit) { engine.setZoom($0 * hand) })
                            .animation(.irisSlow, value: fit)
                            .onChange(of: hand) { engine.setZoom(fit * $1) }
                    }

                if let overlay = player.overlay {
                    Image(decorative: overlay, scale: 1).resizable().frame(width: picture.width, height: picture.height)
                }
            }
            .frame(width: space.size.width, height: space.size.height).clipped()
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { tapped($0.location, in: space.size, picture: picture) })
            .simultaneousGesture(MagnifyGesture()
                .updating($pinch) { value, state, _ in
                    if canManipulate { state = max(1, zoom * value.magnification) / zoom }
                }
                .onEnded { if canManipulate { zoom = max(1, zoom * $0.magnification) } })
            .simultaneousGesture(DragGesture()
                .updating($touching) { _, state, _ in state = true }
                .onChanged { drag in updateDrag(drag, in: space.size) }
                .onEnded { _ in
                    if case .seek = motion, let scrub, canManipulate, phase == .active { player.seek(to: scrub) }
                    endMovement()
                })
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.5, maximumDistance: 10)
                .sequenced(before: DragGesture(minimumDistance: 0))
                .updating($holding) { value, state, _ in
                    if case .second(true, _) = value { state = true }
                })
        }
        .overlay {
            if temporarySpeed || feedback != nil {
                Text(temporarySpeed ? "2X 快进" : feedback ?? "").font(.headline).monospacedDigit()
                    .padding(.horizontal, 18).padding(.vertical, 10).background(.black.opacity(0.74), in: Capsule())
                    .allowsHitTesting(false)
            }
        }
        .onReceive(AVAudioSession.sharedInstance().publisher(for: \.outputVolume, options: [.new])
            .receive(on: DispatchQueue.main)) { _ in
            if volumeFeedback { feedback = volumeText }
        }
        .onChange(of: touching) { if !touching { endMovement() } }
        .onChange(of: phase) { if phase != .active { scrub = nil; endMovement() } }
        .onChange(of: locked) { endMovement() }
        .onDisappear { feedbackTask?.cancel() }
        .ignoresSafeArea()
        .overlay {
            pinned(.trailing) {
                VolumeControl(route: routeVolume)
                    .frame(width: 160, height: 32)
                    .opacity(adjustingVolume ? 1 : 0)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .overlay {
            if (waiting || player.isOpening), player.failure == nil {
                ProgressView(waiting ? "正在等待 NAS 返回数据" : player.loadingJavaMenu ? "正在加载蓝光 Java 菜单" : "正在读碟")
                    .tint(.white).foregroundStyle(.white).padding().background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 12))
                    .allowsHitTesting(false)
            }
        }
        // Apart from the drawer: dimming fades in place, only the drawer slides.
        .overlay {
            if panel != nil {
                Color.black.opacity(0.12).onTapGesture { show(nil) }.gesture(dismissSwipe).ignoresSafeArea().transition(.opacity)
            }
        }
        .overlay {
            if let panel {
                drawer(panel).transition(reduceMotion ? .opacity : AnyTransition.move(edge: .trailing))
            } else if controlsVisible {
                controlLayer.transition(Reveal())
            }
        }
        .overlay {
            if details, panel == nil, !player.isOpening, player.failure == nil, !player.menuVisible {
                pinned(.topLeading) {
                    playbackDetails(compact: true)
                        .padding(.horizontal, 11).padding(.vertical, 8)
                        .background(.black.opacity(0.74), in: RoundedRectangle(cornerRadius: 10))
                        .padding(.top, belowHeader)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    @State private var commentary: DiscCaption?
    @State private var companion: CommentaryFiles?
    @State private var layout = (UserDefaults.standard.data(forKey: "commentary.layout").flatMap {
        try? JSONDecoder().decode(PairLayout.self, from: $0)
    } ?? PairLayout())
    @State private var draggingStyle = false
    @State private var leadDelay = 0.0
    private struct Preview: Equatable {
        let caption: String?
        let layout: PairLayout
        let delay, leadDelay, aspect: Double
    }
    private var preview: Preview {
        let size = player.videoSize
        return Preview(caption: commentary?.id, layout: layout, delay: bedDelay, leadDelay: leadDelay,
                       aspect: size.height > 0 ? size.width / size.height : 16.0/9)
    }
    @State private var loadingCommentary = false
    @State private var leadID = ""
    @State private var bedID = ""
    @State private var bedDelay = 0.0
    @State private var balance = 0.0
    @State private var pairStart: UInt32 = 0
    @State private var mixed = false

    private var soundTracks: [MPVEngine.Track] { engine.availableTracks(audio: true) }
    private func applyMix() {
        let sounds = soundTracks
        guard let lead = sounds.first(where: { $0.id == leadID }) else { return }
        engine.chooseTrack(audio: true, id: leadID)
        if lead.stereoPCM, let pid = lead.pid, let bed = sounds.first(where: { $0.id == bedID && $0.stereoPCM }),
           let other = bed.pid, pid != other, balance > 0 {
            player.mix(lead: pid, bed: other, level: balance)
        } else { player.mix() }
        pairStart = player.mixedPairs
        mixed = false
    }

    private func startCommentary(_ caption: DiscCaption) async {
        guard !loadingCommentary else { return }
        loadingCommentary = true
        defer { loadingCommentary = false }
        let key = preferenceKey
        let files = await player.commentaryFiles()
        guard key == preferenceKey, !Task.isCancelled else { return }
        do { try await player.selectCaption(caption.id) }
        catch { message = "未能加载评论字幕"; return }
        let sounds = soundTracks
        let saved = key.flatMap { UserDefaults.standard.string(forKey: $0 + ".lead." + caption.id) }
        let lead = sounds.first(where: { $0.id == saved }) ?? sounds.dropFirst().first ?? sounds.first
        leadID = lead?.id ?? ""
        bedID = sounds.first(where: { $0.id != leadID })?.id ?? ""
        commentary = caption
        companion = files
        balance = 0
        leadDelay = 0
        saveChoice(".commentary", caption.id)
        bedDelay = 0
        engine.chooseSecondary(nil)
        engine.chooseTrack(audio: false, id: nil)
        subtitlesEnabled = true
        automaticSubtitles = true
        subtitleID = nil
        applyMix()
    }

    private func stopCommentary() {
        saveChoice(".commentary", nil)
        player.mix()
        commentary = nil
        companion = nil
        mixed = false
        engine.chooseTrack(audio: true, id: preferenceKey.flatMap { UserDefaults.standard.string(forKey: $0 + ".audio") })
        try? player.clearAddedSubtitle()
        choose(true, true)
    }

    @ViewBuilder private var commentaryOptions: some View {
        if let caption = commentary {
            let sounds = soundTracks
            let canMix = sounds.filter { $0.stereoPCM && ($0.id == leadID || $0.id == bedID) }.count == 2
            Button("退出角色评论 · 恢复正片") { stopCommentary() }.frame(minHeight: 40)
            Button { show(.pair) } label: {
                HStack { Label("字幕样式", systemImage: "textformat.size"); Spacer(); Text(caption.name).foregroundStyle(.secondary); Image(systemName: "chevron.right") }
                    .frame(minHeight: 42)
            }
            if sounds.count > 1 {
                Menu {
                    ForEach(Array(sounds.enumerated()), id: \.element.id) { i, item in
                        Button("音轨 \(i+1) · " + item.detail) {
                            if item.id == bedID { bedID = leadID }
                            leadID = item.id
                            saveChoice(".lead." + caption.id, leadID)
                            applyMix()
                        }
                    }
                } label: {
                    Label("主声 · 音轨 \((sounds.firstIndex { $0.id == leadID } ?? 0)+1)   切换", systemImage: "waveform")
                }
                if sounds.count > 2 {
                    Menu("背景声 · 选择音轨") {
                        ForEach(Array(sounds.enumerated()), id: \.element.id) { i, item in
                            if item.id != leadID { Button("音轨 \(i+1) · " + item.detail) { bedID = item.id; applyMix() } }
                        }
                    }
                }
                if canMix {
                    HStack {
                        Text("额外背景声 · 音轨 \((sounds.firstIndex { $0.id == bedID } ?? 0)+1)")
                        Spacer()
                        Text(balance == 0 ? "关闭" : "\(Int((balance*100).rounded()))%").monospacedDigit()
                    }
                    Slider(value: $balance, in: 0...1, onEditingChanged: { if !$0 { applyMix() } })
                        .accessibilityLabel("背景声上限")
                    Text(balance == 0 ? "只播放主声，保留原有混音" : mixed ? "双轨混音 · 主声响起时自动降低背景声" : "正在等待同步的双声道 LPCM 音轨，未同步时仅播放主声")
                        .font(.caption).foregroundStyle(.secondary)
                } else { Text("这组音轨仅能播放主声").font(.caption) }
            } else { Text("仅一条音轨，使用原声").font(.caption) }
            if companion?.hasFilm == true {
                Toggle("同时显示正片字幕", isOn: $layout.show)
                if layout.show {
                    Toggle("正片字幕置顶", isOn: $layout.upper)
                    Stepper(String(format: "正片字幕  %+.1f 秒", bedDelay), value: $bedDelay, step: 0.1)
                }
            } else { Text("未找到可叠加的正片 ASS 台词").font(.caption) }
            Stepper(String(format: "评论字幕  %+.1f 秒", leadDelay), value: $leadDelay, step: 0.1)
        } else {
            ForEach(discCaptions.filter { $0.name.contains("副音轨") || $0.name.contains("评论") }) { choice in
                option("角色评论模式", loadingCommentary ? "正在准备字幕…" : choice.name + "主讲 · 保留原混音 · 双字幕", false) {
                    Task { await startCommentary(choice) }
                }.disabled(loadingCommentary)
            }
        }
    }

    private var styledSurface: some View {
        surface
            .task(id: preview) {
                guard let companion, commentary != nil else { return }
                do {
                    try await Task.sleep(for: .milliseconds(90))
                    try await player.stylePair(companion, layout: layout, delay: bedDelay, leadDelay: leadDelay, aspect: preview.aspect)
                } catch is CancellationError { }
                catch { if !Task.isCancelled { message = "这份字幕无法应用双字幕样式" } }
            }
            .onChange(of: layout) { _, value in
                if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: "commentary.layout") }
            }
    }

    private var configured: some View {
        styledSurface
        .onChange(of: preferenceKey, initial: true) { _, key in
            if commentary != nil { player.mix(); commentary = nil; companion = nil }
            let prefs = UserDefaults.standard
            let audio = key.flatMap { prefs.string(forKey: $0 + ".audio") }
            let mode = key.flatMap { prefs.string(forKey: $0 + ".subtitle") }
            subtitleID = mode.flatMap { Int($0) == nil ? nil : $0 }
            subtitlesEnabled = mode != "off"
            automaticSubtitles = mode == nil || mode == "auto" || mode == "manual" || mode?.hasPrefix("nas:") == true
            engine.chooseTrack(audio: true, id: audio)
            secondaryID = key.flatMap { prefs.string(forKey: $0 + ".secondary") }
            engine.chooseTrack(audio: false, id: subtitleID)
            engine.chooseSecondary(secondaryID)
            offset = key.map { prefs.double(forKey: $0 + ".offset") } ?? 0
            audioDelay = 0
        }
        .task(id: panel == .subtitles || panel == .audio || remote == .quick ? preferenceKey : nil) {
            discCaptions = []
            guard panel == .subtitles || panel == .audio || remote == .quick else { return }
            while !Task.isCancelled {
                let choices = await player.discCaptions()
                guard !Task.isCancelled else { return }
                discCaptions = choices
                do { try await Task.sleep(for: .seconds(20)) } catch { return }
            }
        }
        .task(id: preferenceKey) {
            storedSubtitle = player.hasSavedSubtitle
            guard let key = preferenceKey else { return }
            if let id = UserDefaults.standard.string(forKey: key + ".commentary") {
                while !Task.isCancelled && (player.isOpening || soundTracks.isEmpty) {
                    do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                }
                if let c = await player.discCaptions().first(where: { $0.id == id }), key == preferenceKey, !Task.isCancelled {
                    await startCommentary(c)
                    return
                }
            }
            guard let mode = UserDefaults.standard.string(forKey: key + ".subtitle") else { return }
            if mode == "manual" { await player.restoreAddedSubtitle() }
            if mode.hasPrefix("nas:") { try? await player.selectCaption(String(mode.dropFirst(4))) }
        }
        .onChange(of: captionStyle, initial: true) { engine.styleCaptions($1) }
        .onChange(of: editingBitmap ? nil : bitmap) { _, layout in
            if let layout, !engine.setBitmapLayout(layout) { message = "当前字幕无法调整位置或大小" }
        }
        .onChange(of: audioLanguage, initial: true) { engine.preferAudio($1); if panel == .audio { tracks = engine.availableTracks(audio: true) } }
        .onChange(of: offset) { engine.setOffset($1); saveChoice(".offset", $1) }
        .onChange(of: player.menuVisible ? "适应" : aspect, initial: true) { engine.setAspect($1, source: player.videoSize) }
        .onChange(of: player.videoSize) { engine.setAspect(player.menuVisible ? "适应" : aspect, source: $1) }
        .onChange(of: player.playlist) { bars = nil }
        .task(id: fitsBars && phase == .active ? lookInterval : 0) {
            guard fitsBars, phase == .active else { return }
            var looked = -1.0
            while !Task.isCancelled {
                let start = ContinuousClock.now
                if engine.graphicSubtitleActive { bars = nil }
                else if player.time != looked, !player.waitingForSource, let sample = await engine.sampleBars() {
                    looked = player.time
                    var next = bars ?? BlackBars()
                    next.add(sample)
                    if next != bars { bars = next }
                }
                // Every look costs a rendered frame, so look rarely until the format seems to change.
                let spent: Duration = ContinuousClock.now - start
                let pause: Duration = max(Duration.seconds(bars?.undecided == true ? 0.12 : lookInterval), spent * 3)
                do { try await Task.sleep(for: pause) } catch { return }
            }
        }
        .onChange(of: activeSpeed, initial: true) { _, value in
            if !engine.setSpeed(value) { speed = 1; message = "当前无法调整倍速" }
        }
        .onChange(of: audioDelay) { engine.setAudioDelay($1) }
        .onChange(of: ahead, initial: true) { player.remoteSource?.setAheadMiB($1) }
        .onChange(of: player.seekRevision) { bufferSeconds = 0 }
        .onChange(of: player.time) {
            if commentary != nil && !mixed && player.mixedPairs > pairStart { mixed = true }
        }
        .task(id: controls) {
            bufferSeconds = 0
            guard controls else { return }
            while !Task.isCancelled {
                let rate = engine.mediaBitsPerSecond
                bufferSeconds = player.bufferedDuration(bytes: player.remoteSource?.bufferStatus.ahead ?? 0, bitsPerSecond: rate)
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
        .onChange(of: hardware, initial: true) { _, value in
            if !engine.setHardware(value) { message = "当前无法切换解码方式" }
        }
    }

    private var dialogs: some View {
        configured
        .alert("播放提示", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("好") { message = nil }
        } message: { Text(message ?? "") }
        .fileImporter(isPresented: $localPicker, allowedContentTypes: [.data]) { result in
            guard case .success(let url) = result else { return }
            Task {
                do { try await player.addSubtitle(local: url); imported() }
                catch { message = "无法导入，请选择 5 MiB 以内的 SRT、ASS 或 SSA 字幕。" }
            }
        }
        .confirmationDialog("删除 Iris 中的字幕副本？原文件会保留。", isPresented: $deleteConfirmation, titleVisibility: .visible) {
            Button("删除副本", role: .destructive) {
                do { try player.clearAddedSubtitle(delete: true); storedSubtitle = false; choose(true, true) }
                catch { message = "无法删除字幕副本" }
            }
        }
        .alert("自定义倍速", isPresented: $editingSpeed) {
            TextField("倍速", text: $customSpeed).keyboardType(.decimalPad)
            Button("取消", role: .cancel) {}
            Button("应用") {
                guard let value = Double(customSpeed.replacingOccurrences(of: ",", with: ".")), value.isFinite, value > 0, engine.setSpeed(value) else {
                    message = "请输入播放器支持的正数倍速"; return
                }
                speed = value
                show(nil)
            }
        }
        .alert("字幕偏移（秒）", isPresented: $editingOffset) {
            TextField("正数延迟，负数加快", text: $customOffset).keyboardType(.numbersAndPunctuation)
            Button("取消", role: .cancel) {}
            Button("应用") {
                guard let value = Double(customOffset.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")), value.isFinite, abs(value) <= player.duration else {
                    message = "请输入影片时长范围内的秒数"; return
                }
                offset = value
            }
        }
        .onChange(of: subtitleMode, initial: true) { _, mode in
            if player.subtitleMode != mode { player.chooseSubtitles(mode) }
        }

        .overlay { floatingPad }
        .onChange(of: locked || panel != nil || player.isOpening) { if $1 { remote = .dot } }
        .overlay { if let failure = player.failure { failureView(failure) } }
        .motion(value: panel)
        .motion(value: [controls, locked, remote != .dot, details, waiting, temporarySpeed || feedback != nil])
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
            if !Task.isCancelled, scrub == nil, (!player.isPaused || locked) { controls = false }
        }
    }

    private var lifecycle: some View {
        dialogs
        .onChange(of: phase) {
            if phase == .background && (!backgroundAudio || player.menuVisible || player.isOpening) {
                interrupt(.background)
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
            if phase == .background { leftForeground = true }
            if phase == .active {
                if leftForeground, !player.finished { engine.reopenHardware() }
                leftForeground = false
                resume(.background, allowed: true)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { note in
            guard let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt else { return }
            if type == AVAudioSession.InterruptionType.began.rawValue {
                let reason = note.userInfo?[AVAudioSessionInterruptionReasonKey] as? UInt
                if reason == AVAudioSession.InterruptionReason.routeDisconnected.rawValue {
                    disconnectAudio()
                    return
                }
                interrupt(.call)
            }
            else {
                let flags = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                resume(.call, allowed: AVAudioSession.InterruptionOptions(rawValue: flags).contains(.shouldResume))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { note in
            guard let value = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  value == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
            disconnectAudio()
        }
    }

    var body: some View {
        lifecycle
        .task {
            let monitor = NWPathMonitor()
            let events = AsyncStream<NWPath> { continuation in
                monitor.pathUpdateHandler = { continuation.yield($0) }
                monitor.start(queue: .global())
            }
            defer { monitor.cancel() }
            for await path in events {
                network = path.usesInterfaceType(.wifi) ? "WIFI" : path.usesInterfaceType(.cellular) ? "蜂窝" : ""
                networkAvailable = path.status == .satisfied
            }
        }
        .task(id: canRecover) {
            guard canRecover else { return }
            reconnecting = true
            defer { reconnecting = false }
            // Retry only the current session. Never reopen repeatedly at the same bad sector.
            for attempt in 0..<WebDAVClient.retryAttempts {
                do { try await Task.sleep(for: .seconds(1 << attempt)) } catch { return }
                guard !Task.isCancelled, canRecover else { return }
                let result = await retry(true)
                guard !Task.isCancelled else { return }
                if result == .ready { return }
                if result == .changed { mediaChanged = true; return }
            }
        }
        .onChange(of: player.finished) {
            if player.finished { controls = true; locked = false; panel = nil; remote = .dot }
        }
        .task {
            guard ProcessInfo.processInfo.environment["IRIS_LOG"] != nil else { return }
            var load = (used: Self.processorSeconds(), at: CACurrentMediaTime())
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                guard !player.isOpening, !player.isPaused, player.failure == nil else { continue }
                let stats = player.engine.statistics
                let values = ["aid", "hwdec-current", "video-codec", "audio-codec-name", "frame-drop-count",
                              "decoder-frame-drop-count", "avsync"].map { "\($0)=\(stats[$0] ?? "")" }
                let used = Self.processorSeconds(), now = CACurrentMediaTime()
                print(String(format: "Iris load cpu=%.0f%% thermal=%d", 100 * (used - load.used) / (now - load.at), ProcessInfo.processInfo.thermalState.rawValue))
                load = (used, now)
                print("Iris playback pairs=\(player.mixedPairs) t=\(player.time) duration=\(player.duration) title=\(player.title) playlist=\(player.playlist) menu=\(player.inTopMenu) " + values.joined(separator: " "))
                if let surface = player.engine.layer as? CAMetalLayer {
                    let audio = AVAudioSession.sharedInstance()
                    let high: Bool
                    if #available(iOS 26, *) { high = surface.preferredDynamicRange == .high }
                    else { high = surface.wantsExtendedDynamicRangeContent }
                    print("Iris output space=\(surface.colorspace?.name as String? ?? "unknown") high=\(high) headroom=\(UIScreen.main.currentEDRHeadroom) channels=\(audio.outputNumberOfChannels)/\(audio.maximumOutputNumberOfChannels) rate=\(audio.sampleRate)")
                }
            }
        }
        .onAppear {
            try? AVAudioSession.sharedInstance().setActive(true)
            systemPlayback.bind { command in
                guard player.failure == nil, !player.menuVisible, !player.isOpening else {
                    return .noActionableNowPlayingItem
                }
                guard let action = command.resolved(paused: player.isPaused, interruptions: interruptions,
                                                    duration: player.duration) else { return .commandFailed }
                switch action {
                case .pause:
                    player.cancelMenuResume()
                    interruptions.cancelResume()
                    if !player.isPaused { player.togglePause() }
                case .seek(let position):
                    player.seek(to: position)
                case .play:
                    if player.isPaused { togglePlayback() }
                    if player.isPaused { return .commandFailed }
                case .toggle: return .commandFailed
                }
                return .success
            }
            publishPlayback()
        }
        .onDisappear { systemPlayback.unbind() }
        .task(id: activeSpeed) {
            while !Task.isCancelled {
                publishPlayback()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .onChange(of: player.isPaused) { publishPlayback() }
        .onChange(of: interruptions) { publishPlayback() }
        .onChange(of: player.waitingForSource) { publishPlayback() }
        .onChange(of: player.isOpening) { publishPlayback() }
        .onChange(of: player.failure) { publishPlayback() }
        .onChange(of: player.menuVisible) {
            if player.menuVisible, phase == .background { interrupt(.background) }
            publishPlayback()
        }
    }

    private func publishPlayback() {
        if !interruptions.interrupted && !player.isOpening && player.failure == nil {
            systemPlayback.configureAudio(engine)
        }
        systemPlayback.publish(player, title: name, rate: activeSpeed, interruptions: interruptions)
    }

    private var canRecover: Bool {
        guard !stopRecovery, !mediaChanged, networkAvailable, phase == .active,
              !interruptions.interrupted, !player.isPaused, player.failure == .reading, player.progressID != nil else { return false }
        return lastRecovery.map { player.time > $0 + 1 } ?? true
    }

    private var canManipulate: Bool {
        !locked && !player.menuVisible && !player.isOpening && player.failure == nil && panel == nil && remote == .dot && player.duration > 0
    }

    private func announce(_ text: String, volume: Bool = false) {
        volumeFeedback = volume
        feedbackTask?.cancel()
        feedback = text
        feedbackTask = Task {
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            feedback = nil
            volumeFeedback = false
        }
    }

    private func skip(_ seconds: Double) {
        let target = min(player.duration, max(0, player.displayTime + seconds))
        announce(String(format: "%+.1f 秒 · ", target - player.displayTime) + clock(target))
        act { player.seek(to: target) }
    }

    private var volumeText: String {
        "系统音量  \(Int((routeVolume.level * 100).rounded()))%" + (routeVolume.adjustable ? "" : " · 请使用设备音量键")
    }

    private var adjustingVolume: Bool {
        if case .volume = motion { return true }
        return false
    }

    private func updateDrag(_ drag: DragGesture.Value, in size: CGSize) {
        guard canManipulate, pinch == 1, !temporarySpeed else { endMovement(); return }
        let delta = drag.translation
        if motion == nil {
            if abs(delta.width) > abs(delta.height) { motion = .seek(player.displayTime) }
            else if drag.startLocation.x < size.width / 2 { motion = .brightness(UIScreen.main.brightness) }
            else { motion = .volume(routeVolume.level) }
        }
        let amount = -delta.height / max(size.height, 1)
        switch motion {
        case .seek(let start):
            let target = min(player.duration, max(0, start + delta.width / size.width * player.duration))
            scrub = target
            announce(String(format: "%+.1f 秒 · ", target - start) + clock(target))
        case .brightness(let start):
            let value = min(1, max(0, start + amount))
            UIScreen.main.brightness = value
            let actual = UIScreen.main.brightness
            announce("亮度  \(Int((actual * 100).rounded()))%")
        case .volume(let start):
            let value = min(1, max(0, start + amount))
            if routeVolume.update(value) {
                announce(volumeText, volume: true)
            } else {
                announce(volumeText, volume: true)
            }
        case nil: break
        }
    }

    private func endMovement() {
        guard motion != nil else { return }
        motion = nil
        scrub = nil
        activity += 1
    }

    private func disconnectAudio() {
        player.cancelMenuResume()
        interruptions.cancelResume()
        if player.failure != nil { stopRecovery = true }
        if !player.isPaused, player.failure == nil { player.togglePause() }
    }

    private func interrupt(_ reason: PlaybackInterruptions.Reason) {
        player.cancelMenuResume()
        if interruptions.begin(reason, playing: !player.isPaused && !player.finished && player.failure == nil) { player.togglePause() }
    }

    private func resume(_ reason: PlaybackInterruptions.Reason, allowed: Bool) {
        if !allowed && player.failure != nil { stopRecovery = true }
        guard interruptions.end(reason, allowed: allowed), player.isPaused, !player.finished, player.failure == nil else { return }
        togglePlayback()
    }

    private func togglePlayback() {
        if player.isPaused {
            guard !interruptions.interrupted else {
                announce("音频中断中，请稍后播放")
                return
            }
            do { try AVAudioSession.sharedInstance().setActive(true) }
            catch { message = "音频设备暂不可用，请稍后点播放"; return }
        }
        player.togglePause()
    }

    private var subtitleMode: DiscPlayer.SubtitleMode {
        guard subtitlesEnabled else { return .off }
        return automaticSubtitles ? .automatic : .disc
    }

    private var subtitleEm: CGFloat { customSize.map { CGFloat($0) } ?? defaultEm }

    @ViewBuilder private var floatingPad: some View {
        if player.hasMenus, !locked, panel == nil, !player.isOpening, !player.finished,
           player.failure == nil, remoteEnabled || remote != .dot {
            FloatingRemote(page: $remote, dotBounds: $dotBounds, transport: controlsVisible ? transportHeight : 0, menu: player.menuVisible, popup: player.popupAvailable,
                           colours: player.javaTitle, enabled: remoteEnabled, delay: controlDelay, press: player.press) {
                if !player.inTopMenu {
                    if commentary != nil {
                        Button("恢复正片", action: stopCommentary)
                        if companion?.hasFilm == true {
                            Toggle("双字幕", isOn: $layout.show)
                            if layout.show { Toggle("正片置顶", isOn: $layout.upper) }
                        }
                        Button("字幕样式") { show(.pair) }
                    } else {
                        commentaryOptions
                        Button("字幕设置") { show(.subtitles) }
                    }
                    Button("音轨设置") { show(.audio) }
                }
                Toggle("悬浮遥控器", isOn: $remoteEnabled)
                    .onChange(of: remoteEnabled) { if !$1 { remote = .dot } }
            }
        }
    }

    private func show(_ next: Panel?) {
        if next == .audio || next == .subtitles { tracks = engine.availableTracks(audio: next == .audio) }
        if next == .nas { folder = ""; entries = nil }
        controls = next == nil
        panel = next
        activity += 1
    }

    private var resolution: String {
        let height = Int(player.videoSize.height)
        return height == 2160 ? "4K" : "\(height)P"
    }

    /// Status and title rows end here. Lower overlays start below them, clear of the rounded corners.
    private let belowHeader: CGFloat = 82

    private func pinned<Content: View>(_ alignment: Alignment, @ViewBuilder content: () -> Content) -> some View {
        content().clearCamera()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
            .padding(.horizontal, margin)
    }

    private var controlLayer: some View {
        ZStack(alignment: .topTrailing) {
            if !locked {
                VStack(spacing: 0) {
                    PlayerStatus(network: network).clearCamera()
                    HStack(spacing: 0) {
                        Button("返回登录页", systemImage: "arrow.left", action: returnToLogin)
                        VStack(alignment: .leading) {
                            Text(player.discTitle ?? name).font(.headline).lineLimit(1).truncationMode(.middle)
                            if player.skippedJavaMenus { Text("已跳过 Java 菜单，直接播放正片").font(.caption) }
                        }
                        Spacer(minLength: 4)
                        if !player.menuVisible {
                            Button(details ? "隐藏播放信息" : "显示播放信息", systemImage: details ? "info.circle.fill" : "info.circle") {
                                act { details.toggle() }
                            }.accessibilityIdentifier("playback.info")
                        }
                        RouteButton().frame(width: 44, height: 44)
                        Button("切换填充", systemImage: aspect == "填充" ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") {
                            act { if zoom > 1 { zoom = 1 } else { aspect = aspect == "填充" ? "适应" : "填充" } }
                        }
                        Button("设置", systemImage: "ellipsis") { show(.settings) }
                    }.clearCamera().modifier(RevealOffset(distance: -14))
                    Spacer(minLength: 0)
                    if !player.isOpening, player.duration > 0, !(player.menuVisible && !player.popupAvailable) {
                        VStack(alignment: .leading, spacing: 0) {
                            HStack(spacing: 0) {
                                Text(clock(scrub ?? player.displayTime))
                                Text("/" + clock(player.duration)).opacity(0.75)
                            }.font(.system(size: 13, weight: .medium)).monospacedDigit().clearCamera().padding(.leading, 10)
                            HStack(spacing: 8) {
                                chapterTrack().id(player.playlist).padding(.leading, 10)
                                if phone {
                                    Button("切换横竖屏", systemImage: "rectangle.landscape.rotate") { act { rotate() } }
                                } else { Button("画面比例", systemImage: "aspectratio") { show(.settings) } }
                            }.clearCamera()
                            HStack(spacing: 0) {
                                Button(player.finished ? "重播" : player.isPaused ? "播放" : "暂停", systemImage: player.finished ? "arrow.counterclockwise" : player.isPaused ? "play.fill" : "pause.fill") { act { togglePlayback() } }
                                if player.chapters.count > 1 {
                                    Button("上一章", systemImage: "backward.end.fill") { act { chapter(-1) } }
                                    Button("下一章", systemImage: "forward.end.fill") { act { chapter(1) } }
                                }
                                Spacer(minLength: 0)
                                Group {
                                    Button(rate(speed)) { show(.speed) }
                                    Button("音频") { show(.audio) }
                                    Button("字幕") { show(.subtitles) }
                                    Button(resolution) { show(.info) }
                                }.buttonStyle(TextControl())
                            }.clearCamera()
                        }
                        .modifier(RevealOffset(distance: 14))
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { transportHeight = $0 + verticalMargin }
                        .onDisappear { transportHeight = 0; scrub = nil }
                    }
                }
                .labelStyle(.iconOnly).buttonStyle(RoundButton())
                .padding(.horizontal, margin).padding(.top, 14).padding(.bottom, 6)
                .background {
                    LinearGradient(colors: [.black.opacity(0.74), .clear, .clear, .black.opacity(0.84)], startPoint: .top, endPoint: .bottom)
                        .ignoresSafeArea().allowsHitTesting(false)
                }
            }
            if locked || (!player.isOpening && !waiting) {
                Button {
                    locked.toggle()
                    activity += 1
                } label: {
                    Image(systemName: locked ? "lock.fill" : "lock.open").font(.title3).contentTransition(.symbolEffect(.replace))
                        .frame(width: 44, height: 44)
                        .background(.black.opacity(0.45), in: Circle())
                        .overlay(Circle().stroke(.white.opacity(0.35), lineWidth: 1))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(locked ? "解锁" : "锁定")
                .clearCamera(avoidingTrailing: dotBounds)
                .padding(.trailing, margin).padding(.top, belowHeader)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .foregroundStyle(.white)
    }

    @GestureState private var dragging = false
    @State private var thumbnail: CGImage?
    @GestureState private var cancellingSeek = false

    private func chapterTrack() -> some View {
        let duration = player.duration
        let time = min(duration, max(0, scrub ?? player.displayTime))
        let starts = player.chapters
        let label = starts.isEmpty ? clock(time) : "第 \(chapterIndex(at: time) + 1) 章 · \(clock(time))"
        return GeometryReader { geometry in
            let width = geometry.size.width
            let x = width * time / duration
            let height: CGFloat = 8
            let target: (CGFloat) -> Double = { min(1, max(0, $0 / max(1, width))) * duration }
            ZStack(alignment: .leading) {
                Canvas { context, size in
                    let cuts = [0.0] + starts.filter { $0 > 0 && $0 < duration } + [duration]
                    var track = Path()
                    for (start, end) in zip(cuts, cuts.dropFirst()) where end > start {
                        let left = width * start / duration
                        let span = width * (end - start) / duration
                        // Keep the cut within each chapter, even for very short clips.
                        let inset = min(1.25, span / 4)
                        let a = start == 0 ? 0 : inset
                        let b = end == duration ? 0 : inset
                        let rect = CGRect(x: left + a, y: (size.height - height) / 2,
                                          width: span - a - b, height: height)
                        track.addRoundedRect(in: rect, cornerSize: CGSize(width: 1, height: 1))
                    }
                    context.fill(track, with: .color(.white.opacity(0.38)))
                    if scrub == nil && bufferSeconds > 0 {
                        var buffered = context
                        buffered.clip(to: Path(CGRect(x: x, y: 0, width: width * bufferSeconds / duration, height: size.height)))
                        buffered.fill(track, with: .color(.white.opacity(0.45)))
                    }
                    context.clip(to: Path(CGRect(x: 0, y: 0, width: x, height: size.height)))
                    context.fill(track, with: .color(.white))
                }
                .scaleEffect(y: scrub == nil ? 5.0 / 8 : 1).motion(value: scrub == nil)
                let diameter: CGFloat = 18
                Circle().fill(.white).frame(width: diameter, height: diameter)
                    .shadow(color: .black.opacity(0.3), radius: 2)
                    .scaleEffect(scrub == nil ? 2.0 / 3 : 1).motion(value: scrub == nil)
                    .offset(x: x - diameter / 2)
                if scrub != nil {
                    let track = geometry.frame(in: .global)
                    let preview = CGRect(x: track.minX, y: track.minY - previewHeight - 18,
                                         width: width, height: previewHeight)
                    let clearance = camera.overlap(preview)
                    let left = 80 + (camera.right ? 0 : clearance)
                    let right = width - 80 - (camera.right ? clearance : 0)
                    VStack(spacing: 0) {
                        if let thumbnail, !cancellingSeek {
                            Image(decorative: thumbnail, scale: 2).resizable()
                                .frame(width: 144, height: 81)
                        }
                        Text(verbatim: cancellingSeek ? "松开取消跳转" : label).font(.footnote.weight(.semibold)).monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.75).padding(.horizontal, 8).padding(.vertical, 7)
                    }
                        .frame(maxWidth: 152)
                        .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 10))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .task(id: time) {
                            thumbnail = nil
                            guard !cancellingSeek else { return }
                            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
                            let frame = await player.preview(at: time, width: 288)
                            if !Task.isCancelled && scrub == time { thumbnail = frame }
                        }
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { previewHeight = $0 }
                        .onDisappear { previewHeight = 0; thumbnail = nil }
                        .position(x: min(max(left, x), right), y: -previewHeight / 2 - 18).allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($dragging) { _, active, _ in active = true }
                .updating($cancellingSeek) { drag, cancel, _ in
                    cancel = abs(drag.translation.height) > geometry.size.height
                }
                .onChanged { if phase == .active { scrub = target($0.location.x) } }
                .onEnded { event in
                    defer { scrub = nil }
                    guard scrub != nil, phase == .active, UIApplication.shared.applicationState == .active,
                          abs(event.translation.height) <= geometry.size.height else { return }
                    act { player.seek(to: target(event.location.x)) }
                })
        }
        .frame(height: 44)
        .onChange(of: dragging) { if !dragging { scrub = nil; activity += 1 } }
        .onDisappear { scrub = nil }
        .accessibilityRepresentation {
            Slider(value: Binding(get: { time }, set: { target in
                act { player.seek(to: target) }
            }), in: 0...duration)
            .accessibilityLabel("进度，第 \(chapterIndex(at: time) + 1) 章")
            .accessibilityIdentifier("进度")
        }
    }

    private func failureView(_ failure: PlayerFailure) -> some View {
        ContentUnavailableView {
            Label(mediaChanged ? "片源已变化" : reconnecting ? "正在恢复播放" : failure == .reading ? "读取中断" : "无法打开片源", systemImage: "opticaldisc")
        } description: {
            Text(mediaChanged ? "已停止自动续播，请返回后重新选择。" : reconnecting ? "正在检查原片和上次读取的位置" : reason(failure))
        } actions: {
            HStack {
                Button("返回") { dismiss() }.buttonStyle(.bordered)
                if !mediaChanged && (failure == .reading || failure == .cannotOpen) {
                    Button(reconnecting ? "正在重连" : "重试") {
                        Task { reconnecting = true; _ = await retry(false); reconnecting = false }
                    }.buttonStyle(.borderedProminent).disabled(reconnecting)
                }
            }
        }
        .background(.black)
    }

    private func reason(_ failure: PlayerFailure) -> String {
        switch failure {
        case .cannotOpen: "读不到完整的蓝光目录，请确认文件夹里的 BDMV 是完整的。"
        case .encrypted: "这张碟还带着加密，需要先在 NAS 上解密。"
        case .reading: "读取中断了，请检查 NAS 连接和光盘状态。"
        case .navigation: "碟里的菜单程序出错了。可以进入 BDMV › STREAM，直接播放里面的 m2ts 文件。"
        }
    }
    private static func processorSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
    }
    private func toggleControls() { controls.toggle(); activity += 1 }
    /// Waiting to rule out a second tap would delay every first one, so a double tap takes the first back.
    private func tapped(_ place: CGPoint, in size: CGSize, picture: CGSize) {
        let now = Date.now
        if canManipulate, let last = lastTap, now.timeIntervalSince(last.time) < 0.35, hypot(place.x - last.place.x, place.y - last.place.y) < 44 {
            lastTap = nil
            toggleControls()
            let fraction = place.x / size.width
            if fraction < 1.0 / 3 { skip(-jump) }
            else if fraction > 2.0 / 3 { skip(jump) }
            else {
                act { togglePlayback() }
                if !interruptions.interrupted { announce(player.isPaused ? "已暂停" : "继续播放") }
            }
            return
        }
        lastTap = (now, place)
        let point = CGPoint(x: (place.x - (size.width - picture.width) / 2) / picture.width,
                            y: (place.y - (size.height - picture.height) / 2) / picture.height)
        if !locked, player.menuVisible, !controls, CGRect(x: 0, y: 0, width: 1, height: 1).contains(point) { player.tap(point) }
        else { toggleControls() }
    }
    private func act(_ action: () -> Void) { action(); activity += 1 }
    private func chapterIndex(at time: Double) -> Int {
        player.chapters.lastIndex { $0 <= time } ?? 0
    }
    private func chapter(_ step: Int) {
        let now = chapterIndex(at: player.time + 0.5)
        player.chapter(max(0, min(now + step, player.chapters.count - 1)))
    }
    private func clock(_ seconds: Double) -> String {
        let t = max(0, Int(seconds))
        return String(format: "%02d:%02d:%02d", t / 3600, t / 60 % 60, t % 60)
    }
}

private struct RoundButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.title3).frame(width: 44, height: 44).contentShape(Rectangle()).pressed(configuration.isPressed)
    }
}

/// For menus whose buttons are too small to hit, or that want arrow keys.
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
            if let metal = video as? CAMetalLayer, bounds.width > 0 {
                metal.contentsScale = metal.drawableSize.width / bounds.width
            }
            CATransaction.commit()
        }
    }
}

private struct TextControl: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 16, weight: .medium)).lineLimit(1)
            .padding(.horizontal, 10).frame(minWidth: 48, minHeight: 44).contentShape(Rectangle())
            .pressed(configuration.isPressed)
    }
}

private struct RouteButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .white
        view.activeTintColor = .systemBlue
        return view
    }
    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}

private struct PlayerStatus: View {
    let network: String
    @State private var battery = UIDevice.current.batteryLevel
    @State private var previousMonitoring = false
    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            HStack(spacing: 9) {
                if !network.isEmpty {
                    Text(network).font(.system(size: 10)).padding(.horizontal, 6)
                        .overlay(Capsule().stroke(lineWidth: 0.7))
                }
                let level = battery
                if level >= 0 {
                    Text("\(Int((level * 100).rounded()))%")
                    Image(systemName: "battery.\(Int((level * 4).rounded()) * 25)percent").font(.body)
                }
            }
            .font(.caption).frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 12)
            .overlay(Text(context.date, format: .dateTime.hour().minute()).font(.subheadline))
            .foregroundStyle(.white.opacity(0.8)).frame(height: 20)
        }
        .onAppear {
            previousMonitoring = UIDevice.current.isBatteryMonitoringEnabled
            UIDevice.current.isBatteryMonitoringEnabled = true
            battery = UIDevice.current.batteryLevel
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryLevelDidChangeNotification)) { _ in
            battery = UIDevice.current.batteryLevel
        }
        .onDisappear { UIDevice.current.isBatteryMonitoringEnabled = previousMonitoring }
    }
}

private extension PlayerView {
    func rate(_ value: Double) -> String {
        value.formatted(.number.locale(Locale(identifier: "en_US_POSIX"))) + "X"
    }

    var dismissSwipe: some Gesture {
        DragGesture().onEnded { drag in
            if drag.translation.width > 60 && abs(drag.translation.height) < drag.translation.width { show(nil) }
        }
    }

    private func drawer(_ page: Panel) -> some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    if let parent = page.parent {
                        Button("返回", systemImage: "chevron.left") { show(parent) }
                            .labelStyle(.iconOnly).frame(width: 24, height: 44)
                    }
                    Text(page.rawValue).font(.headline).lineLimit(1).minimumScaleFactor(0.8)
                    Spacer(minLength: 4)
                    switch page {
                    case .settings: Button("高级设置", systemImage: "gearshape") { show(.advanced) }
                    case .subtitles where commentary == nil: Button("调整", systemImage: "gearshape") { show(.adjust) }
                    case .adjust: Button("重置", systemImage: "arrow.clockwise") { customSize = nil; subtitleLift = 0; offset = 0; captionStyle = .init(); bitmap = .init(); editingBitmap = false }
                    default: EmptyView()
                    }
                }.font(.subheadline).frame(height: 44).clearCamera().contentShape(Rectangle()).simultaneousGesture(dismissSwipe)
                ScrollView {
                    PlayerRows(spacing: 12) {
                        switch page {
                        case .cast: CastPanel(player: player, interruptions: $interruptions)
                        case .settings: settings
                        case .advanced: advanced
                        case .speed:
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                                ForEach([0.5, 0.75, 1, 1.25, 1.5, 1.75, 2], id: \.self) { value in
                                    Button {
                                        speed = value
                                        show(nil)
                                    } label: { Text(rate(value)).card(speed == value) }
                                }
                            }
                            Button { customSpeed = String(speed); editingSpeed = true } label: { Text("自定义倍速").card(false) }
                        case .audio, .subtitles:
                            commentaryOptions
                            if commentary == nil && !loadingCommentary { trackList(audio: page == .audio) }
                        case .pair:
                            PairEditor(layout: $layout, dragging: $draggingStyle, hasFilm: companion?.hasFilm == true)
                                .onDisappear { draggingStyle = false }
                        case .adjust: adjustments
                        case .add:
                            Button { show(.online) } label: { Text("搜索下载字幕").card(false) }
                            Button { show(.nas) } label: { Text("添加 NAS 字幕文件").card(false) }
                            Button { localPicker = true } label: { Text("从 iPhone 文件添加").card(false) }
                        case .online: OnlineSubtitles(player: player, title: player.discTitle ?? name, imported: imported)
                        case .nas: nasFiles
                        case .info:
                            if let versionFolder, let version = VideoVersion(name), !player.finished {
                                VersionPicker(client: client, folder: versionFolder, version: version, change: switchVersion)
                            }
                            Toggle("显示播放详细信息", isOn: $details)
                            playbackDetails()
                        }
                    }.padding(.horizontal, 2).padding(.bottom, 12)
                }.id(page).scrollIndicators(.hidden)
            }
            .padding(.horizontal, 18).padding(.top, 8)
            .frame(width: min(max(0, width - 32), max(320, width * 0.414)))
            .background { Color.black.opacity(0.84).ignoresSafeArea(edges: [.top, .bottom, .trailing]) }
            .opacity(liftAtDragStart == nil && !draggingStyle ? 1 : 0.2)
            .accessibilityAction(.escape) { show(page.parent) }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        }
        .buttonStyle(.plain).font(.system(size: 15)).foregroundStyle(.white).tint(.blue)
    }

    private func choices<Value: Hashable>(_ values: [Value], selected: Value, label: @escaping (Value) -> String,
                                          choose: @escaping (Value) -> Void) -> some View {
        HStack(spacing: 0) {
            ForEach(values, id: \.self) { value in
                Button { choose(value) } label: {
                    Text(label(value)).foregroundStyle(selected == value ? Color.blue : .white.opacity(0.8))
                        .frame(maxWidth: .infinity, minHeight: 46).contentShape(Rectangle())
                }.accessibilityAddTraits(selected == value ? .isSelected : [])
            }
        }.background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    var settings: some View {
        Group {
            if phone { Toggle("自动横屏", isOn: $landscape).frame(minHeight: 44) }
            Toggle("后台播放音频", isOn: $backgroundAudio).frame(minHeight: 44)
            if !player.menuVisible {
                Button { show(.cast) } label: {
                    HStack {
                        Label("DLNA 投屏", systemImage: "tv")
                        Spacer()
                        if player.castMedia == nil { Text("仅支持单文件").foregroundStyle(.secondary) }
                        else { Image(systemName: "chevron.right") }
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }.disabled(player.castMedia == nil)
            }
            Text("画面比例")
            choices(["适应","填充","4:3","16:9","21:9"], selected: aspect, label: { $0 }) { zoom = 1; aspect = $0 }
            Group {
                Toggle(isOn: $adaptsAspect) {
                    Text("自动适配画幅")
                    Text("识别片中黑边，随画幅变化缩放").font(.caption).foregroundStyle(.secondary)
                }
                Toggle(isOn: $fillsScreen) {
                    Text("接近全屏时铺满")
                    Text("最多裁掉 10% 的边缘").font(.caption).foregroundStyle(.secondary)
                }.disabled(!adaptsAspect)
                VStack(alignment: .leading, spacing: 8) {
                    Text("识别间隔")
                    Text("越短反应越快，也更费电").font(.caption).foregroundStyle(.secondary)
                    choices([0.5, 1, 2, 5], selected: lookInterval, label: { $0.formatted(.number.locale(Locale(identifier: "en_US_POSIX"))) + " 秒" }) { lookInterval = $0 }
                }.disabled(!adaptsAspect).opacity(adaptsAspect && aspect == "适应" ? 1 : 0.4)
            }.frame(minHeight: 44).disabled(aspect != "适应")
            Divider().padding(.vertical, 5)
            if player.duration > 0 && !player.inTopMenu {
                Button("从头播放", systemImage: "backward.end.fill") {
                    show(nil)
                    player.seek(to: 0)
                    if player.isPaused { togglePlayback() }
                }.frame(minHeight: 44)
            }
            if player.hasMenus {
                Toggle("悬浮遥控器", isOn: $remoteEnabled)
                HStack {
                    Button("主菜单", systemImage: "opticaldisc") { panel = nil; player.press(.topMenu) }
                    Spacer()
                    if player.popupAvailable { Button("弹出菜单") { panel = nil; player.press(.popup) }; Spacer() }
                    Button("遥控器", systemImage: "dpad") { panel = nil; remote = .full }
                }.frame(minHeight: 44)
            }
            HStack {
                Button("片源", systemImage: "folder") { panel = nil; browse() }
                Spacer()
                if hasDirectory { Button("返回目录", action: dismiss) }
            }.frame(minHeight: 44)
        }
    }

    var advanced: some View {
        Group {
            HStack {
                Text("解码方式")
                Spacer()
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    if !player.isOpening {
                        Text(engine.statistics["hwdec-current"] == "videotoolbox" ? "正在硬解码" : "正在软解码")
                    }
                }
            }.font(.subheadline).foregroundStyle(.secondary)
            HStack {
                ForEach([true, false], id: \.self) { hw in
                    Button { hardware = hw } label: {
                        VStack(spacing: 4) {
                            Text(hw ? "硬解优先" : "软解码").bold()
                            Text(hw ? "不可用时自动软解" : "兼容更多视频格式").font(.caption2).foregroundStyle(.white.opacity(0.8))
                        }.card(hw == hardware, height: 64)
                    }
                }
            }
            Divider().padding(.vertical, 5)
            Toggle("显示播放详细信息", isOn: $details)
            if details { playbackDetails(compact: true) }
            Stepper("预读窗口  \(ahead) MiB", value: $ahead, in: 0...WebDAVDiscSource.defaultAheadMiB)
            Stepper("双击快进或快退  \(Int(jump)) 秒", value: $jump, in: 1...max(1, player.duration.rounded(.up)))
            Button("恢复默认预读和跳转") { ahead = WebDAVDiscSource.defaultAheadMiB; jump = 10 }
            ForEach(["杜比视界", "杜比全景声"], id: \.self) { item in
                HStack { Text(item); Spacer(); Text("暂不支持手动切换").font(.footnote).foregroundStyle(.secondary) }.frame(minHeight: 32)
            }
        }
    }

    func playbackDetails(compact: Bool = false) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let stats = engine.statistics
            let buffer = player.remoteSource?.bufferStatus
            let bps = engine.mediaBitsPerSecond
            let fps = Double(stats["estimated-vf-fps"] ?? "")
            let sync = Double(stats["avsync"] ?? "")
            let decoder = stats["hwdec-current"] == "videotoolbox" ? "硬解码 · VideoToolbox" : "软件解码"
            let video = MPVEngine.codecName(stats["video-format"] ?? "")
            let audio = MPVEngine.codecName(stats["audio-codec-name"] ?? "")
            let frameRate = fps.map { String(format: "%.2f fps", $0) } ?? "—"
            let drift = sync.map { String(format: "%+.1f ms", $0 * 1000) } ?? "—"
            let drops = "显示丢帧  " + (stats["frame-drop-count"] ?? "—") + "    解码丢帧  " + (stats["decoder-frame-drop-count"] ?? "—")
            if compact {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: "\(Int(player.videoSize.width)) × \(Int(player.videoSize.height))  ·  \(frameRate)")
                    Text(video + "  ·  " + decoder)
                    Text(audio + "  ·  " + MPVEngine.channelName(stats["audio-out-params/hr-channels"] ?? ""))
                    Text("音画偏差  " + drift + (bps > 0 ? String(format: "  ·  %.1f Mb/s", bps / 1e6) : ""))
                    Text(drops)
                    if let buffer {
                        Text(String(format: "缓存 %.1f MiB  ·  读取 %.1f MiB/s", Double(buffer.ahead) / 1048576, buffer.bytesPerSecond / 1048576))
                    }
                }
                .font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.78)
                .accessibilityElement(children: .combine)
            } else {
                let pixel = [stats["video-params/hw-pixelformat"], stats["video-params/pixelformat"]].compactMap { $0 }.first { !$0.isEmpty }
                let depth = MPVEngine.componentDepth(stats)
                let color = [stats["video-params/primaries"]?.uppercased(), stats["video-params/gamma"]?.uppercased(), pixel, depth.map { "\($0) 位" }].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: "\(Int(player.videoSize.width)) × \(Int(player.videoSize.height)) · 原画")
                    Text(decoder)
                    Text("视频  " + video)
                    Text("音频  " + audio)
                    Text("帧率  " + frameRate)
                    Text("音画偏差  " + drift)
                    Text("音视频码率  " + (bps > 0 ? String(format: "%.2f Mb/s", bps / 1e6) : "—"))
                    Text("色彩与像素格式  " + (color.isEmpty ? "—" : color))
                    Text("音源  " + MPVEngine.channelName(stats["audio-params/hr-channels"] ?? "") + "    输出  " + MPVEngine.channelName(stats["audio-out-params/hr-channels"] ?? ""))
                    let route = AVAudioSession.sharedInstance()
                    if route.outputNumberOfChannels > 0 {
                        Text("系统输出  " + String(route.outputNumberOfChannels) + " 声道")
                    }
                    if let buffer {
                        Text(String(format: "读取  %.2f MiB/s", buffer.bytesPerSecond / 1048576))
                        Text(String(format: "连续缓存  %.2f MiB", Double(buffer.ahead) / 1048576) + (bps > 0 ? String(format: " · 约 %.1f 秒", player.bufferedDuration(bytes: buffer.ahead, bitsPerSecond: bps)) : ""))
                        Text(player.failure != nil ? "读取失败" : player.waitingForSource ? "等待数据" : "读取正常")
                    }
                    Text(drops)
                }.font(.footnote).foregroundStyle(.white).monospacedDigit()
            }
        }
    }

    func option(_ title: String, _ detail: String, _ selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle").font(.title3)
                    .foregroundStyle(selected ? Color.blue : .white.opacity(0.25))
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).lineLimit(1)
                    if !detail.isEmpty { Text(detail).lineLimit(2).font(.caption).foregroundStyle(.white.opacity(0.7)) }
                }
                Spacer(minLength: 0)
            }.padding(.horizontal, 14).card(selected, height: detail.isEmpty ? 46 : 62)
        }
    }

    @ViewBuilder func trackList(audio: Bool) -> some View {
        HStack {
            Text(audio ? "音轨列表" : "字幕列表").foregroundStyle(.secondary)
            Spacer()
            if !audio {
                Button("字幕", systemImage: "plus") { show(.add) }
                    .padding(.horizontal, 12).frame(height: 36).background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 7))
                    .accessibilityLabel("添加字幕")
            }
        }
        if audio {
            Button("按首选语言或原盘选择") {
                saveChoice(".audio", nil)
                engine.chooseTrack(audio: true, id: nil)
                tracks = engine.availableTracks(audio: true)
            }
            Picker("首选语言", selection: $audioLanguage) {
                Text("原盘").tag("")
                Text("中文").tag("zho,chi,zh")
                Text("日语").tag("jpn,ja")
                Text("英语").tag("eng,en")
            }.pickerStyle(.segmented)
            Stepper(String(format: "音频延迟  %+.2f 秒", audioDelay),
                    onIncrement: { audioDelay += 0.05 }, onDecrement: { audioDelay -= 0.05 })
            if audioDelay != 0 { Button("重置音频延迟") { audioDelay = 0 } }
        }
        if !audio {
            if subtitlesEnabled, let main = engine.primarySubtitleID, tracks.contains(where: { $0.id != main }) {
                Menu {
                    Button("关闭副字幕") { changeSecondary(nil) }
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                        if track.id != main {
                            Button(trackTitle(track, index, false)) { changeSecondary(track.id) }
                        }
                    }
                } label: {
                    HStack {
                        Text("副字幕")
                        Spacer()
                        if let index = tracks.firstIndex(where: { $0.id == engine.secondarySubtitleID }) {
                            Text(trackTitle(tracks[index], index, false)).foregroundStyle(.blue)
                        } else { Text("关闭").foregroundStyle(.secondary) }
                        Image(systemName: "chevron.up.chevron.down")
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }
            }
            option("关闭", "", !subtitlesEnabled) { choose(false, false) }
            if let added = player.addedSubtitle {
                option(added, (player.subtitleOrigin ?? "") + " 字幕", subtitlesEnabled && automaticSubtitles) { imported() }
            } else if storedSubtitle {
                Button("使用已保存的字幕") {
                    Task {
                        await player.restoreAddedSubtitle()
                        if player.addedSubtitle != nil { imported() }
                        else { message = "无法读取已保存的字幕" }
                    }
                }
            }
            if storedSubtitle || player.addedSubtitle != nil {
                Button("删除字幕副本", role: .destructive) { deleteConfirmation = true }
            }
            let language = player.matchedLanguage == "zh-Hant" ? "繁体中文" : "简体中文"
            let primary = player.addedSubtitle == nil && player.selectedCaption == nil
            option("自动匹配中文", player.matchedLanguage != nil && primary ? "外挂 · " + language : "优先使用中文字幕", subtitlesEnabled && automaticSubtitles && primary) { choose(true, true) }
            ForEach(discCaptions) { caption in
                option(caption.name, caption.language == "zh-Hant" ? "外挂 · 繁体中文" : "外挂 · 简体中文",
                       subtitlesEnabled && automaticSubtitles && player.selectedCaption == caption.id) {
                    Task {
                        do {
                            try await player.selectCaption(caption.id)
                            imported()
                        } catch is CancellationError { }
                        catch { message = "无法读取这份字幕，请重新打开字幕列表" }
                    }
                }
            }
            option("跟随原盘", "", subtitlesEnabled && !automaticSubtitles && subtitleID == nil) { choose(true, false) }
        } else if tracks.isEmpty { Text("暂未检测到音轨").foregroundStyle(.secondary) }
        ForEach(Array(tracks.enumerated()), id: \.element.id) { i, track in
            let title = trackTitle(track, i, audio)
            let selected = audio ? track.selected : subtitlesEnabled && track.selected && subtitleID == track.id
            option(title, track.detail, selected) {
                if audio { saveChoice(".audio", track.id); engine.chooseTrack(audio: true, id: track.id); show(nil) }
                else { choose(true, false, track.id) }
            }
        }
    }

    func trackTitle(_ track: MPVEngine.Track, _ index: Int, _ audio: Bool) -> String {
        let ordinal = (audio ? "音轨 " : "字幕 ") + String(index + 1)
        if track.language.isEmpty { return ordinal + " · 未标记语言" }
        return tracks.filter { $0.language == track.language }.count > 1 ? track.language + " · " + ordinal : track.language
    }

    func changeSecondary(_ id: String?) {
        engine.chooseSecondary(id)
        secondaryID = engine.secondarySubtitleID
        saveChoice(".secondary", secondaryID)
        if id != secondaryID { message = "无法加载这条副字幕" }
        tracks = engine.availableTracks(audio: false)
    }

    func imported() {
        storedSubtitle = player.hasSavedSubtitle
        player.chooseSubtitles(.automatic)
        subtitleID = nil
        engine.chooseTrack(audio: false, id: nil)
        subtitlesEnabled = true
        automaticSubtitles = true
        saveChoice(".subtitle", player.selectedCaption.map { "nas:" + $0 } ?? "manual")
        show(.subtitles)
    }

    func choose(_ enabled: Bool, _ automatic: Bool, _ id: String? = nil) {
        if !enabled || id == secondaryID { changeSecondary(nil) }
        subtitleID = id
        engine.chooseTrack(audio: false, id: id)
        if automatic { try? player.clearAddedSubtitle() }
        saveChoice(".subtitle", !enabled ? "off" : id ?? (automatic ? "auto" : "disc"))
        if enabled { automaticSubtitles = automatic }
        subtitlesEnabled = enabled
        show(nil)
    }

    var adjustments: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("偏移")
            HStack {
                Button("延迟") { offset = min(player.duration, offset + 0.1) }.buttonRepeatBehavior(.enabled).padding(10).background(.white.opacity(0.2), in: RoundedRectangle(cornerRadius: 6))
                Button { customOffset = String(format: "%.2f", offset); editingOffset = true } label: {
                    Text(String(format: "%.2f 秒", offset)).monospacedDigit().card(false, height: 38)
                }
                Button("加快") { offset = max(-player.duration, offset - 0.1) }.buttonRepeatBehavior(.enabled).padding(10).background(.white.opacity(0.2), in: RoundedRectangle(cornerRadius: 6))
            }
            if player.matchedLanguage != nil {
                Text("位置")
                Slider(value: $subtitleLift, in: 0...1, onEditingChanged: { liftAtDragStart = $0 ? subtitleLift : nil })
                    .accessibilityLabel("字幕位置")
                bounds("底部", "顶部")
                Text("字号")
                let size = Double(subtitleEm.rounded())
                let lower = min(size, Double(UIFont.preferredFont(forTextStyle: .footnote).pointSize))
                let upper = max(size, Double(UIFont.preferredFont(forTextStyle: .largeTitle).pointSize))
                Slider(value: Binding(get: { size }, set: { customSize = Int($0) }), in: lower...upper, step: 1)
                    .accessibilityLabel("字幕字号")
                bounds("最小", "最大")
                captionOptions
            } else {
                Text("图形字幕位置")
                Slider(value: $bitmap.lift, in: 0...1, onEditingChanged: { editingBitmap = $0 })
                    .accessibilityLabel("图形字幕位置").tint(.white).disabled(!subtitlesEnabled)
                bounds("原位", "顶部")
                Text("图形字幕大小")
                Slider(value: $bitmap.scale, in: 0.5...2, onEditingChanged: { editingBitmap = $0 }).accessibilityLabel("图形字幕大小").tint(.white).disabled(!subtitlesEnabled)
                bounds("50%", "200%")
                Text("松开滑块后应用，重置可恢复原盘布局").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    var captionOptions: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("字体", selection: $captionStyle.font) {
                Text("默认").tag("")
                Text("黑体").tag("Noto Sans SC")
                Text("宋体").tag("Noto Serif SC")
                Text("楷体").tag("LXGW WenKai Lite")
            }.pickerStyle(.segmented)
            swatches("文字颜色", $captionStyle.color)
            swatches("描边颜色", $captionStyle.outline)
            Text("描边粗细")
            Slider(value: $captionStyle.weight, in: 0...3).accessibilityLabel("描边粗细")
            Text("背景不透明度")
            Slider(value: $captionStyle.background, in: 0...1).accessibilityLabel("背景不透明度")
        }.tint(.white)
    }

    func swatches(_ label: String, _ selection: Binding<String>) -> some View {
        let colors: [(String, String, Color)] = [("白色","#FFFFFF",.white), ("黄色","#FDD835",.yellow),
            ("青色","#55DEFF",.cyan), ("黑色","#E6000000",.black)]
        return HStack {
            Text(label)
            Spacer()
            ForEach(colors, id: \.0) { name, value, color in
                Button { selection.wrappedValue = value } label: {
                    Circle().fill(color).frame(width: 24, height: 24)
                        .overlay(Circle().stroke(selection.wrappedValue == value ? Color.blue : .gray, lineWidth: selection.wrappedValue == value ? 3 : 1))
                        .frame(width: 40, height: 44).contentShape(Rectangle())
                }.accessibilityLabel(label + name)
            }
        }
    }

    func bounds(_ left: String, _ right: String) -> some View {
        HStack { Text(left); Spacer(); Text(right) }.font(.caption).foregroundStyle(.secondary)
    }

    var nasFiles: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !folder.isEmpty {
                Button("上一级", systemImage: "arrow.turn.up.left") {
                    let parent = folder.split(separator: "/").dropLast().joined(separator: "/")
                    folder = parent.isEmpty ? "" : parent + "/"
                }
            }
            if let entries {
                if entries.isEmpty { Text("这里没有 ASS、SSA 或 SRT 字幕").foregroundStyle(.secondary) }
                ForEach(entries) { entry in
                    Button {
                        if entry.isDirectory { folder += entry.name + "/"; return }
                        importTask = Task { @MainActor in
                            defer { importTask = nil }
                            do {
                                try await player.addSubtitle(client: client, folder: folder, entry: entry)
                                imported()
                            } catch { if Task.isCancelled { return }; message = "无法加载字幕，请选择 5 MiB 以内的 SRT、ASS 或 SSA 字幕。" }
                        }
                    } label: {
                        Label(entry.name, systemImage: entry.isDirectory ? "folder" : "captions.bubble").lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).card(false)
                    }
                }
            } else { ProgressView() }
        }
        .disabled(importTask != nil)
        .onDisappear { importTask?.cancel() }
        .task(id: folder) {
            entries = nil
            do {
                let items = try await client.list(folder)
                guard !Task.isCancelled else { return }
                entries = items.filter { $0.isDirectory || ["srt","ssa","ass"].contains(($0.name as NSString).pathExtension.lowercased()) }
                    .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            } catch { if !Task.isCancelled { entries = []; message = "无法读取 NAS 文件夹" } }
        }
    }
}

extension Animation {
    /// The one motion curve: a spring that settles without overshoot, so panels never leave the screen edge.
    static let iris = Animation.smooth(duration: 0.35)
    /// The same curve for the picture itself, slow enough to read as a camera move.
    static let irisSlow = Animation.smooth(duration: 0.8)
}

extension View {
    /// Moves with the one curve, at the full rate of the screen until it settles.
    func motion<Value: Equatable>(value: Value) -> some View {
        animation(.iris, value: value).onChange(of: value) { MotionRate.shared.hold(0.6) }
    }
}

/// Hands every step of an animation to the player, which draws the picture and subtitles itself.
private struct Glide: ViewModifier, Animatable {
    var value: Double
    let apply: (Double) -> Void
    var animatableData: Double {
        get { value }
        set { value = newValue }
    }
    func body(content: Content) -> some View {
        content.onChange(of: value, initial: true) { apply($1) }
    }
}

/// Fades the controls while their rows drift in from the nearest edge.
private struct Reveal: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        content.opacity(phase.isIdentity ? 1 : 0).environment(\.concealed, !phase.isIdentity)
    }
}

private struct RevealOffset: ViewModifier {
    let distance: CGFloat
    @Environment(\.concealed) private var concealed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content.offset(y: concealed && !reduceMotion ? distance : 0)
    }
}

private struct ConcealedKey: EnvironmentKey { static let defaultValue = false }
private extension EnvironmentValues {
    var concealed: Bool { get { self[ConcealedKey.self] } set { self[ConcealedKey.self] = newValue } }
}

extension View {
    func pressed(_ active: Bool) -> some View {
        scaleEffect(active ? 0.88 : 1).opacity(active ? 0.5 : 1).motion(value: active)
    }

    func card(_ active: Bool, height: CGFloat = 50) -> some View {
        frame(maxWidth: .infinity, minHeight: height)
            .contentShape(Rectangle()).foregroundStyle(active ? Color.blue : .white)
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(active ? Color.blue : .white.opacity(0.26), lineWidth: active ? 2 : 1))
    }
}
