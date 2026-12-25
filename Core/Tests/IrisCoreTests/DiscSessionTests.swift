import Foundation
import CIrisDisc
import Testing
@testable import IrisCore

/// Synthetic discs live outside the repository. IRIS_TEST_DISCS names their folder.
let discs = ProcessInfo.processInfo.environment["IRIS_TEST_DISCS"].map { URL(fileURLWithPath: $0) }

/// Reads streams the way an engine does, without decoding.
final class Reader: @unchecked Sendable {
    let session: DiscSession
    private let lock = NSLock()
    private var streams: [(generation: UInt32, replace: Bool, data: Data, ended: Bool)] = []
    var seen: [(generation: UInt32, replace: Bool, data: Data, ended: Bool)] { lock.withLock { streams } }

    /// `rate` in bytes per second, so the disc is not run through in an instant.
    init(_ source: DiscSource, rate: Double = 4_000_000, assets: String? = DiscSession.menuAssets, resume: iris_bookmark? = nil) {
        session = DiscSession(source: source, assets: assets)
        session.onStream = { [unowned self] generation, replace in
            lock.withLock { streams.append((generation, replace, Data(), false)) }
            session.openStream()
            Thread.detachNewThread { [self] in
                var buffer = [UInt8](repeating: 0, count: 64 << 10)
                while true {
                    let count = session.read(generation, &buffer, Int64(buffer.count))
                    lock.withLock {
                        let index = streams.firstIndex { $0.generation == generation }!
                        if count > 0 { streams[index].data.append(contentsOf: buffer[0..<Int(count)]) } else { streams[index].ended = true }
                    }
                    if count <= 0 { break }
                    usleep(UInt32(Double(count) / rate * 1_000_000))
                }
                session.closeStream(generation)
            }
        }
        session.start(language: "zho", resume: resume)
    }
    func wait(_ seconds: Double = 5, until done: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if done() { return true }; try? await Task.sleep(for: .milliseconds(10)) }
        return done()
    }
}

/// Video PTS in stream order, in 90 kHz ticks.
func videoTimes(_ data: Data) -> [Int64] {
    let bytes = [UInt8](data)
    return stride(from: 0, to: bytes.count - 191, by: 192).compactMap { start in
        let p = start + 4
        guard bytes[p] == 0x47, bytes[p + 1] & 0x5f == 0x50, bytes[p + 2] == 0x11 else { return nil }
        let q = p + 4 + (bytes[p + 3] & 0x20 != 0 ? Int(bytes[p + 4]) + 1 : 0)
        guard q + 14 < p + 188, bytes[q + 7] & 0x80 != 0 else { return nil }
        let t = bytes[(q + 9)...].prefix(5).map(Int64.init)
        return (t[0] >> 1 & 7) << 30 | t[1] << 22 | (t[2] >> 1) << 15 | t[3] << 7 | t[4] >> 1
    }
}

func pixel(_ overlay: (pixels: Data, width: Int, height: Int)?, _ x: Int, _ y: Int) -> UInt32 {
    guard let overlay else { return 0 }
    return overlay.pixels.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: (y * overlay.width + x) * 4, as: UInt32.self) }
}

