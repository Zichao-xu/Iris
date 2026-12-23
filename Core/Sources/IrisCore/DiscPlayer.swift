import CIrisDisc
import CoreGraphics
import Foundation
import Observation
import QuartzCore

/// Decodes and shows what the disc hands over. Knows nothing about discs or menus.
@MainActor public protocol PlaybackEngine: AnyObject {
    var layer: CALayer { get }
    var canvasSize: CGSize { get }
    /// The stream's own clock, in seconds.
    var time: Double { get }
    var videoSize: CGSize { get }
    var statistics: [String: String] { get }
    func attach(_ session: DiscSession)
    /// Plays one file that needs no disc. The engine closes it.
    func play(file: DiscFile)
    func seek(to seconds: Double)
    var duration: Double { get }
    var hasFailed: Bool { get }
    /// Plays a stream now, or after the current one ends.
    func play(generation: UInt32, replace: Bool)
    /// The stream on screen, which can lag behind the last one asked for.
    var generation: UInt32 { get }
    func setPaused(_ paused: Bool)
    var externalSubtitleActive: Bool { get }
    /// Text layout relative to the displayed video canvas, independent of pixel density.
    func setSubtitleSize(em: Double)
    func setSubtitleInset(_ fraction: Double)
    func setTracks(audio: Int, subtitle: Int, external: URL?, delay: Double)
    /// Ends playback for good. Streams may close a little later.
    func stop()
}

public enum PlayerFailure: Equatable, Sendable {
    case cannotOpen, encrypted, reading, navigation
}

/// What an interface needs to show and control one disc, or one video file.
@MainActor @Observable public final class DiscPlayer: Identifiable {
    public private(set) var isOpening = true
    public private(set) var waitingForSource = false
    public private(set) var loadingJavaMenu = false
    public private(set) var isPaused = false
    public private(set) var menuVisible = false
    public private(set) var popupAvailable = false
    public private(set) var hasMenus = false
    public private(set) var inTopMenu = false
    /// The disc's menus need Java, so its main title plays instead.
    public private(set) var skippedJavaMenus = false
    public private(set) var title = -1
    public private(set) var playlist = -1
    public private(set) var time: Double = 0
    public private(set) var duration: Double = 0
    public private(set) var chapters: [Double] = []
    public private(set) var videoSize = CGSize(width: 16, height: 9)
    public private(set) var overlay: CGImage?
    public private(set) var failure: PlayerFailure?
    /// Goes up when a tap hit no menu button, so an interface can use it for itself.
    public private(set) var missedTaps = 0

    @ObservationIgnored public let engine: PlaybackEngine
    @ObservationIgnored private let session: DiscSession?
    @ObservationIgnored private let source: DiscSource
    @ObservationIgnored private var overlaySerial: UInt32 = 0
    @ObservationIgnored private var overlaySize = CGSize(width: 1920, height: 1080)
    public enum SubtitleMode: Sendable { case automatic, disc, off }
    public private(set) var subtitleMode: SubtitleMode = .automatic
    public private(set) var matchedLanguage: String?
    public private(set) var hasChineseTrack = false
    public private(set) var discTitle: String?
    @ObservationIgnored private var titleLookup: Task<Void, Never>?
    @ObservationIgnored private var subtitleLookup: Task<Void, Never>?
    @ObservationIgnored private var lookupPlaylist: Int?
    @ObservationIgnored private var matched: MatchedSubtitle?
    @ObservationIgnored private var tracks = (-2, -2, URL?.none, 0.0)
    @ObservationIgnored private var pausedByDisc = false
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var closed = false

    public init(source: DiscSource, engine: PlaybackEngine, language: String = "zho") {
        self.engine = engine
        self.source = source
        let session = DiscSession(source: source)
        self.session = session
        engine.attach(session)
        session.onStream = { [weak self] generation, replace in
            Task { @MainActor in
                guard let self, !self.closed else { return }
                self.engine.play(generation: generation, replace: replace)
            }
        }
        session.onChange = { [weak self] in Task { @MainActor in self?.refresh() } }
        if let remote = source as? WebDAVDiscSource {
            titleLookup = Task { [weak self] in
                let title = await remote.discTitle()
                guard !Task.isCancelled else { return }
                self?.discTitle = title
            }
        }
        session.start(language: language)
        startTicker()
    }

    public init(source: DiscSource, file: String, engine: PlaybackEngine) {
        self.engine = engine
        self.source = source
        session = nil
        Task.detached { [weak self] in
            let opened = source.open(file)
            await self?.start(opened)
        }
        startTicker()
    }

    private func start(_ file: DiscFile?) {
        guard !closed, let file else { file?.close(); failure = .reading; return }
        engine.play(file: file)
    }

