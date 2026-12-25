import IrisCore
import Libmpv
import QuartzCore

/// libmpv drawing into a Metal layer, fed by the disc core through a stream callback.
@MainActor public final class MPVEngine: PlaybackEngine {
    private let metalLayer = VideoLayer()
    public var layer: CALayer { metalLayer }
    public let canvasSize: CGSize
    public private(set) var generation: UInt32 = 0
    nonisolated(unsafe) private let mpv: OpaquePointer
    private var session: DiscSession?     // mpv keeps only a pointer to it
    private var pending: UInt32 = 0
    nonisolated(unsafe) private var file: DiscFile?      // set before mpv is told to open it
    public private(set) var hasFailed = false
    private var tracks = (audio: -1, subtitle: -1)
    private var stopped = false
    private var external: URL?
    private var prepared: URL?
    private var wrapping: Task<Void, Never>?
    private var loadedSubtitle: URL?
    public var externalSubtitleActive: Bool { ready && loadedSubtitle != nil }
    public struct Track: Identifiable {
        public let id: String
        public let pid: Int?
        public let stereoPCM: Bool
        public let language: String
        public let detail: String
        public let selected: Bool
    }
    private var preferredLanguage = ""
    public func preferAudio(_ language: String) {
        preferredLanguage = language
        selectTracks()
    }
    private var audioChoice: String?
    private var subtitleChoice: String?
    private var secondaryChoice: String?
    public var primarySubtitleID: String? {
        let value = string("sid")
        return Int(value) == nil ? nil : value
    }
    public var secondarySubtitleID: String? {
        let value = string("secondary-sid")
        return Int(value) == nil ? nil : value
    }
    public func chooseSecondary(_ id: String?) {
        secondaryChoice = id
        selectTracks()
    }
    private var adjustment = 0.0
    static func languageCode(_ raw: String) -> String {
        let code = raw.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? ""
        return ["jpn":"ja", "zho":"zh", "chi":"zh", "eng":"en", "kor":"ko", "fre":"fr", "fra":"fr", "ger":"de", "deu":"de", "und":"", "zxx":"" ][code] ?? code
    }

    public func availableTracks(audio: Bool) -> [Track] {
        let kind = audio ? "audio" : "sub"
        let discDefault = session.map { audio ? Int($0.state.audio_pid) : Int($0.state.subtitle_pid) } ?? -1
        let indices = 0..<(Int(string("track-list/count")) ?? 0)
        // A Blu-ray TrueHD PID can expose an additional AC-3 compatibility stream.
        var trueHD: [Int: String] = [:]
        if audio {
            for index in indices {
                let base = "track-list/\(index)/"
                if string(base+"codec") == "truehd", let pid = Int(string(base+"src-id")), pid > 0 {
                    trueHD[pid] = string(base+"lang")
                }
            }
        }
        return indices.compactMap { index in
            let base = "track-list/\(index)/"
            guard string(base+"type") == kind, !flag(base+"external") else { return nil }
            let id = string(base+"id")
            let pid = Int(string(base+"src-id"))
            let companion = string(base+"codec") == "ac3" ? pid.flatMap { trueHD[$0] } : nil
            let raw = string(base+"lang")
            let lang = Self.languageCode(raw.isEmpty ? companion ?? "" : raw)
            let title = Locale(identifier: "zh_CN").localizedString(forLanguageCode: lang)
            let codec = Self.codecName(string(base+"codec"))
            let channels = string(base+"demux-channel-count")
            let layout = string(base+"demux-channels")
            let audioDescription = !layout.isEmpty ? Self.channelName(layout) : channels.isEmpty ? "" : channels + " 声道"
            let original = discDefault > 0 && pid == discDefault && companion == nil
            let detail = [codec, companion == nil ? "" : "兼容音轨", string(base+"title"), audio ? audioDescription : "",
                          original ? "原盘默认" : flag(base+"default") ? "默认" : "", audio ? "" : "内嵌"].filter { !$0.isEmpty }.joined(separator: " · ")
            return Track(id: id, pid: pid, stereoPCM: string(base+"codec") == "pcm_bluray" && (channels.isEmpty || channels == "2" || layout == "stereo"), language: lang.isEmpty || title == lang ? "" : title ?? "", detail: detail, selected: flag(base+"selected"))
        }
    }
    public static func componentDepth(_ stats: [String: String]) -> Int? {
        if let depth = Int(stats["video-params/plane-depth"] ?? ""), depth > 0 { return depth }
        for key in ["video-params/hw-pixelformat", "video-params/pixelformat"] {
            guard var format = stats[key] else { continue }
            if format.hasSuffix("le") || format.hasSuffix("be") { format.removeLast(2) }
            switch format {
            case "yuv420p", "yuv422p", "yuv444p", "nv12", "nv21", "yuvj420p": return 8
            case "yuv420p10", "yuv422p10", "yuv444p10", "p010": return 10
            case "yuv420p12", "yuv422p12", "yuv444p12", "p012": return 12
            default: continue
            }
        }
        return nil
    }

