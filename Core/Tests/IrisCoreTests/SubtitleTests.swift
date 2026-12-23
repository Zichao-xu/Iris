import Foundation
@testable import IrisMPV
import Testing
@testable import IrisCore

@Suite struct SubtitleTests {
    @MainActor @Test func wideCanvasIncludesBothPillarboxesWithoutStretchingVideo() {
        for screen in [CGSize(width: 1260, height: 2736), CGSize(width: 2736, height: 1260)] {
            let engine = MPVEngine(screen: screen, headless: true)
            #expect(engine.canvasSize == CGSize(width: 2736, height: 1260))
        }
        let tablet = MPVEngine(screen: CGSize(width: 1536, height: 2048), headless: true)
        #expect(tablet.canvasSize == CGSize(width: 2048, height: 1152))
    }

    @Test func chineseDialogueUsesAvailableWidthThenWrapsWithoutDroppingCharacters() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "captions.ass")
        let prefix = "Dialogue: 0,0:00:01.00,0:00:06.00,Default,,0,0,0,,"
        let long = "远处的列车已经越过山顶朝着灯火通明的城市驶来"
        let other = [prefix + #"保留\N分行"#, prefix + #"{\pos(10,20)}"# + long]
        for newline in ["\n", "\r\n"] {
            let original = (["[Events]", prefix + long] + other).joined(separator: newline)
            try original.write(to: url, atomically: true, encoding: .utf8)
            #expect(await SubtitleWrapping.prepare(url, width: 30) == url)
            let small = await SubtitleWrapping.prepare(url, width: 14)
            let lines = try String(contentsOf: small, encoding: .utf8).components(separatedBy: newline)
            try #require(lines.count == 4)
            let pieces = String(lines[1].dropFirst(prefix.count)).components(separatedBy: #"\N"#)
            #expect(pieces.count == 2)
            #expect(pieces.joined() == long)
            #expect(Array(lines.suffix(2)) == other)
            #expect(try String(contentsOf: url, encoding: .utf8) == original)
        }
    }

    private func file(_ name: String, _ size: Int64 = 100) -> SourceEntry {
        .init(name: name, isDirectory: false, size: size)
    }
    @Test func keyMatchesSeikouRegardlessOfListingOrder() {
        let entries = [file("00002.m2ts", 3330048), file("ignore.txt"), file("00001.M2TS", 2672640)]
        #expect(DiscIdentity(entries)?.subtitles == "f.98A06B37B5C6D0553D547D4C020EFE7F")
        #expect(DiscIdentity(entries)?.titleFile == nil)
        #expect(DiscIdentity([file("00002.m2ts", 3330048), file("00001.m2ts", 2672640)])?.titleFile == "7a8de30c2dbe8d59.title")
        #expect(DiscIdentity([]) == nil)
        #expect(DiscIdentity(entries + [file("00003.m2ts", 0)]) == nil)
        #expect(DiscIdentity(entries + [file("00001.m2ts")]) == nil)
    }

    @Test func onlyUnambiguousMatchesOnThisPlaylist() {
        let simplified = file("00001.zh-Hans.0.150.ass")
        let traditional = file("00001.zh-Hant.0.0.srt")
        let others = [file("00002.zh-Hans.0.0.ass"), file("00001.zh-Hans.2.0.ass"),
                      file("00001.zh-Hans.0.0.zip"), file("00001.ja.0.0.ass"), file("00001.zh-Hans.0.0.ass", 0)]
        func matches(_ more: [SourceEntry]) -> [SourceEntry] {
            DiscSubtitles.choices(others + more, playlist: 1, chapters: 2).map(\.entry)
        }
        #expect(matches([]).isEmpty)
        #expect(matches([traditional, simplified]) == [simplified, traditional])
        #expect(matches([traditional, simplified, file("00001.zh-Hans.1.0.ass")]) == [traditional])
    }

    @Test func titleFollowsMediaEvenWhenTheMountNameIsReused() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let streams = root.appending(path: "Disc/BDMV/STREAM")
        let catalog = root.appending(path: ".iris-subtitles")
        for folder in [streams, catalog] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let clip = streams.appending(path: "00000.m2ts")
        let server = try Server(root)
        let client = server.client()
        defer { client.invalidate() }
        try Data([0]).write(to: clip)
        try Data("第一卷".utf8).write(to: catalog.appending(path: "067d1dbbc5f9c14d.title"))
        let first = WebDAVDiscSource(client: client, path: "/Disc")
        #expect(await first.discTitle() == "第一卷")
        first.cancel()
        try Data([0, 1]).write(to: clip)
        let next = WebDAVDiscSource(client: client, path: "/Disc")
        defer { next.cancel() }
        let waiting = Task { await next.discTitle() }
        try await Task.sleep(for: .milliseconds(100))
        waiting.cancel()
        #expect(await waiting.value == nil)
        let record = catalog.appending(path: "e38475b9abd8d624.title")
        try Data("第二卷".utf8).write(to: record)
        #expect(await next.discTitle() == "第二卷")
        try Data("invalid\nrecord".utf8).write(to: record)
        #expect(await next.discTitle() == nil)
        #expect(next.readState == .ready)
    }

    @Test func webDAVHonorsChapterAndOffsetWithoutAffectingMedia() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let streams = root.appending(path: "Disc/BDMV/STREAM")
        try FileManager.default.createDirectory(at: streams, withIntermediateDirectories: true)
        try Data([0]).write(to: streams.appending(path: "00000.m2ts"))
        let server = try Server(root)
        let source = WebDAVDiscSource(client: server.client(), path: "/Disc")
        defer { source.cancel() }
        let absent = await source.subtitle(playlist: 1, chapters: [0, 14])
        #expect(absent == nil)
        #expect(source.readState == .ready)
        let key = try #require(DiscIdentity([file("00000.m2ts", 1)])?.subtitles)
        let directory = root.appending(path: ".iris-subtitles/" + key)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = Data("1\n00:00:00,000 --> 00:00:02,000\n中文\n".utf8)
        try data.write(to: directory.appending(path: "00001.zh-Hant.1.-250.srt"))
        try Data("not subtitles".utf8).write(to: directory.appending(path: "00001.zh-Hans.0.0.ass"))
        let match = await source.subtitle(playlist: 1, chapters: [0, 14])
        let result = try #require(match)
        #expect(result.start == 13.75)
        #expect(result.language == "zh-Hant")
        #expect(try Data(contentsOf: result.url) == data)
        #expect(source.readState == .ready)
        let waiting = Task { await source.subtitle(playlist: 2, chapters: [0]) }
        try await Task.sleep(for: .milliseconds(100))
        waiting.cancel()
        #expect(await waiting.value == nil)
    }

    @Test func onlyLoadCompanionFontsFromTheMatchedTrackAndRemoveThemOnClose() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let server = try Server(root)
        let client = server.client()
        defer { client.invalidate() }
        let name = "00001.zh-Hans.0.0.ass"
        let data = Data("[Events]\nDialogue: 测试".utf8)
        let match = try #require(DiscSubtitles.Match(file(name, Int64(data.count)), playlist: 1, chapters: 1))
        let regular = "NotoSansCJKsc-Regular.otf"
        let bold = "NotoSansCJKsc-Bold.otf"
        let sample = Data("OTTO-test".utf8)
        try sample.write(to: root.appending(path: name + "." + regular))
        try Data("damaged".utf8).write(to: root.appending(path: name + "." + bold))
        try sample.write(to: root.appending(path: "00002.zh-Hans.0.0.ass." + bold))
        let folder: URL
        do {
            let track = try #require(MatchedSubtitle(match: match, data: data, chapterStart: 0))
            folder = track.fonts
            let entries = try await client.list("")
            await track.fetchFonts(for: name, entries: entries, client: client, folder: "")
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [regular])
            #expect(try Data(contentsOf: folder.appending(path: regular)) == sample)
            withExtendedLifetime(track) {}
        }
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }
}