    private func startTicker() {
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                self?.refresh()
            }
        }
    }

    public func press(_ key: DiscKey) { if !closed { session?.press(key) } }
    /// A point in the picture, 0...1 on each axis.
    public func tap(_ point: CGPoint) {
        guard !closed else { return }
        session?.tap(x: Int(point.x * overlaySize.width), y: Int(point.y * overlaySize.height))
    }
    public func seek(to seconds: Double) {
        guard !closed else { return }
        let target = max(0, min(seconds, duration))
        if let session { session.seek(milliseconds: Int64(target * 1000)) } else { engine.seek(to: target) }
    }
    public func chapter(_ index: Int) { if !closed { session?.chapter(index) } }
    public func togglePause() {
        isPaused.toggle()
        engine.setPaused(isPaused || pausedByDisc)
    }

    public func chooseSubtitles(_ mode: SubtitleMode) {
        subtitleMode = mode
        refresh()
    }

    private func matchSubtitles(for target: Int?) {
        guard target != lookupPlaylist else { return }
        subtitleLookup?.cancel()
        subtitleLookup = nil
        matched = nil
        matchedLanguage = nil
        lookupPlaylist = target
        guard let target, let source = source as? WebDAVDiscSource else { return }
        subtitleLookup = Task { [weak self, chapters] in
            let file = await source.subtitle(playlist: target, chapters: chapters)
            guard !Task.isCancelled, let self, !closed, lookupPlaylist == target else { return }
            matched = file
            refresh()
        }
    }

    public func close() {
        guard !closed else { return }
        closed = true
        ticker?.cancel()
        titleLookup?.cancel()
        matchSubtitles(for: nil)
        engine.stop()
        let session = session, source = source
        Task.detached { if let session { session.close() } else { source.cancel() } }
    }

    private func refresh() {
        guard !closed else { return }
        let readState = source.readState
        set(\.waitingForSource, readState == .waiting)
        if readState == .failed {
            failure = .reading
            close()
            return
        }
        if engine.videoSize.width > 0 { set(\.videoSize, engine.videoSize); set(\.isOpening, false) }
        guard let session else {
            set(\.time, engine.time)
            set(\.duration, engine.duration)
            if engine.hasFailed { set(\.failure, .reading) }
            return
        }
        let state = session.state
        set(\.loadingJavaMenu, state.java_title != 0 && state.menu_visible == 0 && isOpening)
        set(\.skippedJavaMenus, state.java_menus != 0)
        set(\.menuVisible, state.menu_visible != 0)
        set(\.popupAvailable, state.popup_available != 0)
        set(\.hasMenus, state.has_menus != 0)
        set(\.title, Int(state.title))
        set(\.missedTaps, Int(state.missed_taps))
        set(\.inTopMenu, state.title == 0)
        if playlist != Int(state.playlist) || duration != Double(state.duration_ms) / 1000 {
            playlist = Int(state.playlist)
            duration = Double(state.duration_ms) / 1000
            chapters = (0..<Int(state.chapter_count)).map { Double(session.chapterStart($0)) / 1000 }
        }
        if (state.paused_by_disc != 0) != pausedByDisc {
            pausedByDisc.toggle()
            engine.setPaused(isPaused || pausedByDisc)
        }
        let streamTime = engine.time
        let position = session.position(engine.generation, seconds: streamTime)
        let place = position.ms
        if streamTime > 0, place >= 0 { set(\.time, min(Double(place) / 1000, max(duration, 0))) }

        // A pop-up menu keeps the feature's clock. Top menus and interstitials do not.
        let feature = playlist >= 0 && !chapters.isEmpty && !inTopMenu && (!menuVisible || popupAvailable)
        set(\.hasChineseTrack, feature && state.chinese_pg_pid >= 0)
        let automatic = feature && subtitleMode == .automatic
        matchSubtitles(for: automatic ? playlist : nil)
        let pid = subtitleMode == .off ? -1 : Int(automatic && hasChineseTrack ? state.chinese_pg_pid : state.subtitle_pid)
        // Each seek starts a new stream clock. Keep the original, merged
        // subtitle timeline and translate the clock instead of editing the file.
        let file = position.playlist == playlist ? matched : nil
        let delay = file.map { $0.start + position.offset } ?? 0
        let selection = (Int(state.audio_pid), pid, file?.url, delay)
        if tracks != selection {
            tracks = selection
            engine.setTracks(audio: selection.0, subtitle: pid, external: file?.url, delay: delay)
        }
        set(\.matchedLanguage, engine.externalSubtitleActive ? file?.language : nil)
        if state.overlay_serial != overlaySerial {
            overlaySerial = state.overlay_serial
            overlay = session.overlay().flatMap(image)
            // An interactive title can paint its first menu without starting video.
            if overlay != nil { set(\.isOpening, false) }
        }
        let code = withUnsafeBytes(of: state.error) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let problem: PlayerFailure? = switch code {
        case "": nil
        case "encrypted": .encrypted
        case "read": .reading
        case "navigation": .navigation
        default: .cannotOpen
        }
        // One bad sector is not the end of a film that plays on.
        set(\.failure, problem == .reading && !isOpening ? nil : problem)
    }

    private func set<T: Equatable>(_ path: ReferenceWritableKeyPath<DiscPlayer, T>, _ value: T) {
        if self[keyPath: path] != value { self[keyPath: path] = value }
    }

    private func image(_ plane: (pixels: Data, width: Int, height: Int)) -> CGImage? {
        overlaySize = CGSize(width: plane.width, height: plane.height)
        return CGDataProvider(data: plane.pixels as CFData).flatMap {
            CGImage(width: plane.width, height: plane.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: plane.width * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue).union(.byteOrder32Little),
                    provider: $0, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
    }
}