    public static func codecName(_ name: String) -> String {
        switch name.lowercased() {
        case "h264": "H.264 / AVC"
        case "hevc": "H.265 / HEVC"
        case "mpeg2video": "MPEG-2"
        case "vc1": "VC-1"
        case "hdmv_pgs_subtitle": "PGS"
        case "pcm_bluray": "LPCM"
        case "truehd": "Dolby TrueHD"
        case "ac3": "Dolby Digital · AC-3"
        case "eac3": "Dolby Digital Plus · E-AC-3"
        case "": "—"
        default: name.uppercased()
        }
    }

    public static func channelName(_ name: String) -> String {
        switch name {
        case "mono": "单声道"
        case "stereo": "立体声"
        case "5.1(side)": "5.1（侧环绕）"
        case "5.0(side)": "5.0（侧环绕）"
        case "7.1(wide)": "7.1（前置宽声道）"
        case "7.1(wide-side)": "7.1（宽声道与侧环绕）"
        case "": "—"
        default: name
        }
    }
    public func chooseTrack(audio: Bool, id: String?) {
        if audio { audioChoice = id } else { subtitleChoice = id }
        selectTracks()
    }
    public func setOffset(_ value: Double) {
        adjustment = value
        setDelay(loadedSubtitle == nil ? 0 : subtitleDelay)
    }
    public var mediaBitsPerSecond: Double { double("video-bitrate") + double("audio-bitrate") }
    public func setAudioDelay(_ seconds: Double) {
        mpv_set_property_string(mpv, "audio-delay", String(seconds))
    }
    public func setZoom(_ scale: Double) {
        glide("video-zoom", log2(scale))
    }
    /// Animations call this for every frame, so it must not wait for the player.
    private func glide(_ name: String, _ value: Double) {
        var value = value
        // mpv redraws a playing film only when the next film frame is due, 24 times a second.
        // While something moves it follows the display instead, up to 120 times, and drops back to save power.
        if settling == nil {
            #if os(iOS)
            MotionRate.shared.refreshed = { [weak self] in self?.refreshed(rate: $0) }
            metalLayer.pace(true)
            #endif
            mpv_set_property_string(mpv, "video-sync", "display-vdrop")
            motion = (CACurrentMediaTime(), 0)
        }
        motion.steps += 1
        MotionRate.shared.hold(0.3)
        mpv_set_property_async(mpv, 0, name, MPV_FORMAT_DOUBLE, &value)
        settling?.cancel()
        settling = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            guard let self else { return }
            settling = nil
            if log { print("glide", "steps/s=\(Int(Double(motion.steps) / max(0.001, CACurrentMediaTime() - 0.2 - motion.start)))", "refresh=\(displayRate)", ["frame-drop-count", "mistimed-frame-count", "vsync-ratio", "estimated-display-fps", "avsync"].map { "\($0)=\(self.string($0))" }) }
            mpv_set_property_string(mpv, "video-sync", "audio")
            metalLayer.pace(false)
            MotionRate.shared.refreshed = nil
        }
    }
    private func refreshed(rate: Double) {
        if rate != displayRate {
            displayRate = rate
            var value = rate
            mpv_set_property_async(mpv, 0, "display-fps-override", MPV_FORMAT_DOUBLE, &value)
        }
        metalLayer.refresh()
    }
    private var displayRate = 60.0
    private var motion = (start: 0.0, steps: 0)
    private var settling: Task<Void, Never>?
    private let log: Bool

    /// Disc graphics may sit inside the bars and grow with the picture.
    public var graphicSubtitleActive: Bool {
        loadedSubtitle == nil && string("current-tracks/sub/codec") == "hdmv_pgs_subtitle"
    }

    /// Looks for black bars in the frame on screen, without subtitles. Runs off the main thread.
    public func sampleBars() async -> BlackBars.Sample? {
        // Reading a frame back holds up drawing, which would show as a stutter in the motion.
        guard ready, !stopped, settling == nil else { return nil }
        let start = ContinuousClock.now
        let sample = await Task.detached(priority: .utility) { [self] in grabBars() }.value
        if log { print("bars", ContinuousClock.now - start, sample.map { "\($0)" } ?? "black") }
        return sample
    }

    private nonisolated func grabBars() -> BlackBars.Sample? {
        let words: [UnsafeMutablePointer<CChar>?] = [strdup("screenshot-raw"), strdup("video")]
        defer { words.forEach { free($0) } }
        var arguments = words.map { word in
            var node = mpv_node()
            node.format = MPV_FORMAT_STRING
            node.u.string = word
            return node
        }
        var result = mpv_node()
        let status = arguments.withUnsafeMutableBufferPointer { values in
            var list = mpv_node_list(num: Int32(values.count), values: values.baseAddress, keys: nil)
            return withUnsafeMutablePointer(to: &list) { list in
                var command = mpv_node()
                command.format = MPV_FORMAT_NODE_ARRAY
                command.u.list = list
                return mpv_command_node(mpv, &command, &result)
            }
        }
        guard status >= 0 else { return nil }
        defer { mpv_free_node_contents(&result) }
        guard result.format == MPV_FORMAT_NODE_MAP, let map = result.u.list?.pointee else { return nil }
        var numbers: [String: Int] = [:], pixels: UnsafeRawPointer?, size = 0
        for index in 0..<Int(map.num) {
            let key = String(cString: map.keys[index]!), node = map.values[index]
            if node.format == MPV_FORMAT_INT64 { numbers[key] = Int(node.u.int64) }
            if key == "data", node.format == MPV_FORMAT_BYTE_ARRAY, let data = node.u.ba {
                pixels = UnsafeRawPointer(data.pointee.data); size = data.pointee.size
            }
        }
        guard let pixels, let width = numbers["w"], let height = numbers["h"], let stride = numbers["stride"],
              size >= stride * height else { return nil }
        return BlackBars.sample(pixels, width: width, height: height, stride: stride)
    }
    public var gain: Double {
        get { double("volume") / 100 }
        set { mpv_set_property_string(mpv, "volume", String(100 * newValue)) }
    }
    public func setSpeed(_ speed: Double) -> Bool {
        guard speed.isFinite, speed > 0 else { return false }
        let previous = double("speed")
        guard mpv_set_property_string(mpv, "speed", String(speed)) >= 0 else { return false }
        guard abs(double("speed") - speed) <= speed * 0.00001 else {
            mpv_set_property_string(mpv, "speed", String(previous))
            return false
        }
        return true
    }
    public var decodedChannels: Int { Int(string("audio-params/channel-count")) ?? 0 }

    // Offer only layouts the route can carry. Never synthesize surround channels.
    public nonisolated static func outputChannels(source: Int, maximum: Int) -> Int? {
        guard source > 0, maximum > 0 else { return nil }
        if source >= 8 && maximum >= 8 { return 8 }
        if source >= 6 && maximum >= 6 { return 6 }
        return min(2, maximum)
    }

    private var preferredChannels: Int?
    @discardableResult public func requestChannels(_ count: Int) -> Bool {
        guard !stopped else { return false }
        if preferredChannels == count { return true }
        let layouts: String
        switch count {
        case 8: layouts = "7.1,5.1(side),5.1,stereo"
        case 6: layouts = "5.1(side),5.1,stereo"
        case 1, 2:
            if preferredChannels == nil { return true }
            layouts = "auto-safe"
        default: return false
        }
        guard mpv_set_property_string(mpv, "audio-channels", layouts) >= 0 else { return false }
        preferredChannels = count
        return true
    }

    public func setHardware(_ enabled: Bool) -> Bool {
        mpv_set_property_string(mpv, "hwdec", enabled ? "videotoolbox" : "no") >= 0
    }
    /// iOS takes the hardware decoder away in the background. Left alone, mpv fails a few frames and stays on software.
    /// Changing the choice makes mpv open a new decoder and return to the frame on screen.
    public func reopenHardware() {
        guard !stopped, string("hwdec") == "videotoolbox" else { return }
        _ = setHardware(false)
        _ = setHardware(true)
    }
    // Keep the Metal drawable stable even when rotation happens on a paused frame.
    // Crop only at the window boundary so a later resize can reveal the full picture.
    public static func presentation(_ mode: String, source: CGSize, canvas: CGSize, window: CGSize)
        -> (surface: CGSize, picture: CGSize) {
        guard [source, canvas, window].allSatisfy({ $0.width > 0 && $0.height > 0 && $0.width.isFinite && $0.height.isFinite })
        else { return (.zero, .zero) }
        let scale = displayScale(mode, source: source, canvas: canvas)
        let fit = min(canvas.width / source.width, canvas.height / source.height)
        let width = source.width * fit * scale.width, height = source.height * fit * scale.height
        let x = window.width / width, y = window.height / height
        let factor = mode == "填充" ? max(x, y) : min(x, y)
        return (CGSize(width: canvas.width * factor, height: canvas.height * factor),
                CGSize(width: width * factor, height: height * factor))
    }

    public func setAspect(_ ratio: String, source: CGSize) {
        let scale = Self.displayScale(ratio, source: source, canvas: canvasSize)
        mpv_set_property_string(mpv, "video-scale-x", String(Double(scale.width)))
        mpv_set_property_string(mpv, "video-scale-y", String(Double(scale.height)))
    }

    static func displayScale(_ ratio: String, source: CGSize, canvas: CGSize) -> CGSize {
        let identity = CGSize(width: 1, height: 1)
        guard source.width > 0, source.height > 0, canvas.width > 0, canvas.height > 0 else { return identity }
        let x = canvas.width / source.width, y = canvas.height / source.height
        let fit = min(x, y)
        let parts = ratio.split(separator: ":").compactMap { Double($0) }
        guard parts.count == 2, parts.allSatisfy({ $0 > 0 && $0.isFinite }) else { return identity }
        let target = min(canvas.width / parts[0], canvas.height / parts[1])
        return CGSize(width: parts[0] * target / (source.width * fit),
                      height: parts[1] * target / (source.height * fit))
    }
    private var subtitleDelay = 0.0
    private var ready = false
    public struct CaptionStyle: Equatable {
        public var font = ""
        public var color = "#FFFFFF"
        public var outline = "#E6000000"
        public var weight = 1.0
        public var background = 0.0
        public init() {}
    }
    private var captionStyle = CaptionStyle()
    private var automaticFont = "sans-serif"
    public struct BitmapLayout: Equatable {
        public var scale = 1.0
        public var lift = 0.0
        public init() {}
    }
    private var bitmap = BitmapLayout()
    @discardableResult public func setBitmapLayout(_ layout: BitmapLayout) -> Bool {
        guard !stopped, (0.5...2).contains(layout.scale), (0...1).contains(layout.lift) else { return false }
        bitmap = layout
        return loadedSubtitle != nil || updateTextPosition()
    }
    private var appliedScale = 1.0
    private var appliedPosition = 100.0
    @discardableResult public func styleCaptions(_ style: CaptionStyle) -> Bool {
        self.captionStyle = style
        return applyTextLayout()
    }
    private var subtitleEm: Double?
    private var subtitleInset = 0.0

    /// `headless` decodes without a screen or speakers, for checks. IRIS_LOG in the environment turns the log on.
    public init(screen: CGSize = CGSize(width: 1920, height: 1080), headless: Bool = false, log: Bool = ProcessInfo.processInfo.environment["IRIS_LOG"] != nil) {
        canvasSize = CGSize(width: max(screen.width, screen.height).rounded(), height: min(screen.width, screen.height).rounded())
        self.log = log
        mpv = mpv_create()
        if log { mpv_request_log_messages(mpv, headless ? "warn" : "v") }
        func set(_ name: String, _ value: String) { mpv_set_option_string(mpv, name, value) }
        if headless {
            set("vo", "null"); set("ao", "null")
        } else {
            metalLayer.drawableSize = canvasSize
            var layer = Int64(Int(bitPattern: Unmanaged.passUnretained(metalLayer).toOpaque()))
            mpv_set_option(mpv, "wid", MPV_FORMAT_INT64, &layer)
            set("display-fps-override", String(displayRate))
            set("vo", "gpu-next"); set("gpu-api", "vulkan"); set("gpu-context", "moltenvk")
            #if os(iOS)
            set("target-colorspace-hint", "yes")
            #endif
        }
        set("hwdec", headless ? "no" : "videotoolbox")
        set("idle", "yes")
        set("audio-pitch-correction", "yes")
        set("keep-open", "yes"); set("keep-open-pause", "no")   // a still menu holds its last picture
        // Transport streams often land just after the target, and mpv cannot step back from there.
        // Blu-ray has a full picture at least every second, so start that much earlier.
        set("hr-seek-demuxer-offset", "1")
        set("rebase-start-time", "no")                          // the disc core maps this clock
        set("cache", "no"); set("demuxer-readahead-secs", "0"); set("demuxer-max-bytes", "32MiB")  // sources buffer; menus must answer at once
        set("demuxer-lavf-format", "mpegts")
        set("demuxer-lavf-probe-info", "no")                    // the disc core announces the tracks
        set("secondary-sub-pos", "0")
        set("sub-auto", "no"); set("audio-file-auto", "no")
        set("osd-level", "0"); set("input-default-bindings", "no"); set("load-scripts", "no"); set("ytdl", "no"); set("config", "no")
        mpv_initialize(mpv)
    }

    deinit { mpv_terminate_destroy(mpv) }

    public func play(file: DiscFile, startAt: Double? = nil) {
        guard !stopped else { file.close(); return }
        self.file = file
        mpv_stream_cb_add_ro(mpv, "irisfile", Unmanaged.passUnretained(self).toOpaque()) { context, _, info in
            guard let file = Unmanaged<MPVEngine>.fromOpaque(context!).takeUnretainedValue().file else { return Int32(MPV_ERROR_LOADING_FAILED.rawValue) }
            info!.pointee.cookie = Unmanaged.passRetained(FileStream(file)).toOpaque()
            info!.pointee.read_fn = { cookie, buffer, count in
                let stream = Unmanaged<FileStream>.fromOpaque(cookie!).takeUnretainedValue()
                guard let read = try? stream.file.read(at: stream.position, into: .init(start: buffer, count: Int(count))) else { return -1 }
                stream.position += Int64(read)
                return Int64(read)
            }
            info!.pointee.seek_fn = { cookie, offset in
                Unmanaged<FileStream>.fromOpaque(cookie!).takeUnretainedValue().position = offset
                return offset
            }
            info!.pointee.size_fn = { cookie in Unmanaged<FileStream>.fromOpaque(cookie!).takeUnretainedValue().file.size }
            info!.pointee.cancel_fn = { cookie in Unmanaged<FileStream>.fromOpaque(cookie!).takeUnretainedValue().file.close() }
            info!.pointee.close_fn = { cookie in Unmanaged<FileStream>.fromOpaque(cookie!).takeRetainedValue().file.close() }
            return 0
        }
        // Nobody announces this file's tracks or length, and it starts at any time.
        mpv_set_property_string(mpv, "demuxer-lavf-probe-info", "yes")
        mpv_set_property_string(mpv, "rebase-start-time", "yes")
        if let startAt, startAt.isFinite, startAt > 0 {
            mpv_set_property_string(mpv, "start", String(startAt))
        }
        command("loadfile", "irisfile://", "replace")
    }

    public func attach(_ session: DiscSession) {
        self.session = session
        mpv_stream_cb_add_ro(mpv, "iris", Unmanaged.passUnretained(session).toOpaque()) { context, uri, info in
            guard let generation = UInt32(String(cString: uri!).dropFirst("iris://".count)) else { return Int32(MPV_ERROR_LOADING_FAILED.rawValue) }
            let stream = Stream(Unmanaged<DiscSession>.fromOpaque(context!).takeUnretainedValue(), generation)
            stream.session.openStream()
            info!.pointee.cookie = Unmanaged.passRetained(stream).toOpaque()
            info!.pointee.read_fn = { cookie, buffer, count in
                let stream = Unmanaged<Stream>.fromOpaque(cookie!).takeUnretainedValue()
                return buffer!.withMemoryRebound(to: UInt8.self, capacity: Int(count)) { stream.session.read(stream.generation, $0, Int64(count)) }
            }
            info!.pointee.cancel_fn = { cookie in
                let stream = Unmanaged<Stream>.fromOpaque(cookie!).takeUnretainedValue()
                stream.session.cancelStream(stream.generation)
            }
            info!.pointee.close_fn = { cookie in
                let stream = Unmanaged<Stream>.fromOpaque(cookie!).takeRetainedValue()
                stream.session.closeStream(stream.generation)
            }
            return 0
        }
    }

    public func play(generation: UInt32, replace: Bool) {
        guard !stopped else { return }
        pump()
        if replace || self.generation == 0 || flag("idle-active") || flag("eof-reached") {
            ready = false
            self.generation = generation
            pending = 0
            command("loadfile", "iris://\(generation)", "replace")
        } else {
            pending = generation
            command("loadfile", "iris://\(generation)", "append")
        }
    }

    public var time: Double { pump(); return double("time-pos") }
    public var atEnd: Bool { ready && pending == 0 && flag("eof-reached") }
    public var duration: Double { double("duration") }
    public func seek(to seconds: Double) { command("seek", String(seconds), "absolute") }
    public var videoSize: CGSize { CGSize(width: double("dwidth"), height: double("dheight")) }
    public var statistics: [String: String] {
        Dictionary(uniqueKeysWithValues: ["secondary-sid", "speed", "aid", "audio-delay", "audio-pitch-correction", "sid", "sub-delay", "sub-start", "sub-end", "hwdec-current", "video-codec", "video-format", "audio-codec-name", "frame-drop-count", "decoder-frame-drop-count", "estimated-vf-fps", "avsync", "video-bitrate", "audio-bitrate",
            "video-params/primaries", "video-params/gamma", "video-params/pixelformat", "video-params/hw-pixelformat", "video-params/plane-depth", "audio-params/hr-channels",
            "audio-out-params/hr-channels"].map { ($0, string($0)) })
    }
    public func setPaused(_ paused: Bool) { mpv_set_property_string(mpv, "pause", paused ? "yes" : "no") }
    private var visibleWidth = 1.0
    public func setSubtitleSize(em: Double, visibleWidth: Double = 1) {
        guard em > 0, em.isFinite, visibleWidth > 0, visibleWidth <= 1, !stopped else { return }
        guard subtitleEm != em || self.visibleWidth != visibleWidth else { return }
        self.visibleWidth = visibleWidth
        subtitleEm = em
        prepareText()
        if loadedSubtitle != nil { applyTextLayout() }
    }

    private var paired: Bool { external?.lastPathComponent.hasPrefix("dual-") == true }
    private func prepareText() {
        wrapping?.cancel()
        guard !paired, let source = external, let subtitleEm, source.pathExtension != "srt" else {
            prepared = external
            return
        }
        // Width in font ems, minus the outline on each side.
        let width = visibleWidth * canvasSize.width / canvasSize.height / subtitleEm - 2 * Self.outlineEm
        wrapping = Task { [weak self] in
            let url = await SubtitleWrapping.prepare(source, width: width)
            guard !Task.isCancelled, let self, !stopped, external == source else { return }
            prepared = url
            selectTracks()
        }
    }

    public func setSubtitleInset(_ fraction: Double) {
        guard fraction.isFinite, !stopped else { return }
        subtitleInset = min(1, max(0, fraction))
        if loadedSubtitle != nil { updateTextPosition() }
    }

    @discardableResult private func updateTextPosition() -> Bool {
        let position = 100 * (1 - (loadedSubtitle == nil ? bitmap.lift : paired ? 0 : subtitleInset))
        let scale = loadedSubtitle == nil ? bitmap.scale : 1
        if scale != appliedScale {
            guard mpv_set_property_string(mpv, "sub-scale", String(scale)) >= 0 else { return false }
            appliedScale = scale
        }
        if position != appliedPosition {
            glide("sub-pos", position)
            appliedPosition = position
        }
        return true
    }

    private static let outlineEm = 1.0 / 16

    @discardableResult private func applyTextLayout() -> Bool {
        guard let subtitleEm else { return true }
        // mpv uses a 720-unit canvas. The Noto CJK subset has 1160 ascender
        // and 288 descender units per 1000 em. libass measures their sum.
        let em = subtitleEm * 720
        var ok = true
        func set(_ key: String, _ value: String) {
            if mpv_set_property_string(mpv, key, value) < 0 { ok = false }
        }
        set("sub-font", captionStyle.font.isEmpty ? automaticFont : captionStyle.font)
        set("sub-color", captionStyle.color)
        set("sub-back-color", String(format: "#%02X000000", Int(255 * captionStyle.background)))
        set("sub-border-style", captionStyle.background == 0 ? "outline-and-shadow" : "background-box")
        set("sub-ass-override", paired ? "no" : "force")
        // Paired ASS keeps its own styles. Anchor both lanes to the visible frame during zoom.
        set("sub-ass-force-margins", paired ? "yes" : "no")
        set("sub-use-margins", "yes")
        set("sub-scale-signs", "no")
        set("sub-font-size", String(em * 1.448))
        set("sub-outline-size", String(em * Self.outlineEm * captionStyle.weight))
        set("sub-outline-color", captionStyle.outline)
        set("sub-shadow-offset", "0")
        return ok
    }
    public func setTracks(audio: Int, subtitle: Int, external: URL?, delay: Double) {
        let changed = tracks != (audio, subtitle) || self.external != external
        tracks = (audio, subtitle)
        if self.external != external {
            self.external = external
            prepared = nil
            prepareText()
        }
        subtitleDelay = delay
        guard ready else { return }
        if changed { selectTracks() }
        else if loadedSubtitle != nil { setDelay(delay) }
    }

    private func setDelay(_ seconds: Double) {
        var seconds = seconds + (paired ? 0 : adjustment)
        mpv_set_property(mpv, "sub-delay", MPV_FORMAT_DOUBLE, &seconds)
    }

    public func stop() {
        guard !stopped else { return }
        wrapping?.cancel()
        stopped = true
        command("stop")
    }

    private func pump() {
        while let event = mpv_wait_event(mpv, 0), event.pointee.event_id != MPV_EVENT_NONE {
            switch event.pointee.event_id {
            case MPV_EVENT_START_FILE:
                ready = false
                loadedSubtitle = nil
                if let number = UInt32(string("path").dropFirst("iris://".count)) { generation = number; if pending == number { pending = 0 } }
            case MPV_EVENT_FILE_LOADED:
                ready = true
                selectTracks()
            case MPV_EVENT_VIDEO_RECONFIG: selectTracks()
            case MPV_EVENT_END_FILE:
                if event.pointee.data.assumingMemoryBound(to: mpv_event_end_file.self).pointee.reason == MPV_END_FILE_REASON_ERROR { hasFailed = true }
            case MPV_EVENT_LOG_MESSAGE:
                let message = event.pointee.data.assumingMemoryBound(to: mpv_event_log_message.self).pointee
                try? FileHandle.standardError.write(contentsOf: Data("[mpv \(String(cString: message.prefix))] \(String(cString: message.text))".utf8))
            default: break
            }
        }
    }

    /// The disc names tracks by PID; lavf keeps it as the source id.
    private func selectTracks() {
        guard ready else { return }
        if loadedSubtitle != prepared {
            if loadedSubtitle != nil { command("sub-remove") }
            loadedSubtitle = nil
            if let url = prepared {
                // The video demuxer is forced to MPEG-TS. Limit the override to this
                // local text track and keep probing disabled for optical media.
                let format = url.pathExtension == "srt" ? "srt" : "ass"
                let fonts = url.deletingLastPathComponent().appendingPathComponent("fonts")
                let hasFonts = FileManager.default.fileExists(atPath: fonts.path)
                mpv_set_property_string(mpv, "sub-fonts-dir", hasFonts ? fonts.path : "")
                let noto = fonts.appendingPathComponent("NotoSansCJKsc-Regular.otf")
                let fallback = fonts.appendingPathComponent("NotoSansSC-Regular.otf")
                automaticFont = FileManager.default.fileExists(atPath: noto.path) ? "Noto Sans CJK SC"
                    : FileManager.default.fileExists(atPath: fallback.path) ? "Noto Sans SC" : "sans-serif"
                applyTextLayout()
                mpv_set_property_string(mpv, "demuxer-lavf-format", format)
                defer { mpv_set_property_string(mpv, "demuxer-lavf-format", "mpegts") }
                if command("sub-add", url.path, "select") >= 0 { loadedSubtitle = url }
            }
        }
        let count = Int(string("track-list/count")) ?? 0
        var audio = "auto", subtitle = "no"
        var firstAudio: String?, defaultAudio: String?
        for index in 0..<count {
            if loadedSubtitle != nil, string("track-list/\(index)/type") == "sub", flag("track-list/\(index)/external") {
                subtitle = string("track-list/\(index)/id")
                continue
            }
            if string("track-list/\(index)/type") == "audio" {
                let id = string("track-list/\(index)/id")
                if firstAudio == nil { firstAudio = id }
                if flag("track-list/\(index)/default") { defaultAudio = id }
            }
            guard let pid = Int(string("track-list/\(index)/src-id")) else { continue }
            let kind = string("track-list/\(index)/type"), id = string("track-list/\(index)/id")
            if kind == "audio", pid == tracks.audio, audio == "auto" || string("track-list/\(index)/codec") == "truehd" { audio = id }
            if kind == "sub", pid == tracks.subtitle, loadedSubtitle == nil { subtitle = id }
        }
        if audio == "auto" { audio = defaultAudio ?? firstAudio ?? audio }
        if audioChoice != nil || !preferredLanguage.isEmpty || subtitleChoice != nil {
            var preferred: String?
            var selected: String?
            for index in 0..<count {
                let base = "track-list/\(index)/"
                let id = string(base+"id")
                if string(base+"type") == "audio" {
                    if id == audioChoice { selected = id }
                    if !preferredLanguage.isEmpty && preferred == nil && preferredLanguage.split(separator: ",").contains(Substring(Self.languageCode(string(base+"lang")))) { preferred = id }
                } else if string(base+"type") == "sub", !flag(base+"external"), id == subtitleChoice { subtitle = id }
            }
            audio = selected ?? preferred ?? audio
        }
        if audio != "auto", string("aid") != audio { mpv_set_property_string(mpv, "aid", audio) }
        setDelay(loadedSubtitle == nil ? 0 : subtitleDelay)
        if subtitleEm != nil { updateTextPosition() }
        // Clear the old secondary before promoting it to primary. mpv forbids
        // selecting the same stream in both slots.
        var second = "no"
        if let id = secondaryChoice, id != subtitle, subtitle != "no",
           availableTracks(audio: false).contains(where: { $0.id == id }) { second = id }
        if secondarySubtitleID != nil && secondarySubtitleID != second {
            mpv_set_property_string(mpv, "secondary-sid", "no")
        }
        if string("sid") != subtitle { mpv_set_property_string(mpv, "sid", subtitle) }
        if second != "no", secondarySubtitleID != second {
            mpv_set_property_string(mpv, "secondary-sid", second)
        }
    }

    @discardableResult private func command(_ arguments: String...) -> Int32 {
        var pointers = arguments.map { UnsafePointer(strdup($0)) } + [nil]
        defer { pointers.forEach { free(UnsafeMutablePointer(mutating: $0)) } }
        return mpv_command(mpv, &pointers)
    }
    private func string(_ name: String) -> String {
        guard let value = mpv_get_property_string(mpv, name) else { return "" }
        defer { mpv_free(value) }
        return String(cString: value)
    }
    private func double(_ name: String) -> Double {
        var value = 0.0
        return mpv_get_property(mpv, name, MPV_FORMAT_DOUBLE, &value) == 0 ? value : 0
    }
    private func flag(_ name: String) -> Bool { string(name) == "yes" }
}

