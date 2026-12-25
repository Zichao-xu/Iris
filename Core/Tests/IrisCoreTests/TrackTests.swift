import Foundation
import Testing
import IrisCore
@testable import IrisMPV

@MainActor @Test(.enabled(if: discs != nil)) func discTrackLanguagesAndChapterSelection() async throws {
    for (folder, audio, languages) in [("disc3", true, ["日语","英语","英语","英语","法语"]), ("disc-subs", false, ["英语","日语"])] {
        let root = try #require(discs).appending(path: folder)
        let engine = MPVEngine(headless: true)
        let player = DiscPlayer(source: LocalDiscSource(root: root), engine: engine)
        defer { player.close() }
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(100))
            if !player.isOpening && player.time > 0 { break }
        }
        let tracks = engine.availableTracks(audio: audio)
        try #require(tracks.map(\.language) == languages)
        let choice = tracks[audio ? 2 : 1].id
        engine.chooseTrack(audio: audio, id: choice)
        try #require(player.chapters.count >= 2)
        player.chapter(1)
        for _ in 0..<60 {
            try await Task.sleep(for: .milliseconds(100))
            if player.time > player.chapters[1] + 0.3 { break }
        }
        #expect(player.time > player.chapters[1])
        #expect(engine.statistics[audio ? "aid" : "sid"] == choice)
        #expect(player.failure == nil)
        if audio {
            #expect(engine.statistics["audio-codec-name"] == "truehd")
            #expect(tracks[2].detail.contains("Dolby TrueHD"))
            #expect(tracks[3].detail.contains("兼容音轨"))
            #expect(MPVEngine.channelName("5.1(side)") == "5.1（侧环绕）")
            engine.chooseTrack(audio: true, id: nil)
            engine.setTracks(audio: 0x1102, subtitle: -1, external: nil, delay: 0)
            #expect(engine.statistics["aid"] == choice)
            engine.chooseTrack(audio: true, id: tracks[3].id)
            #expect(engine.statistics["aid"] == tracks[3].id)
            engine.chooseTrack(audio: true, id: tracks[4].id)
            try await Task.sleep(for: .milliseconds(400))
            #expect(engine.statistics["audio-codec-name"] == "dts")
        } else {
            for track in tracks + tracks.reversed() {
                engine.chooseTrack(audio: false, id: track.id)
                #expect(engine.primarySubtitleID == track.id)
                #expect(engine.secondarySubtitleID == nil)
            }
            engine.chooseTrack(audio: false, id: tracks[1].id)
            let changed = engine.availableTracks(audio: false)
            #expect(changed[0].detail.contains("原盘默认"))
            #expect(!changed[1].detail.contains("默认"))
            #expect(engine.primarySubtitleID == tracks[1].id)
            engine.chooseTrack(audio: false, id: nil)
            #expect(engine.primarySubtitleID == tracks[0].id)
            player.chooseSubtitles(.off)
            #expect(engine.primarySubtitleID == nil)
        }
    }
}

