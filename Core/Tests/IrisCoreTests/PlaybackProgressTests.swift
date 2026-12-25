import CIrisDisc
import Foundation
import Testing
@testable import IrisCore

@MainActor @Test func playbackProgress() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    func open() -> PlaybackProgress { PlaybackProgress(defaults: defaults) }
    let playing = open()
    #expect(playing.sample(id: "disc.1", time: 13, duration: 60) == nil)
    #expect(open().sample(id: "disc.1", time: 0, duration: 60) == 13)
    _ = playing.sample(id: "disc.1", time: 15, duration: 60)
    playing.flush()
    let next = open()
    #expect(next.sample(id: "disc.2", time: 0, duration: 60) == nil)
    #expect(next.sample(id: "other.1", time: 0, duration: 60) == nil)
    #expect(next.sample(id: "disc.1", time: 0, duration: 60) == 15)
    #expect(next.sample(id: "disc.1", time: 0.2, duration: 60) == nil)
    next.flush()
    #expect(open().sample(id: "disc.1", time: 0, duration: 60) == 15)
    next.manualSeek()
    _ = next.sample(id: "disc.1", time: 4, duration: 60)
    next.flush()
    #expect(open().sample(id: "disc.1", time: 0, duration: 60) == 4)
    _ = next.sample(id: "disc.1", time: 59.9, duration: 60)
    #expect(open().sample(id: "disc.1", time: 0, duration: 60) == nil)
}

@MainActor @Test func remembersLastOccurrenceOnDisc() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let progress = PlaybackProgress(defaults: defaults)
    var mark = iris_bookmark(title: 1, playlist: 4, item: 0, clip: 9, elapsed_ms: 8000)
    progress.recordDisc("A", mark: mark, time: 8, duration: 100)
    mark.item = 2
    mark.elapsed_ms = 1270
    progress.recordDisc("A", mark: mark, time: 51.27, duration: 100)
    for title: Int32 in [0, 65535] {
        progress.recordDisc("A", mark: iris_bookmark(title: title, playlist: 0, item: 0, clip: 0, elapsed_ms: 1234), time: 1.234, duration: 32)
    }
    progress.flush()
    let next = PlaybackProgress(defaults: defaults)
    let saved = try #require(next.lastDiscPosition("A"))
    #expect(saved.item == 2 && saved.clip == 9 && saved.elapsed_ms == 1270)
    #expect(saved.playlist == 4 && saved.title == 1)
    #expect(next.lastDiscPosition("B") == nil)
    next.recordDisc("A", mark: mark, time: 99.9, duration: 100)
    #expect(next.lastDiscPosition("A") == nil)
}

@Test func interruptionsRespectUserAndRouteChanges() {
    var state = PlaybackInterruptions()
    #expect((!state.begin(.background, playing: false)) == true)
    #expect((!state.end(.background)) == true)
    #expect((state.begin(.call, playing: true)) == true)
    #expect((!state.begin(.background, playing: false)) == true)
    #expect((!state.end(.call)) == true)
    #expect((state.end(.background)) == true)
    #expect((!state.end(.background)) == true)
    #expect((state.begin(.background, playing: true)) == true)
    state.cancelResume()
    #expect((!state.end(.background)) == true)
    #expect((state.begin(.call, playing: true)) == true)
    #expect((!state.end(.call, allowed: false)) == true)
}

@Test func remoteToggleCancelsAutomaticResumeDuringOverlappingInterruptions() {
    var state = PlaybackInterruptions()
    _ = state.begin(.call, playing: true)
    _ = state.begin(.background, playing: false)
    func action(_ command: RemotePlaybackAction) -> RemotePlaybackAction? {
        command.resolved(paused: true, interruptions: state, duration: 60)
    }
    #expect(action(.play) == nil)
    #expect(action(.seek(5)) == nil)
    #expect(action(.toggle) == .pause)
    state.cancelResume()
    #expect(action(.toggle) == nil)
    #expect(state.end(.call) == false)
    #expect(state.end(.background) == false)
    #expect(action(.toggle) == .play)
}

@Test func remoteActionsRequireAValidTimeline() {
    func action(_ command: RemotePlaybackAction, duration: Double = 60) -> RemotePlaybackAction? {
        command.resolved(paused: false, interruptions: PlaybackInterruptions(), duration: duration)
    }
    #expect(action(.toggle) == .pause)
    #expect(action(.play, duration: 0) == nil)
    #expect(action(.seek(.nan)) == nil)
    #expect(action(.seek(-2)) == .seek(0))
    #expect(action(.seek(64)) == .seek(60))
}

@Test func closingCastDoesNotRestartLocalPlaybackDuringACall() {
    var state = PlaybackInterruptions()
    _ = state.begin(.casting, playing: false)
    _ = state.begin(.call, playing: false)
    #expect(state.end(.casting, allowed: false) == false)
    #expect(state.interrupted)
    #expect(state.end(.call) == false)
    #expect(!state.interrupted)
}