private final class Stream {
    let session: DiscSession, generation: UInt32
    init(_ session: DiscSession, _ generation: UInt32) { self.session = session; self.generation = generation }
}

private final class FileStream {
    let file: DiscFile
    var position: Int64 = 0
    init(_ file: DiscFile) { self.file = file }
}

/// MoltenVK resizes the drawable from its own thread and can shrink it to 1x1.
private final class VideoLayer: CAMetalLayer, @unchecked Sendable {
    /// Hands out one drawable per display refresh. Metal alone does not hold mpv back, and its clock would run ahead of the sound.
    private let gate = NSCondition()
    private var waits = false
    private var due = false
    func pace(_ on: Bool) { gate.lock(); waits = on; gate.broadcast(); gate.unlock() }
    func refresh() { gate.lock(); due = true; gate.signal(); gate.unlock() }
    override func nextDrawable() -> (any CAMetalDrawable)? {
        gate.lock()
        // A busy main thread must not stop the film.
        let limit = Date(timeIntervalSinceNow: 1.0 / 30)
        while waits, !due, gate.wait(until: limit) {}
        due = false
        gate.unlock()
        return super.nextDrawable()
    }
    #if os(iOS)
    override var colorspace: CGColorSpace? {
        didSet {
            let hdr = colorspace?.isHDR() == true
            if #available(iOS 26, *) {
                preferredDynamicRange = hdr ? .high : .standard
            } else {
                wantsExtendedDynamicRangeContent = hdr
            }
        }
    }
    #endif
    override var drawableSize: CGSize {
        get { super.drawableSize }
        set { if newValue.width > 1, newValue.height > 1 { super.drawableSize = newValue } }
    }
}
