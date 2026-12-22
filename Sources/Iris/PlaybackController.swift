import AppKit
import CVLCBridge
import Foundation

struct PlaybackFailure: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// The disc is AACS-encrypted and no working backend is installed.
        case decryptionBackendMissing
        /// MakeMKV is installed but could not unlock the disc (expired beta key,
        /// unknown disc, …).
        case decryptionBackendInactive
        /// MakeMKV is installed but Gatekeeper blocks it (quarantined download).
        case decryptionBackendBlocked
        case openFailed
    }

    let kind: Kind
    let title: String
    let detail: String

    static var decryption: PlaybackFailure {
        if BackendLocator.isMakeMKVQuarantined {
            return PlaybackFailure(
                kind: .decryptionBackendBlocked,
                title: "MakeMKV 被 macOS 拦截",
                detail: "MakeMKV 官方安装包没有经过 Apple 公证，从浏览器下载后会带着隔离标记，macOS 因此拒绝运行它(“Apple 无法验证 MakeMKV”)。点“允许 MakeMKV”移除隔离标记即可，效果等同于在“隐私与安全性”里点“仍要打开”。"
            )
        }
        return BackendLocator.makeMKVLibrary != nil
            ? PlaybackFailure(
                kind: .decryptionBackendInactive,
                title: "MakeMKV 无法解密这张光盘",
                detail: "已找到 MakeMKV,但它未能解开 AACS。常见原因：① 从未在 MakeMKV 里同意开始试用或输入激活码——打开 MakeMKV 读一次这张光盘并确认；② MakeMKV 窗口还开着，它会独占光驱、卸载光盘——确认后退出 MakeMKV,再点“重新检测”。"
            )
            : PlaybackFailure(
                kind: .decryptionBackendMissing,
                title: "需要 AACS 解密后端",
                detail: "这张光盘使用 AACS 加密。请安装并激活 MakeMKV(Iris 会自动发现它),然后点“重新检测”。"
            )
    }
}

@MainActor
final class PlaybackController: ObservableObject {
    enum Navigation: Int, Sendable {
        case activate = 0
        case up = 1
        case down = 2
        case left = 3
        case right = 4
        case popup = 5
    }

    @Published private(set) var status = "正在初始化播放器…"
    @Published private(set) var isPlaying = false
    @Published private(set) var isSessionActive = false
    @Published private(set) var timeline = PlaybackSnapshot.idle
    @Published private(set) var isMainFeatureActive = false
    @Published private(set) var currentTimeMilliseconds: Int64 = 0
    @Published private(set) var currentDurationMilliseconds: Int64 = 0
    @Published private(set) var volume: Double = 1
    @Published private(set) var isMuted = false
    @Published private(set) var isFullScreen = false
    @Published private(set) var failure: PlaybackFailure?
    /// The disc is opening and has not produced playback yet.
    @Published private(set) var isOpening = false
    private let commands: VLCCommandActor
    private let videoView: NSView
    private var stateMonitor: Task<Void, Never>?
    private var expectedMainDurationMilliseconds: Int64 = 0
    private var currentDisc: DiscVolume?
    private var lastPlayerState: Int32 = 0

    init() {
        let vlcRoot = Self.vlcRoot
        let hasDecryptionBackend = BackendLocator.prepareMakeMKVIntegration()
        videoView = VLCVideoHostView()
        commands = VLCCommandActor(pluginPath: vlcRoot.appending(path: "plugins").path)

        let commands = self.commands
        Task { [weak self] in
            guard let self else { return }
            if await commands.isReady() {
                self.status = hasDecryptionBackend
                    ? "播放器和解密后端已就绪"
                    : "播放器已就绪，部分光盘需要解密后端"
            } else {
                self.status = "无法初始化播放器"
            }
        }
    }

    isolated deinit {
        stateMonitor?.cancel()
    }

    func persistentVideoView() -> NSView {
        attachPersistentVideoView()
        return videoView
    }

    func attachPersistentVideoView() {
        let commands = self.commands
        Task { [weak self] in
            guard
                let self,
                let address = await commands.bridgeAddress(),
                let bridge = OpaquePointer(bitPattern: address)
            else { return }

            // libVLC's macOS video output is backed by AppKit. Attaching its
            // NSView must happen on the main thread or the decoder can run
            // normally while the view remains permanently black.
            let pointer = Unmanaged.passUnretained(self.videoView).toOpaque()
            vlcbridge_set_video_view(bridge, pointer)
        }
    }

