import CoreText
import Foundation
@testable import IrisMPV
import Testing
@testable import IrisCore

@Suite struct SubtitleTests {
    @Test func sameLanguageExtrasStaySeparateAndNeverReplacePrimary() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let streams = root.appending(path: "Disc/BDMV/STREAM")
        try FileManager.default.createDirectory(at: streams, withIntermediateDirectories: true)
        try Data([0]).write(to: streams.appending(path: "00000.m2ts"))
        let key = try #require(DiscIdentity([file("00000.m2ts", 1)])?.subtitles)
        let dir = root.appending(path: ".iris-subtitles/" + key)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let server = try Server(root)
        let source = WebDAVDiscSource(client: server.client(), path: "/Disc")
        defer { source.cancel() }
        let names = ["00001.zh-Hans.0.0.ass", "00001.zh-Hans.0.0.aaa.副音轨.ass",
                     "00001.zh-Hans.0.0.bbb.导演评论.ass", "00002.zh-Hans.0.0.ccc.其他.ass"]
        for (i, name) in names.enumerated() {
            try Data("[Events]\nDialogue: 测试\(i)".utf8).write(to: dir.appending(path: name))
        }
        let list = await source.captions(playlist: 1, chapters: 1)
        #expect(Set(list.map(\.name)) == ["副音轨", "导演评论"])
        for i in 0...2 {
            let file = await source.subtitle(playlist: 1, chapters: [0], selected: i == 0 ? nil : names[i])
            let selected = try #require(file)
            #expect(try String(contentsOf: selected.url, encoding: .utf8).hasSuffix("测试\(i)"))
        }
        #expect(await source.subtitle(playlist: 1, chapters: [0], selected: names[3]) == nil)
    }

    @MainActor @Test func pictureScaleFitsAndFillsWithoutDecoderChanges() {
        for window in [CGSize(width: 2736, height: 1260), CGSize(width: 1260, height: 2736),
                       CGSize(width: 2048, height: 1536), CGSize(width: 1130, height: 1130)] {
            for source in [CGSize(width: 640, height: 360), CGSize(width: 2400, height: 960), CGSize(width: 1440, height: 1080), CGSize(width: 1080, height: 1920)] {
                let buffer = CGSize(width: 2736, height: 1260)
                for mode in ["适应", "填充", "4:3", "16:9", "21:9"] {
                    let (surface, picture) = MPVEngine.presentation(mode, source: source, canvas: buffer, window: window)
                    let w = picture.width, h = picture.height
                    #expect(surface.width >= w - 1 && surface.height >= h - 1)
                    #expect(abs(surface.width / surface.height - buffer.width / buffer.height) < 0.0001)
                    let ratios: [String: CGFloat] = ["4:3": 4.0/3, "16:9": 16.0/9, "21:9": 21.0/9]
                    let expected = ratios[mode] ?? source.width / source.height
                    #expect(abs(w / h - expected) < 0.0001)
                    #expect(abs(w - window.width) < 1 || abs(h - window.height) < 1)
                    if mode == "填充" {
                        #expect(w >= window.width - 1 && h >= window.height - 1)
                    } else {
                        #expect(w <= window.width + 1 && h <= window.height + 1)
                    }
                }
            }
        }
    }

    @Test func offlineCaptionFontsContainChineseGlyphs() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../iOS/SubtitleFonts").standardizedFileURL
        for (file, family) in [("NotoSansSC-Regular.otf", "Noto Sans SC"),
                               ("NotoSerifSC-Regular.otf", "Noto Serif SC"),
                               ("LXGWWenKaiLite-Regular.ttf", "LXGW WenKai Lite")] {
            let data = try #require(CGDataProvider(url: root.appendingPathComponent(file) as CFURL))
            let face = try #require(CGFont(data))
            let font = CTFontCreateWithGraphicsFont(face, 16, nil, nil)
            #expect(CTFontCopyFamilyName(font) as String == family)
            let sample = Array("飞牛字幕测试，銀幕。Iris 123".utf16)
            var glyphs = [CGGlyph](repeating: 0, count: sample.count)
            #expect(CTFontGetGlyphsForCharacters(font, sample, &glyphs, sample.count))
        }
    }

    @MainActor @Test func tabletPreservesFullHeightAcrossOrientationAndSplitView() {
        for screen in [CGSize(width: 1536, height: 2048), CGSize(width: 2048, height: 1536)] {
            let engine = MPVEngine(screen: screen, headless: true)
            let buffer = CGSize(width: 2048, height: 1536)
            #expect(engine.canvasSize == buffer)
            for window in [buffer, CGSize(width: 840, height: 1480), .zero] {
                let layout = MPVEngine.presentation("适应", source: buffer, canvas: buffer, window: window)
                #expect(layout.picture == CGSize(width: window.width, height: window.width * 0.75))
            }
        }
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

@Test func manualSubtitleUsesCatalogSizeLimitsAndValidatesText() throws {
    let data = Data("1\n00:00:00,000 --> 00:00:02,000\n测试\n".utf8)
    let entry = SourceEntry(name: "字幕.SRT", isDirectory: false, size: Int64(data.count))
    let match = try #require(DiscSubtitles.Match(manual: entry))
    #expect(match.format == "srt")
    #expect(MatchedSubtitle(match: match, data: data, chapterStart: 0)?.start == 0)
    #expect(MatchedSubtitle(match: match, data: Data(data.dropLast()), chapterStart: 0) == nil)
    #expect(DiscSubtitles.Match(manual: SourceEntry(name: "坏.ass", isDirectory: false,
        size: DiscSubtitles.supportedSize.upperBound + 1)) == nil)
    #expect(DiscSubtitles.Match(manual: SourceEntry(name: "电影.m2ts", isDirectory: false, size: 32)) == nil)
}

