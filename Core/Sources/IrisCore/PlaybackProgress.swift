import Foundation
import CIrisDisc

/// One instance per open player. Only actual content clocks enter this store.
@MainActor final class PlaybackProgress {
    private let defaults: UserDefaults
    private var current: String?
    private var pending: Double?
    private var position: Double?
    private var saved: Double = 0
    private var opened = Set<String>()
    private var userSought = false
    private var bookmark: iris_bookmark?

    func lastDiscPosition(_ id: String) -> iris_bookmark? {
        guard let values = defaults.array(forKey: "iris.disc." + id) as? [NSNumber], values.count == 5 else { return nil }
        return iris_bookmark(title: values[0].int32Value, playlist: values[1].int32Value,
                             item: values[2].int32Value, clip: values[3].int32Value, elapsed_ms: values[4].int64Value)
    }

    func recordDisc(_ id: String, mark: iris_bookmark, time: Double, duration: Double) {
        guard mark.title != 0, mark.title != 0xffff, mark.playlist >= 0, mark.item >= 0,
              mark.clip >= 0, mark.elapsed_ms >= 0, time > 0, duration > 0 else { return }
        current = "iris.disc." + id
        let changed = bookmark?.playlist != mark.playlist || bookmark?.item != mark.item
        if changed { saved = -1 }
        bookmark = mark
        position = duration - time <= 1 ? 0 : time
        if changed || position == 0 || abs(time - saved) >= 5 { flush() }
    }

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func manualSeek() {
        pending = nil
        userSought = true
    }

    func sample(id: String, time: Double, duration: Double) -> Double? {
        guard time.isFinite, duration.isFinite, duration > 0, time >= 0 else { return nil }
        let key = "iris.progress." + id
        if current != key {
            flush()
            current = key
            position = nil
            saved = defaults.double(forKey: key)
            pending = nil
            if opened.insert(key).inserted && !userSought && saved > 0 && saved < duration - 1 {
                pending = saved
                return saved
            }
        }
        userSought = false
        // Ignore frames queued before the seek, including on immediate close.
        if let target = pending {
            guard time >= target - 1 else { return nil }
            pending = nil
        }
        // The source clock may stop just short of duration on the last frame.
        position = duration - time <= 1 ? 0 : time
        if position == 0 || abs(time - saved) >= 5 { flush() }
        return nil
    }

    func finish() {
        guard let current else { return }
        defaults.removeObject(forKey: current)
        position = nil
        pending = nil
        saved = 0
        bookmark = nil
    }

    func flush() {
        guard let current, let position, position != saved else { return }
        if position == 0 { defaults.removeObject(forKey: current) }
        else if let m = bookmark {
            defaults.set([Int64(m.title), Int64(m.playlist), Int64(m.item), Int64(m.clip), m.elapsed_ms], forKey: current)
        } else { defaults.set(position, forKey: current) }
        saved = position
    }
}

/// Only the system event that paused playback can make it eligible to resume.
public struct PlaybackInterruptions: Equatable {
    public enum Reason: Hashable { case background, call, casting }
    private var pending: Set<Reason> = []
    private var resume = false
    public init() {}

    public mutating func begin(_ reason: Reason, playing: Bool) -> Bool {
        if pending.isEmpty { resume = playing }
        pending.insert(reason)
        return playing
    }

    public mutating func end(_ reason: Reason, allowed: Bool = true) -> Bool {
        guard pending.remove(reason) != nil else { return false }
        if !allowed { resume = false }
        guard pending.isEmpty else { return false }
        defer { resume = false }
        return resume
    }

    public var interrupted: Bool { !pending.isEmpty }
    public var resumePending: Bool { resume }
    public mutating func cancelResume() { resume = false }
}

/// A headset toggle during a system pause means "stay paused" if playback
/// would otherwise resume. A second toggle must not bypass the interruption.
public enum RemotePlaybackAction: Equatable {
    case play, pause, toggle, seek(Double)

    public func resolved(paused: Bool, interruptions: PlaybackInterruptions,
                         duration: Double) -> RemotePlaybackAction? {
        guard duration.isFinite, duration > 0 else { return nil }
        switch self {
        case .pause:
            return .pause
        case .toggle where !paused || interruptions.resumePending:
            return .pause
        case .toggle, .play:
            return interruptions.interrupted ? nil : .play
        case .seek(let seconds):
            guard !interruptions.interrupted, seconds.isFinite else { return nil }
            return .seek(min(duration, max(0, seconds)))
        }
    }
}