@MainActor @Test(.enabled(if: discs != nil)) func discPreviewsDoNotSeek() async throws {
    let server = try Server(try #require(discs))
    let client = server.client()
    defer { client.invalidate() }
    let source = WebDAVDiscSource(client: client, path: "/disc1")
    let engine = MPVEngine(headless: true)
    let player = DiscPlayer(source: source, engine: engine)
    defer { player.close() }
    for _ in 0..<100 where player.isOpening { try await Task.sleep(for: .milliseconds(100)) }
    try #require(player.duration == 8)
    #expect(player.castMedia == nil) // A single clip must not stand in for the whole playlist.
    player.togglePause()
    try await Task.sleep(for: .milliseconds(300))
    let before = player.time
    let first = try #require(await player.preview(at: 1, width: 256))
    let second = try #require(await player.preview(at: 6, width: 256))
    #expect(first.width == 256 && second.height == 144)
    #expect(first.dataProvider?.data as Data? != second.dataProvider?.data as Data?)
    #expect(player.time == before && player.isPaused && player.failure == nil)
}

@Test func versionsOnlyMatchTheSameMovie() throws {
    let movie = try #require(VideoVersion("Film.S01E02.720p.ts"))
    let entries = ["Film.S01E02.720p.ts","Film.S01E02 [1080p].m2ts","Film.S01E02.4K.ts","Film.S01E03.4K.ts","Film.4K.ts","Film.S01E02.4K.srt"]
    #expect(movie.alternatives(in: entries.map { SourceEntry(name: $0, isDirectory: false, size: 10) }).map(\.height) == [2160, 1080])
    #expect(VideoVersion("00001.m2ts") == nil)
}

@MainActor @Test(.enabled(if: discs != nil)) func versionSwitchPreservesPausedClock() async throws {
    let root = try #require(discs).appending(path: "disc1/BDMV/STREAM")
    let original = DiscPlayer(source: LocalDiscSource(root: root), file: "00001.m2ts", engine: MPVEngine(headless: true))
    defer { original.close() }
    for _ in 0..<100 where original.isOpening { try await Task.sleep(for: .milliseconds(100)) }
    try #require(!original.isOpening)
    original.togglePause()
    let second = DiscPlayer(source: LocalDiscSource(root: root), file: "00002.m2ts",
                            engine: MPVEngine(headless: true), startAt: 2)
    defer { second.close() }
    second.togglePause()
    for _ in 0..<100 where second.time < 1.8 { try await Task.sleep(for: .milliseconds(100)) }
    #expect(abs(second.time - 2) < 0.2)
    #expect(second.isPaused && original.isPaused)
}

@Test func audioLayoutsRespectBothSourceAndRoute() {
    for (source, maximum, expected) in [(8,8,8), (8,6,6), (6,8,6), (2,8,2), (6,2,2), (8,1,1)] {
        #expect(MPVEngine.outputChannels(source: source, maximum: maximum) == expected)
    }
    #expect(MPVEngine.outputChannels(source: 8, maximum: 0) == nil)
    #expect(MPVEngine.outputChannels(source: 0, maximum: 8) == nil)
}

@MainActor @Test func outputLayoutChangesCanReturnToAutomatic() {
    let engine = MPVEngine(headless: true)
    defer { engine.stop() }
    for count in [6,8,6,2] { #expect(engine.requestChannels(count)) }
    #expect(!engine.requestChannels(0))
}

/// Coming back from the background opens a new decoder. A file and a disc title read differently, and both must carry on from the same frame.
@MainActor @Test(.enabled(if: discs != nil), arguments: ["00002.m2ts", nil] as [String?])
func reopeningTheDecoderKeepsThePlace(file: String?) async throws {
    let root = try #require(discs).appending(path: file == nil ? "disc1" : "disc1/BDMV/STREAM")
    let engine = MPVEngine(headless: true)
    let player = file.map { DiscPlayer(source: LocalDiscSource(root: root), file: $0, engine: engine) }
        ?? DiscPlayer(source: LocalDiscSource(root: root), engine: engine)
    defer { player.close() }
    #expect(engine.setHardware(true))
    for _ in 0..<100 where player.isOpening || player.time < 1 { try await Task.sleep(for: .milliseconds(50)) }
    player.togglePause()
    try await Task.sleep(for: .milliseconds(300))
    let place = player.time
    try #require(place >= 1)
    engine.reopenHardware()
    try await Task.sleep(for: .milliseconds(700))
    #expect(abs(player.time - place) < 0.1)
    #expect(player.isPaused && player.failure == nil)
    player.togglePause()
    for _ in 0..<40 where player.time < place + 0.5 { try await Task.sleep(for: .milliseconds(50)) }
    #expect(player.time >= place + 0.5 && player.time < place + 1.5)
    #expect(player.failure == nil)
    // A viewer who chose software decoding keeps it.
    #expect(engine.setHardware(false))
    engine.reopenHardware()
    #expect(engine.statistics["hwdec-current"] != "videotoolbox")
}