@MainActor @Test func playerControlsAcceptReferenceSpeeds() {
    let engine = MPVEngine(headless: true)
    defer { engine.stop() }
    for speed in [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0] { #expect(engine.setSpeed(speed)) }
    #expect(engine.setSpeed(1.37))
    for invalid in [Double.nan, .infinity, 0, -1, 1e20] { #expect(!engine.setSpeed(invalid)) }
    #expect(engine.statistics["speed"].flatMap(Double.init) == 1.37)
    #expect(engine.setHardware(false))
    #expect(engine.availableTracks(audio: true).isEmpty)
}

@MainActor @Test(.enabled(if: discs != nil)) func joinedTitlePlaysBothClipsAndRestarts() async throws {
    let folder = try #require(discs).appending(path: "disc1")
    let engine = MPVEngine(headless: true)
    let player = DiscPlayer(source: LocalDiscSource(root: folder), engine: engine)
    defer { player.close() }
    var samples = [Double]()
    for _ in 0..<120 {
        try await Task.sleep(for: .milliseconds(100))
        samples.append(player.time)
        if player.finished { break }
    }
    #expect(player.failure == nil)
    #expect(samples.contains { $0 > 3 && $0 < 4 })
    #expect(samples.contains { $0 > 4 && $0 < 5 })
    #expect(player.time >= 7.9)
    #expect(player.finished && player.isPaused)
    #expect(player.displayTime == player.duration)
    #expect(zip(samples, samples.dropFirst()).allSatisfy { $1 >= $0 - 0.1 })
    player.togglePause()
    for _ in 0..<40 {
        try await Task.sleep(for: .milliseconds(100))
        if player.time > 0 && player.time < 2 { break }
    }
    #expect(player.time > 0 && player.time < 2)
    #expect(!player.finished && !player.isPaused)
}

@Test func savedSubtitlesFollowOneTitleAndPreserveOriginal() throws {
    let root = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let text = "1\n00:00:00,000 --> 00:00:03,000\n字幕测试\n"
    let gb = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
    for encoding in [String.Encoding.utf8, .utf16, gb] {
        let data = try #require(text.data(using: encoding))
        let item = SavedSubtitle(name: "样本.srt", source: "本地", data: data)
        let original = root.appending(path: item.name)
        try data.write(to: original)
        let url = SavedSubtitle.location("movie.1", root: root)
        try item.save(to: url)
        let restored = try SavedSubtitle.read(url)
        let file = try restored.prepare()
        #expect(try String(contentsOf: file.url, encoding: .utf8) == text)
        #expect(!FileManager.default.fileExists(atPath: SavedSubtitle.location("movie.2", root: root).path))
        try FileManager.default.removeItem(at: url)
        #expect(try Data(contentsOf: original) == data)
    }
}

@MainActor @Test func textStyleOptionsAreAccepted() {
    let engine = MPVEngine(headless: true)
    defer { engine.stop() }
    engine.setSubtitleSize(em: 0.05)
    var style = MPVEngine.CaptionStyle()
    #expect(engine.styleCaptions(style))
    style.background = 0.5
    style.font = "Noto Sans SC"
    style.color = "#FDD835"
    style.weight = 2
    #expect(engine.styleCaptions(style))
    var layout = MPVEngine.BitmapLayout()
    for scale in [0.5, 1.25, 2, 1] {
        layout.scale = scale
        for lift in [0.5, 1, 0] {
            layout.lift = lift
            #expect(engine.setBitmapLayout(layout))
        }
    }
    layout.lift = .nan
    #expect(!engine.setBitmapLayout(layout))
    layout.lift = 0
    layout.scale = 0
    #expect(!engine.setBitmapLayout(layout))
}

@MainActor @Test(.enabled(if: discs != nil)) func retryChecksTheOriginalFileAndImportsFromNAS() async throws {
    let root = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let movie = root.appending(path: "movie.m2ts")
    try FileManager.default.copyItem(at: try #require(discs).appending(path: "disc1/BDMV/STREAM/00001.m2ts"), to: movie)
    let server = try Server(root)
    let client = server.client()
    defer { client.invalidate() }
    let source = WebDAVDiscSource(client: client, path: "")
    let player = DiscPlayer(source: source, file: movie.lastPathComponent, engine: MPVEngine(headless: true), rememberPosition: true)
    defer { player.close() }
    for _ in 0..<100 where player.progressID == nil { try await Task.sleep(for: .milliseconds(20)) }
    let id = try #require(player.progressID)
    defer { UserDefaults.standard.removeObject(forKey: "iris.progress." + id) }
    #expect(await player.checkRecovery(client: client, path: "", file: "movie.m2ts") == .ready)
    #expect(await player.checkRecovery(client: client, path: "", file: "missing.m2ts") == .changed)
    let original = root.appending(path: "字幕.srt")
    try Data("1\n00:00:00,000 --> 00:00:03,000\n字幕\n".utf8).write(to: original)
    let listing = try await client.list("")
    let entry = try #require(listing.first { $0.name == "字幕.srt" })
    try await player.addSubtitle(client: client, folder: "", entry: entry)
    #expect(player.hasSavedSubtitle && player.subtitleOrigin == "NAS")
    try player.clearAddedSubtitle()
    await player.restoreAddedSubtitle()
    #expect(player.addedSubtitle == "字幕.srt")
    try player.clearAddedSubtitle(delete: true)
    #expect(!player.hasSavedSubtitle && FileManager.default.fileExists(atPath: original.path))
    try Data([1]).write(to: movie, options: .atomic)
    #expect(await player.checkRecovery(client: client, path: "", file: "movie.m2ts") == .changed)
}


@Test func rejectBinaryOrBrokenCaptionText() throws {
    let line = "字幕測試，test\r\n"
    for encoding: String.Encoding in [.utf8, .utf16, .utf32] {
        #expect(DiscSubtitles.decode(try #require(line.data(using: encoding))) == line)
    }
    #expect(DiscSubtitles.decode(Data([239,187,191]) + Data(line.utf8)) == line)
    #expect(DiscSubtitles.decode(Data([255,254,255])) == nil)
    #expect(DiscSubtitles.decode(Data([0, 1, 2]) + Data(line.utf8)) == nil)
}

@MainActor @Test func localizedTracksAndComponentDepth() {
    for code in ["zh-Hans", "chi", "zho", "ZH_cn"] { #expect(MPVEngine.languageCode(code) == "zh") }
    #expect(MPVEngine.languageCode("jpn") == "ja")
    #expect(MPVEngine.languageCode("und").isEmpty)
    #expect(MPVEngine.componentDepth(["video-params/pixelformat":"yuv420p"]) == 8)
    #expect(MPVEngine.componentDepth(["video-params/hw-pixelformat":"p010"]) == 10)
    for format in ["yuv420p10", "yuv420p10le", "yuv422p10be", "p010le"] {
        #expect(MPVEngine.componentDepth(["video-params/pixelformat":format]) == 10)
    }
    #expect(MPVEngine.componentDepth(["video-params/pixelformat":"yuv444p12"]) == 12)
    #expect(MPVEngine.componentDepth([:]) == nil)
}

@MainActor @Test(.enabled(if: discs != nil)) func returnToDiscMenu() async throws {
    let folder = try #require(discs).appending(path: "disc-menu")
    let engine = MPVEngine(headless: true)
    let player = DiscPlayer(source: LocalDiscSource(root: folder), engine: engine)
    defer { player.close() }
    func wait(_ ready: () -> Bool) async throws {
        for _ in 0..<120 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        try #require(ready())
    }
    for state in ["playing", "paused", "finished", "interrupted"] {
        try await wait { player.menuVisible && !player.isOpening }
        player.press(.enter)
        try await wait { !player.menuVisible && player.duration == 8 && player.time > 0 }
        if state == "paused" || state == "interrupted" { player.togglePause() }
        if state == "finished" { try await wait { player.finished } }
        player.press(.topMenu)
        if state == "interrupted" { player.cancelMenuResume() }
        try await wait { player.menuVisible && player.inTopMenu && !player.finished }
        #expect(player.isPaused == (state == "interrupted"))
    }
}