@Suite(.enabled(if: discs != nil)) struct DiscSessionTests {
    func disc(_ name: String) -> LocalDiscSource { LocalDiscSource(root: discs!.appending(path: name)) }

    @Test func menuShowsLoopsAndTurnsPages() async {
        let reader = Reader(disc("disc-menu"))
        // libbluray delivers the graphic and BD_EVENT_MENU separately.
        #expect(await reader.wait { reader.session.state.menu_visible == 1 && reader.session.overlay() != nil })
        #expect(pixel(reader.session.overlay(), 210, 310) >> 24 > 0)
        // Over one lap of the 3.3 MB menu clip: one stream, no jump in its clock.
        #expect(await reader.wait { reader.seen.first!.data.count > 8_000_000 })
        let before = pixel(reader.session.overlay(), 210, 410)
        reader.session.tap(x: 220, y: 310)
        #expect(await reader.wait { pixel(reader.session.overlay(), 210, 410) != before })
        try? await Task.sleep(for: .milliseconds(300))
        #expect(reader.seen.count == 1)
        let times = videoTimes(reader.seen[0].data).sorted()
        #expect(zip(times, times.dropFirst()).allSatisfy { $1 - $0 <= 3760 })
        reader.session.close()
    }

    @Test func menuButtonStartsTitleAtItsBeginning() async {
        let reader = Reader(disc("disc-menu"))
        #expect(await reader.wait { reader.session.state.menu_visible == 1 && reader.session.overlay() != nil })
        reader.session.tap(x: 220, y: 210)
        #expect(await reader.wait { reader.seen.count == 2 && reader.seen[1].data.count > 1_000_000 })
        #expect(reader.seen[1].replace)
        #expect(reader.session.state.title == 1)
        #expect(videoTimes(reader.seen[1].data).first == 900_000)
        #expect(reader.session.titleTime(2, seconds: 11) == 1000)
        let position = reader.session.position(2, seconds: 11)
        #expect(position.playlist == reader.session.state.playlist)
        #expect(position.offset == 10)
        if let dump = ProcessInfo.processInfo.environment["IRIS_DUMP"] { try? reader.seen[1].data.write(to: URL(fileURLWithPath: dump)) }
        reader.session.close()
    }

    @Test func seekLandsWhereAsked() async {
        let reader = Reader(disc("disc1"))
        #expect(await reader.wait { reader.seen.first?.data.count ?? 0 > 100_000 })
        reader.session.seek(milliseconds: 3000)
        #expect(await reader.wait { reader.seen.count == 2 && reader.seen[1].data.count > 200_000 })
        #expect(reader.seen[1].replace)
        let first = Double(videoTimes(reader.seen[1].data).first ?? 0) / 90_000
        let position = reader.session.position(2, seconds: first)
        #expect(abs(first - position.offset - Double(position.ms) / 1000) < 0.002)
        #expect(abs(reader.session.titleTime(2, seconds: first) - 3000) < 1100)   // the picture before it
        reader.session.close()
    }

    @Test func resumeStartsWithTheSavedClip() async throws {
        let reader = Reader(disc("disc-menu"))
        #expect(await reader.wait { reader.session.state.menu_visible == 1 && reader.session.overlay() != nil })
        reader.session.tap(x: 220, y: 210)
        #expect(await reader.wait { reader.seen.count == 2 && reader.seen[1].data.count > 1_000_000 })
        let mark = reader.session.position(2, seconds: 13).mark
        reader.session.close()
        #expect(mark.title == 1 && mark.elapsed_ms == 3000)
        let reopened = Reader(disc("disc-menu"), resume: mark)
        defer { reopened.session.close() }
        #expect(await reopened.wait { reopened.seen.first?.data.count ?? 0 > 100_000 })
        let first = try #require(reopened.seen.first)
        let pts = try #require(videoTimes(first.data).first)
        let current = reopened.session.position(first.generation, seconds: Double(pts) / 90_000).mark
        #expect(current.title == mark.title && current.playlist == mark.playlist)
        #expect(current.clip == mark.clip && current.item == mark.item)
        #expect(abs(current.elapsed_ms - mark.elapsed_ms) < 1100)
    }

    @Test(.enabled(if: DiscSession.menuAssets != nil, "Requires the optional BD-J runtime"))
    func javaMenuRespondsAndStartsTitle() async throws {
        let assets = try #require(DiscSession.menuAssets, "Run scripts/setup-bdj.sh before testing BD-J")
        let reader = Reader(disc("disc-bdj-menu"), assets: assets)
        defer { reader.session.close() }
        let session = reader.session
        try #require(await reader.wait(30) { session.state.menu_visible == 1 && session.state.playlist == 1 })
        #expect(session.state.java_menus == 0)
        #expect(session.state.java_title == 1)
        let first = try #require(session.overlay())
        session.tap(x: 300, y: 400) // MenuXlet increments the counter on Play.
        try #require(await reader.wait { session.overlay().map { $0.pixels != first.pixels } == true })
        let tapped = try #require(session.overlay())
        session.press(.down)
        try #require(await reader.wait { session.overlay().map { $0.pixels != tapped.pixels } == true })
        session.press(.up)
        session.press(.enter)
        #expect(await reader.wait { session.state.playlist == 0 && session.state.menu_visible == 0 && reader.seen.last?.replace == true })
        #expect(session.state.error.0 == 0)
    }

    @Test func javaStartupFailurePlaysMainTitle() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("throw new Error()".utf8).write(to: dir.appending(path: "bdj.js"))
        let reader = Reader(disc("disc-bdj-menu"), assets: dir.path)
        defer { reader.session.close() }
        #expect(await reader.wait { reader.session.state.java_menus == 1 && reader.session.state.playlist == 0 && !reader.seen.isEmpty })
        #expect(reader.session.state.error.0 == 0)
    }

    @Test func missingJavaResourcesPlayMainTitle() async {
        let reader = Reader(disc("disc-bdj-menu"), assets: nil)
        #expect(await reader.wait { reader.seen.first?.data.count ?? 0 > 100_000 })
        #expect(reader.session.state.java_menus == 1)
        #expect(reader.session.state.has_menus == 0)
        #expect(reader.session.state.error.0 == 0)
        reader.session.close()
    }

    @Test func brokenFoldersReportInsteadOfHanging() async {
        for name in ["not-a-disc", "no-such-folder"] {
            let reader = Reader(disc(name))
            #expect(await reader.wait { reader.session.state.error.0 != 0 })
            reader.session.close()
        }
    }
}
