import IrisCore
import Libmpv
import QuartzCore

/// libmpv drawing into a Metal layer, fed by the disc core through a stream callback.
@MainActor public final class MPVEngine: PlaybackEngine {
    private let metalLayer = VideoLayer()
    public var layer: CALayer { metalLayer }
    public private(set) var generation: UInt32 = 0
    private let mpv: OpaquePointer
    private var session: DiscSession?     // mpv keeps only a pointer to it
    private var pending: UInt32 = 0
    nonisolated(unsafe) private var file: DiscFile?      // set before mpv is told to open it
    public private(set) var hasFailed = false
    private var tracks = (audio: -1, subtitle: -1)
    private var stopped = false

    /// `headless` decodes without a screen or speakers, for checks. IRIS_LOG in the environment turns the log on.
    /// `screen` is in pixels, either way up. The picture is drawn once at the largest 16:9 size it holds
    /// and the layer scales it: mpv reads its canvas size only when the video changes, not on rotation.
    public init(screen: CGSize = CGSize(width: 1920, height: 1080), headless: Bool = false, log: Bool = ProcessInfo.processInfo.environment["IRIS_LOG"] != nil) {
        mpv = mpv_create()
        if log { mpv_request_log_messages(mpv, headless ? "warn" : "v") }
        func set(_ name: String, _ value: String) { mpv_set_option_string(mpv, name, value) }
        if headless {
            set("vo", "null"); set("ao", "null")
        } else {
            let long = max(screen.width, screen.height), short = min(screen.width, screen.height)
            let width = min(long, short * 16 / 9)
            metalLayer.drawableSize = CGSize(width: width.rounded(), height: (width * 9 / 16).rounded())
            var layer = Int64(Int(bitPattern: Unmanaged.passUnretained(metalLayer).toOpaque()))
            mpv_set_option(mpv, "wid", MPV_FORMAT_INT64, &layer)
            set("vo", "gpu-next"); set("gpu-api", "vulkan"); set("gpu-context", "moltenvk")
        }
        set("hwdec", headless ? "no" : "videotoolbox")
        set("idle", "yes")
        set("keep-open", "yes"); set("keep-open-pause", "no")   // a still menu holds its last picture
        set("rebase-start-time", "no")                          // the disc core maps this clock
        set("cache", "no"); set("demuxer-readahead-secs", "0"); set("demuxer-max-bytes", "32MiB")  // sources buffer; menus must answer at once
        set("demuxer-lavf-format", "mpegts")
        set("demuxer-lavf-probe-info", "no")                    // the disc core announces the tracks
        set("sub-auto", "no"); set("audio-file-auto", "no")
        set("osd-level", "0"); set("input-default-bindings", "no"); set("load-scripts", "no"); set("ytdl", "no"); set("config", "no")
        mpv_initialize(mpv)
    }

    deinit { mpv_terminate_destroy(mpv) }

    public func play(file: DiscFile) {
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
            self.generation = generation
            pending = 0
            command("loadfile", "iris://\(generation)", "replace")
        } else {
            pending = generation
            command("loadfile", "iris://\(generation)", "append")
        }
    }

    public var time: Double { pump(); return double("time-pos") }
    public var duration: Double { double("duration") }
    public func seek(to seconds: Double) { command("seek", String(seconds), "absolute") }
    public var videoSize: CGSize { CGSize(width: double("dwidth"), height: double("dheight")) }
    public var statistics: [String: String] {
        Dictionary(uniqueKeysWithValues: ["hwdec-current", "video-codec", "audio-codec-name", "frame-drop-count", "decoder-frame-drop-count", "estimated-vf-fps", "avsync"].map { ($0, string($0)) })
    }
    public func setPaused(_ paused: Bool) { mpv_set_property_string(mpv, "pause", paused ? "yes" : "no") }
    public func setTracks(audio: Int, subtitle: Int) { tracks = (audio, subtitle); selectTracks() }

    public func stop() {
        guard !stopped else { return }
        stopped = true
        command("stop")
    }

    private func pump() {
        while let event = mpv_wait_event(mpv, 0), event.pointee.event_id != MPV_EVENT_NONE {
            switch event.pointee.event_id {
            case MPV_EVENT_START_FILE:
                if let number = UInt32(string("path").dropFirst("iris://".count)) { generation = number; if pending == number { pending = 0 } }
            case MPV_EVENT_FILE_LOADED, MPV_EVENT_VIDEO_RECONFIG: selectTracks()
            case MPV_EVENT_END_FILE:
                if event.pointee.data.assumingMemoryBound(to: mpv_event_end_file.self).pointee.reason == MPV_END_FILE_REASON_ERROR { hasFailed = true }
            case MPV_EVENT_LOG_MESSAGE:
                let message = event.pointee.data.assumingMemoryBound(to: mpv_event_log_message.self).pointee
                FileHandle.standardError.write(Data("[mpv \(String(cString: message.prefix))] \(String(cString: message.text))".utf8))
            default: break
            }
        }
    }

    /// The disc names tracks by PID; lavf keeps it as the source id.
    private func selectTracks() {
        guard file == nil else { return }
        let count = Int(string("track-list/count")) ?? 0
        var audio = "auto", subtitle = "no"
        for index in 0..<count {
            guard let pid = Int(string("track-list/\(index)/src-id")) else { continue }
            let kind = string("track-list/\(index)/type"), id = string("track-list/\(index)/id")
            if kind == "audio", pid == tracks.audio { audio = id }
            if kind == "sub", pid == tracks.subtitle { subtitle = id }
        }
        if audio != "auto", string("aid") != audio { mpv_set_property_string(mpv, "aid", audio) }
        if string("sid") != subtitle { mpv_set_property_string(mpv, "sid", subtitle) }
    }

    private func command(_ arguments: String...) {
        var pointers = arguments.map { UnsafePointer(strdup($0)) } + [nil]
        mpv_command(mpv, &pointers)
        pointers.forEach { free(UnsafeMutablePointer(mutating: $0)) }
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
    override var drawableSize: CGSize {
        get { super.drawableSize }
        set { if newValue.width > 1, newValue.height > 1 { super.drawableSize = newValue } }
    }
}
