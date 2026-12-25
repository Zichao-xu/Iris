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
    func play(file: DiscFile, startAt: Double?)
    func seek(to seconds: Double)
    var duration: Double { get }
    var hasFailed: Bool { get }
    var atEnd: Bool { get }
    /// Plays a stream now, or after the current one ends.
    func play(generation: UInt32, replace: Bool)
    /// The stream on screen, which can lag behind the last one asked for.
    var generation: UInt32 { get }
    func setPaused(_ paused: Bool)
    var externalSubtitleActive: Bool { get }
    /// Text layout relative to the displayed video canvas, independent of pixel density.
    func setSubtitleSize(em: Double, visibleWidth: Double)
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
    public private(set) var javaTitle = false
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
    @ObservationIgnored private var session: DiscSession?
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
    @ObservationIgnored private var progress: PlaybackProgress?
    public private(set) var progressID: String?
    public var remoteSource: WebDAVDiscSource? { source as? WebDAVDiscSource }
    public enum Recovery { case ready, changed, unavailable }
    public func checkRecovery(client: WebDAVClient, path: String, file: String?) async -> Recovery {
        guard let progressID, let original = remoteSource else { return .changed }
        do {
            let candidate = WebDAVDiscSource(client: client, path: path)
            if let file {
                let items = try await client.list(path)
                guard let item = items.first(where: { $0.name == file && !$0.isDirectory }),
                      candidate.fileProgressID(file, size: item.size) == progressID else { return .changed }
            } else {
                let items = try await client.list(path + "/BDMV/STREAM")
                guard let identity = DiscIdentity(items) else { return .unavailable }
                guard identity.subtitles == progressID else { return .changed }
            }
            try Task.checkCancellation()
            return try await original.checkFailedBlock() ? .ready : .changed
        } catch WebDAVError.unauthorized { return .changed }
        catch { return .unavailable }
    }

    public private(set) var finished = false
    // At EOF the last decoded sample can precede the end of the timeline.
    public var displayTime: Double { finished ? duration : time }

    private func updateEnd() {
        guard !finished, !isOpening, !inTopMenu, !menuVisible, failure == nil,
              duration > 0, time > 0, duration - time <= 1, engine.atEnd else { return }
        progress?.finish()
        finished = true
        if !isPaused { togglePause() }
    }

    public init(source: DiscSource, engine: PlaybackEngine, language: String = "zho", rememberPosition: Bool = false) {
        if rememberPosition { progress = PlaybackProgress() }
        self.engine = engine
        self.source = source
        if rememberPosition, let remote = source as? WebDAVDiscSource {
            titleLookup = Task { [weak self] in
                let id = await remote.discProgressID()
                guard !Task.isCancelled else { return }
                self?.progressID = id
                self?.startDisc(language: language)
            }
        } else {
            startDisc(language: language)
        }
    }

    private func startDisc(language: String) {
        guard !closed else { return }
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
        session.start(language: language, resume: progressID.flatMap { progress?.lastDiscPosition($0) })
        startTicker()
    }

    private var standaloneFile: String?
    public var castMedia: CastMedia? {
        guard !closed, !isOpening, !menuVisible, failure == nil,
              let path = standaloneFile ?? session?.singleClip(playlist: playlist) else { return nil }
        return remoteSource?.castMedia(path)
    }

    public func preview(at time: Double, width: Int) async -> CGImage? {
        guard !closed, !isOpening, !menuVisible, duration > 0, time.isFinite,
              let remoteSource, width > 0, width <= 1024 else { return nil }
        let target = min(max(0, time), max(0, duration - 0.1))
        let item = playlist
        let sample: (file: String, pts: Double, fraction: Double)
        if let standaloneFile { sample = (standaloneFile, target, target / duration) }
        else if let part = session?.previewClip(playlist: item, time: target) { sample = part }
        else { return nil }
        let image = await remoteSource.preview(file: sample.file, fraction: sample.fraction, pts: sample.pts,
                                               relative: standaloneFile != nil, width: width)
        return !Task.isCancelled && !closed && playlist == item && !menuVisible ? image : nil
    }

    public init(source: DiscSource, file: String, engine: PlaybackEngine, rememberPosition: Bool = false, startAt: Double? = nil) {
        if rememberPosition { progress = PlaybackProgress() }
        self.engine = engine
        self.source = source
        standaloneFile = file
        session = nil
        Task.detached { [weak self] in
            let opened = source.open(file)
            await self?.start(opened, name: file, startAt: startAt)
        }
        startTicker()
    }

    private func start(_ file: DiscFile?, name: String, startAt: Double?) {
        guard !closed, let file else { file?.close(); failure = .reading; return }
        if progress != nil { progressID = (source as? WebDAVDiscSource)?.fileProgressID(name, size: file.size) }
        if startAt != nil { progress?.manualSeek() }
        engine.play(file: file, startAt: startAt)
    }

    /// Probe with a headless player. Neither audio nor GPU output is opened for this check.
    public func validateVersion(_ version: VideoVersion, matching original: DiscPlayer) async throws {
        guard let remoteSource else { throw WebDAVError.notFound }
        togglePause()
        let deadline = ContinuousClock.now + .seconds(remoteSource.requestTimeout)
        while isOpening || duration == 0 {
            guard !closed, failure == nil, ContinuousClock.now < deadline else { throw WebDAVError.notFound }
            try await Task.sleep(for: .milliseconds(100))
        }
        try Task.checkCancellation()
        guard !closed, !original.closed, !original.finished, original.failure == nil,
              standaloneFile == version.id, Int(videoSize.height) == version.height,
              abs(original.duration - duration) <= 1 else { throw WebDAVError.notFound }
    }

    private func startTicker() {
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                self?.refresh()
            }
        }
    }

    private var resumeOnMenu = false
    public func cancelMenuResume() { resumeOnMenu = false }
    public func press(_ key: DiscKey) {
        guard !closed else { return }
        resumeOnMenu = key == .topMenu && !inTopMenu && isPaused
        session?.press(key)
    }
    /// A point in the picture, 0...1 on each axis.
    public func tap(_ point: CGPoint) {
        guard !closed else { return }
        session?.tap(x: Int(point.x * overlaySize.width), y: Int(point.y * overlaySize.height))
    }
    public private(set) var seekRevision = 0
    private func invalidateBuffer() {
        remoteSource?.invalidateReadPosition()
        seekRevision &+= 1
    }

    public func bufferedDuration(bytes: Int, bitsPerSecond: Double) -> Double {
        guard bitsPerSecond.isFinite, bitsPerSecond > 0, bytes > 0 else { return 0 }
        return min(max(0, duration - time), 8 * Double(bytes) / bitsPerSecond)
    }

    public func seek(to seconds: Double) {
        cancelMenuResume()
        finished = false
        progress?.manualSeek()
        move(to: seconds)
    }
    private func move(to seconds: Double) {
        guard !closed else { return }
        invalidateBuffer()
        let target = max(0, min(seconds, duration))
        if let session { session.seek(milliseconds: Int64(target * 1000)) } else { engine.seek(to: target) }
    }
    public func chapter(_ index: Int) { if !closed { invalidateBuffer(); finished = false; progress?.manualSeek(); session?.chapter(index) } }
    public func togglePause() {
        cancelMenuResume()
        if finished && isPaused { seek(to: 0) }
        isPaused.toggle()
        if isPaused { progress?.flush() }
        engine.setPaused(isPaused || pausedByDisc)
    }

    public var mediaKey: String? {
        guard let progressID, session == nil || (playlist >= 0 && !inTopMenu) else { return nil }
        return progressID + "." + String(playlist)
    }
    public private(set) var selectedCaption: String?

    public func discCaptions() async -> [DiscCaption] {
        guard let source = source as? WebDAVDiscSource, session != nil, !closed, !inTopMenu else { return [] }
        return await source.captions(playlist: playlist, chapters: chapters.count)
    }

    @ObservationIgnored private var pairedURL: URL?
    public func commentaryFiles() async -> CommentaryFiles {
        guard let source = source as? WebDAVDiscSource, !closed, !inTopMenu else { return CommentaryFiles(film: nil) }
        if let matched { return CommentaryFiles(film: matched) }
        return CommentaryFiles(film: await source.subtitle(playlist: playlist, chapters: chapters, wait: false))
    }

    public func stylePair(_ files: CommentaryFiles, layout: PairLayout, delay: Double, leadDelay: Double, aspect: Double) async throws {
        guard !closed, let manual, selectedCaption != nil else { return }
        let next = try await Task.detached(priority: .userInitiated) {
            try files.render(lead: manual, layout: layout, delay: delay, leadDelay: leadDelay, aspect: aspect)
        }.value
        guard !closed, self.manual === manual, !Task.isCancelled else {
            try? FileManager.default.removeItem(at: next)
            return
        }
        let previous = pairedURL
        pairedURL = next
        refresh()
        if let previous { try? FileManager.default.removeItem(at: previous) }
    }
    public var mixedPairs: UInt32 { closed ? 0 : session?.pairs ?? 0 }
    public func mix(lead: Int = 0, bed: Int = 0, level: Double = 0) {
        guard !closed else { return }
        session?.mix(playlist, lead, bed, min(1,max(0,level)))
    }
    public func selectCaption(_ id: String) async throws {
        guard let source = source as? WebDAVDiscSource, session != nil, !closed, !inTopMenu else { throw WebDAVError.notFound }
        importSerial += 1
        let serial = importSerial, target = playlist
        let file = await source.subtitle(playlist: target, chapters: chapters, selected: id)
        guard !closed, !Task.isCancelled, target == playlist, !inTopMenu, serial == importSerial else { throw CancellationError() }
        guard let file else { throw WebDAVError.notFound }
        manual = file
        selectedCaption = id
        addedSubtitle = nil
        subtitleOrigin = nil
        chooseSubtitles(.automatic)
    }

    public private(set) var addedSubtitle: String?
    public private(set) var subtitleOrigin: String?
    @ObservationIgnored private var manual: MatchedSubtitle? { didSet { pairedURL = nil } }
    @ObservationIgnored private var importSerial = 0

    public func addSubtitle(client: WebDAVClient, folder: String, entry: SourceEntry) async throws {
        guard DiscSubtitles.Match(manual: entry) != nil else { throw WebDAVError.notFound }
        let key = mediaKey
        let (data, size) = try await client.range(client.url(folder + entry.name), 0, Int(entry.size))
        try Task.checkCancellation()
        guard size == entry.size, key == mediaKey else { throw WebDAVError.notFound }
        try installSubtitle(.init(name: entry.name, source: "NAS", data: data))
    }

    public func addSubtitle(online track: SubtitleSearch.Caption) async throws {
        let key = mediaKey
        let item = try await SubtitleSearch.download(track)
        try Task.checkCancellation()
        guard key == mediaKey else { throw WebDAVError.notFound }
        try installSubtitle(item)
    }

    public func addSubtitle(local url: URL) async throws {
        let key = mediaKey
        let item = try await Task.detached {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let cap = Int(DiscSubtitles.supportedSize.upperBound)
            guard let data = try file.read(upToCount: cap + 1), data.count <= cap else { throw WebDAVError.notFound }
            return SavedSubtitle(name: url.lastPathComponent, source: "本地", data: data)
        }.value
        try Task.checkCancellation()
        guard key == mediaKey else { throw WebDAVError.notFound }
        try installSubtitle(item)
    }

    private func installSubtitle(_ item: SavedSubtitle) throws {
        guard !closed else { throw CancellationError() }
        let file = try item.prepare()
        if let key = mediaKey { try item.save(to: SavedSubtitle.location(key)) }
        importSerial += 1
        manual = file
        selectedCaption = nil
        addedSubtitle = item.name
        subtitleOrigin = item.source
        chooseSubtitles(.automatic)
    }

    public var hasSavedSubtitle: Bool {
        guard let key = mediaKey else { return false }
        return FileManager.default.fileExists(atPath: SavedSubtitle.location(key).path)
    }

    public func restoreAddedSubtitle() async {
        guard let key = mediaKey, addedSubtitle == nil else { return }
        let serial = importSerial
        let saved = await Task.detached { () -> (SavedSubtitle, MatchedSubtitle)? in
            guard let item = try? SavedSubtitle.read(SavedSubtitle.location(key)),
                  let file = try? item.prepare() else { return nil }
            return (item, file)
        }.value
        guard let (item, file) = saved, !closed, !Task.isCancelled, key == mediaKey, serial == importSerial else { return }
        manual = file
        selectedCaption = nil
        addedSubtitle = item.name
        subtitleOrigin = item.source
        refresh()
    }

    public func clearAddedSubtitle(delete: Bool = false) throws {
        if delete, let key = mediaKey {
            let url = SavedSubtitle.location(key)
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        }
        importSerial += 1
        manual = nil
        selectedCaption = nil
        addedSubtitle = nil
        subtitleOrigin = nil
        refresh()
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
        progress?.flush()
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
            let url = subtitleMode == .automatic ? manual?.url : nil
            if tracks.2 != url {
                tracks.2 = url
                engine.setTracks(audio: -1, subtitle: -1, external: url, delay: 0)
            }
            set(\.matchedLanguage, engine.externalSubtitleActive ? manual?.language : nil)
            set(\.time, engine.time)
            set(\.duration, engine.duration)
            if engine.hasFailed { failure = .reading; close(); return }
            if !isOpening, failure == nil, let progressID,
               let target = progress?.sample(id: progressID, time: time, duration: duration) {
                move(to: target)
            }
            updateEnd()
            return
        }
        let state = session.state
        set(\.loadingJavaMenu, state.java_title != 0 && state.menu_visible == 0 && isOpening)
        set(\.skippedJavaMenus, state.java_menus != 0)
        set(\.menuVisible, state.menu_visible != 0)
        set(\.popupAvailable, state.popup_available != 0)
        set(\.javaTitle, state.java_title != 0)
        set(\.hasMenus, state.has_menus != 0)
        set(\.title, Int(state.title))
        set(\.missedTaps, Int(state.missed_taps))
        set(\.inTopMenu, state.title == 0)
        // Resume the menu stream only once navigation succeeds. Never seek the finished feature.
        if resumeOnMenu && inTopMenu {
            resumeOnMenu = false
            finished = false
            if isPaused { togglePause() }
        }
        if playlist != Int(state.playlist) || duration != Double(state.duration_ms) / 1000 {
            if playlist != Int(state.playlist) { finished = false; importSerial += 1; selectedCaption = nil; manual = nil; addedSubtitle = nil; subtitleOrigin = nil }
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
        if !isOpening, !inTopMenu, (!menuVisible || popupAvailable), position.playlist == playlist,
           position.mark.title == state.title, streamTime > 0, place >= 0, let progressID {
            progress?.recordDisc(progressID, mark: position.mark, time: time, duration: duration)
        }
        set(\.hasChineseTrack, feature && state.chinese_pg_pid >= 0)
        let automatic = feature && subtitleMode == .automatic
        matchSubtitles(for: automatic && manual == nil ? playlist : nil)
        let pid = subtitleMode == .off ? -1 : Int(automatic && hasChineseTrack ? state.chinese_pg_pid : state.subtitle_pid)
        // Each seek starts a new stream clock. Keep the original, merged
        // subtitle timeline and translate the clock instead of editing the file.
        let file = position.playlist == playlist && automatic ? (manual ?? matched) : nil
        let delay = file.map { $0.start + position.offset } ?? 0
        let path = file == nil ? nil : pairedURL ?? file?.url
        let selection = (Int(state.audio_pid), pid, path, delay)
        if tracks != selection {
            tracks = selection
            engine.setTracks(audio: selection.0, subtitle: pid, external: path, delay: delay)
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
        updateEnd()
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