    func play(disc: DiscVolume) {
        stateMonitor?.cancel()
        currentDisc = disc
        failure = nil

        // libVLC cannot open an AACS disc without a backend and only reports
        // "Ended", which used to leave a black surface with a dead play button.
        // Fail fast with an actionable explanation instead.
        if disc.info.needsDecryptionBackend {
            isPlaying = false
            isSessionActive = false
            failure = .decryption
            status = failure?.title ?? ""
            return
        }

        attachPersistentVideoView()
        isPlaying = true
        isSessionActive = true
        isOpening = true
        status = "正在打开光盘菜单…"
        expectedMainDurationMilliseconds = Int64(disc.info.mainDuration * 1000)
        timeline = .idle
        isMainFeatureActive = false
        currentTimeMilliseconds = 0
        currentDurationMilliseconds = 0
        lastPlayerState = 1

        let commands = self.commands
        let discPath = disc.mountURL.path
        Task { [weak self] in
            // Start the interactive disc first. Adding an ASS slave while the
            // Blu-ray menu demuxer and macOS vout are both initializing can
            // leave libVLC decoding behind a permanently black surface.
            let outcome = await commands.play(discPath: discPath)
            guard let self else { return }
            // Some libbluray menu transitions return a non-zero play result
            // even though the media player continues opening and produces a
            // video output. Trust the state monitor instead of covering that
            // live output with the idle preview again.
            if outcome.result != 0 {
                self.status = "正在打开光盘菜单…"
            }
            self.startStateMonitor()
        }
    }

    /// The disc that the current (or last failed) session belongs to.
    var activeDiscID: DiscVolume.ID? { currentDisc?.id }

    func stop() {
        stateMonitor?.cancel()
        lastPlayerState = 5
        isOpening = false
        isPlaying = false
        isSessionActive = false
        timeline = .idle
        isMainFeatureActive = false
        currentTimeMilliseconds = 0
        currentDurationMilliseconds = 0
        status = "已停止"
        let commands = self.commands
        Task { await commands.stop() }
    }

    /// Clears a failed or finished session so the disc can be opened again.
    func dismissFailure() {
        failure = nil
        status = "已就绪"
    }

    /// Caption visibility is a video-output setting, not a subtitle parser.
    func setDiscCaptionsHidden(_ hidden: Bool) {
        let commands = self.commands
        Task { await commands.setDiscCaptionsHidden(hidden) }
    }

    func togglePause() {
        // Pausing an ended, stopped or failed player is a no-op in libVLC, so
        // the play button reopens the disc instead.
        if failure != nil || !isSessionActive || [0, 5, 6, 7].contains(lastPlayerState) {
            if let currentDisc { play(disc: currentDisc) }
            return
        }
        isPlaying.toggle()
        timeline = PlaybackSnapshot(timeMilliseconds: timeline.time(at: ProcessInfo.processInfo.systemUptime),
            sampledAt: ProcessInfo.processInfo.systemUptime, isPlaying: isPlaying, isContent: timeline.isContent,
            titleIndex: timeline.titleIndex, durationMilliseconds: timeline.durationMilliseconds, framesPerSecond: timeline.framesPerSecond)
        status = isPlaying ? "正在播放…" : "已暂停"
        let commands = self.commands
        Task { await commands.togglePause() }
    }

    func navigate(_ navigation: Navigation) {
        let commands = self.commands
        Task { await commands.navigate(navigation.rawValue) }
    }

    func seek(by seconds: Double) {
        guard isMainFeatureActive else { return }
        seek(to: Double(currentTimeMilliseconds) / 1000 + seconds)
    }

    func seek(to seconds: Double) {
        guard isMainFeatureActive else { return }
        let upper = max(Int64(0), currentDurationMilliseconds - 500)
        let target = min(upper, max(Int64(0), Int64(seconds * 1000)))
        currentTimeMilliseconds = target
        timeline = PlaybackSnapshot(timeMilliseconds: target, sampledAt: ProcessInfo.processInfo.systemUptime,
            isPlaying: isPlaying, isContent: isMainFeatureActive, titleIndex: timeline.titleIndex, durationMilliseconds: currentDurationMilliseconds)
        let commands = self.commands
        Task { await commands.setPlaybackTime(milliseconds: target) }
    }

    func previousChapter() {
        guard isMainFeatureActive else { return }
        let commands = self.commands
        Task { await commands.previousChapter() }
    }

    func nextChapter() {
        guard isMainFeatureActive else { return }
        let commands = self.commands
        Task { await commands.nextChapter() }
    }

    func setVolume(_ newValue: Double) {
        volume = min(1.25, max(0, newValue))
        let commands = self.commands
        let value = Int32((volume * 100).rounded())
        Task { await commands.setVolume(value) }
    }

    func toggleMute() {
        isMuted.toggle()
        let commands = self.commands
        Task { await commands.toggleMute() }
    }

