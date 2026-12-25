import CIrisDisc
import Foundation

public enum DiscKey: UInt32, Sendable {
    case up = 0, down, left, right, enter, popup, topMenu
    case zero, one, two, three, four, five, six, seven, eight, nine
    case red, green, yellow, blue
}

/// Swift face of the C disc core.
public final class DiscSession: @unchecked Sendable {
    public var onStream: (@Sendable (UInt32, Bool) -> Void)?
    public var onChange: (@Sendable () -> Void)?
    private let source: DiscSource
    private var disc: OpaquePointer?
    private let streams = NSCondition()
    private var openStreams = 0

    static var menuAssets: String? { Bundle.module.url(forResource: "bdj", withExtension: "js", subdirectory: "BDJ")?.deletingLastPathComponent().path }
    private let assets: String?
    public convenience init(source: DiscSource) { self.init(source: source, assets: Self.menuAssets) }
    init(source: DiscSource, assets: String?) { self.source = source; self.assets = assets }

    public func start(language: String) { start(language: language, resume: nil) }
    func start(language: String, resume: iris_bookmark?) {
        let context = Unmanaged.passUnretained(self).toOpaque()
        let io = iris_io(
            ctx: context,
            list: { context, path in
                guard let entries = DiscSession.from(context).source.list(String(cString: path!)) else { return nil }
                return strdup(entries.map(\.name).joined(separator: "\n"))
            },
            open: { context, path, size in
                guard let file = DiscSession.from(context).source.open(String(cString: path!)) else { return nil }
                size!.pointee = file.size
                return Unmanaged.passRetained(FileBox(file)).toOpaque()
            },
            read: { _, file, offset, buffer, length in
                let box = Unmanaged<FileBox>.fromOpaque(file!).takeUnretainedValue()
                return Int64((try? box.file.read(at: offset, into: .init(start: buffer, count: Int(length)))) ?? -1)
            },
            close: { _, file in Unmanaged<FileBox>.fromOpaque(file!).takeRetainedValue().file.close() }
        )
        let events = iris_events(
            ctx: context,
            stream: { context, generation, replace in DiscSession.from(context).onStream?(generation, replace != 0) },
            changed: { context in DiscSession.from(context).onChange?() }
        )
        disc = iris_disc_open(io, events, language, assets, resume ?? iris_bookmark(title: -1, playlist: -1, item: -1, clip: -1, elapsed_ms: 0))
    }

    /// Blocks until the engine has let go of its streams and the disc thread has ended.
    public func close() {
        source.cancel()
        iris_disc_stop(disc)
        streams.lock()
        while openStreams > 0 { streams.wait() }
        streams.unlock()
        iris_disc_close(disc)
        disc = nil
    }

    public func press(_ key: DiscKey) { iris_disc_key(disc, iris_key(key.rawValue)) }
    public func tap(x: Int, y: Int) { iris_disc_tap(disc, Int32(x), Int32(y)) }
    public func seek(milliseconds: Int64) { iris_disc_seek(disc, milliseconds) }
    func mix(_ playlist: Int, _ lead: Int, _ bed: Int, _ level: Double) {
        iris_disc_mix(disc, Int32(playlist), Int32(lead), Int32(bed), Float(level))
    }
    var pairs: UInt32 { iris_disc_pairs(disc) }
    public func chapter(_ index: Int) { iris_disc_chapter(disc, Int32(index)) }

    public func read(_ generation: UInt32, _ buffer: UnsafeMutablePointer<UInt8>, _ count: Int64) -> Int64 {
        iris_disc_stream_read(disc, generation, buffer, count)
    }
    /// Each opened stream must be closed once; the disc stays alive until then.
    public func openStream() { streams.withLock { openStreams += 1 } }
    public func closeStream(_ generation: UInt32) {
        cancelStream(generation)
        streams.withLock { openStreams -= 1; streams.broadcast() }
    }
    public func cancelStream(_ generation: UInt32) { iris_disc_stream_cancel(disc, generation) }

    public var state: iris_state {
        var state = iris_state()
        iris_disc_get_state(disc, &state)
        return state
    }
    public func titleTime(_ generation: UInt32, seconds: Double) -> Int64 { iris_disc_title_time(disc, generation, seconds, nil, nil) }
    func position(_ generation: UInt32, seconds: Double) -> (ms: Int64, offset: Double, playlist: Int, mark: iris_bookmark) {
        var offset = 0.0, mark = iris_bookmark()
        let ms = iris_disc_title_time(disc, generation, seconds, &offset, &mark)
        return (ms, offset, ms < 0 ? -1 : Int(mark.playlist), mark)
    }
    func singleClip(playlist: Int) -> String? {
        guard let disc else { return nil }
        let clip = iris_disc_single_clip(disc, Int32(playlist))
        return clip >= 0 ? String(format: "BDMV/STREAM/%05d.m2ts", clip) : nil
    }

    func previewClip(playlist: Int, time: Double) -> (file: String, pts: Double, fraction: Double)? {
        var pts = 0.0, fraction = 0.0
        guard let disc else { return nil }
        let clip = iris_disc_preview_clip(disc, Int32(playlist), time, &pts, &fraction)
        guard clip >= 0 else { return nil }
        return (String(format: "BDMV/STREAM/%05d.m2ts", clip), pts, fraction)
    }

    public func chapterStart(_ index: Int) -> Int64 { iris_disc_chapter_start(disc, Int32(index)) }

    /// The menu plane, premultiplied BGRA; nil when nothing shows.
    public func overlay() -> (pixels: Data, width: Int, height: Int)? {
        var width: Int32 = 0, height: Int32 = 0
        guard iris_disc_copy_overlay(disc, nil, &width, &height) != 0 else { return nil }
        var data = Data(count: Int(width) * Int(height) * 4)
        let visible = data.withUnsafeMutableBytes { iris_disc_copy_overlay(disc, $0.bindMemory(to: UInt32.self).baseAddress, &width, &height) }
        return visible != 0 && data.count == Int(width) * Int(height) * 4 ? (data, Int(width), Int(height)) : nil
    }

    private static func from(_ context: UnsafeMutableRawPointer?) -> DiscSession { Unmanaged.fromOpaque(context!).takeUnretainedValue() }
}

private final class FileBox {
    let file: DiscFile
    init(_ file: DiscFile) { self.file = file }
}
