import Foundation

/// A read-only clock sample. Subtitles may consume it, never control playback.
struct PlaybackSnapshot: Equatable, Sendable {
    let timeMilliseconds: Int64
    let sampledAt: TimeInterval
    let isPlaying: Bool
    let isContent: Bool
    let titleIndex: Int
    let durationMilliseconds: Int64
    var framesPerSecond: Double = 24
    static let idle = Self(timeMilliseconds: 0, sampledAt: 0, isPlaying: false, isContent: false, titleIndex: -1, durationMilliseconds: 0)
    func time(at uptime: TimeInterval) -> Int64 {
        guard isPlaying else { return timeMilliseconds }
        // Bound interpolation when the backend stops reporting; never run a
        // subtitle animation indefinitely on a stalled or buffering stream.
        return timeMilliseconds + Int64(max(0, min(0.3, uptime - sampledAt)) * 1000)
    }
    func paused(at time: Int64) -> Self {
        Self(timeMilliseconds: max(0,time), sampledAt: ProcessInfo.processInfo.systemUptime,
            isPlaying: false, isContent: isContent, titleIndex: titleIndex, durationMilliseconds: durationMilliseconds, framesPerSecond: framesPerSecond)
    }
}