    func toggleFullScreen() {
        NSApp.keyWindow?.toggleFullScreen(nil)
    }

    func didEnterFullScreen() {
        isFullScreen = true
    }

    func didExitFullScreen() {
        isFullScreen = false
    }

    func leftArrowAction() {
        isMainFeatureActive ? seek(by: -10) : navigate(.left)
    }

    func rightArrowAction() {
        isMainFeatureActive ? seek(by: 10) : navigate(.right)
    }

    private func startStateMonitor() {
        stateMonitor?.cancel()
        let commands = self.commands
        stateMonitor = Task { [weak self] in
            var reachedPlayback = false
            var terminalPolls = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(150))
                guard let self else { return }
                let state = await commands.playerState()
                self.lastPlayerState = state
                terminalPolls = (state == 5 || state == 6) ? terminalPolls + 1 : 0
                switch state {
                case 1:
                    self.status = "正在打开光盘菜单…"
                case 2:
                    self.status = "正在缓冲光盘菜单…"
                case 3:
                    reachedPlayback = true
                    self.isOpening = false
                    self.isPlaying = true
                    let length = await commands.playbackLengthMilliseconds()
                    let isMainFeature = self.isMainFeature(lengthMilliseconds: length)
                    self.isMainFeatureActive = isMainFeature
                    self.currentDurationMilliseconds = max(0, length)
                    self.currentTimeMilliseconds = max(0, await commands.playbackTimeMilliseconds())
                    let audio = await commands.audioState()
                    self.volume = Double(audio.volume) / 100
                    self.isMuted = audio.muted
                    self.status = isMainFeature ? "正在播放正片" : "正在播放光盘菜单"
                    let title = await commands.titleIndex()
                    // Track metadata is stable within one title. Avoid rebuilding
                    // its description array on every clock sample.
                    let frameRate = self.timeline.titleIndex != title || self.timeline.durationMilliseconds != length
                        ? await commands.frameRate() : self.timeline.framesPerSecond
                    self.timeline = PlaybackSnapshot(timeMilliseconds: self.currentTimeMilliseconds,
                        sampledAt: ProcessInfo.processInfo.systemUptime, isPlaying: true,
                        isContent: isMainFeature, titleIndex: title, durationMilliseconds: length, framesPerSecond: frameRate)
                case 4:
                    self.isPlaying = false
                    self.status = "已暂停"
                    self.timeline = self.timeline.paused(at: await commands.playbackTimeMilliseconds())
                case 5, 6:
                    self.isPlaying = false
                    self.isMainFeatureActive = false
                    self.timeline = .idle
                    // Never reaching Playing means the input could not be
                    // opened at all; libVLC reports that as Ended, not Error.
                    if !reachedPlayback, terminalPolls >= 4 {
                        await self.failSession(log: commands.logErrors())
                        return
                    }
                    // Blu-ray Java/HDMV menus can briefly transition through
                    // Ended or Stopped while switching menu clips. Keep the
                    // video surface exposed until the user explicitly stops.
                case 7:
                    await self.failSession(log: commands.logErrors())
                    return
                default:
                    break
                }
            }
        }
    }

    private func failSession(log: String) {
        isOpening = false
        isPlaying = false
        isSessionActive = false
        timeline = .idle
        isMainFeatureActive = false
        currentTimeMilliseconds = 0
        currentDurationMilliseconds = 0
        if log.localizedCaseInsensitiveContains("AACS") || log.localizedCaseInsensitiveContains("BD+") {
            failure = .decryption
        } else {
            failure = PlaybackFailure(
                kind: .openFailed,
                title: "无法打开蓝光菜单",
                detail: log.isEmpty ? "libVLC 未能打开这张光盘。" : log
            )
        }
        status = failure?.title ?? "播放失败"
    }

    private func isMainFeature(lengthMilliseconds: Int64) -> Bool {
        guard lengthMilliseconds > 20 * 60 * 1000 else { return false }
        guard expectedMainDurationMilliseconds > 0 else { return true }
        let tolerance = max(Int64(3_000), expectedMainDurationMilliseconds / 100)
        return abs(lengthMilliseconds - expectedMainDurationMilliseconds) <= tolerance
    }

    private static var vlcRoot: URL {
        if let resourceURL = Bundle.main.resourceURL {
            let bundled = resourceURL.appending(path: "VLC")
            if FileManager.default.fileExists(atPath: bundled.path) {
                return bundled
            }
        }
        if let configured = ProcessInfo.processInfo.environment["IRIS_VLC_ROOT"],
           !configured.isEmpty {
            return URL(fileURLWithPath: configured)
        }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appending(path: "Dependencies/VLC")
    }
}
