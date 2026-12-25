import AVFoundation
import MediaPlayer
import SwiftUI
import IrisCore
import IrisMPV

/// Keep the system controls scoped to the visible player's lifetime.
@MainActor final class SystemPlayback {
    typealias Action = RemotePlaybackAction
    private static weak var owner: SystemPlayback?
    private var registrations: [(MPRemoteCommand, Any)] = []
    private var action: ((Action) -> MPRemoteCommandHandlerStatus)?

    func bind(_ handler: @escaping (Action) -> MPRemoteCommandHandlerStatus) {
        Self.owner?.unbind()
        Self.owner = self
        action = handler
        let center = MPRemoteCommandCenter.shared()
        func register(_ command: MPRemoteCommand, _ map: @escaping (MPRemoteCommandEvent) -> Action?) {
            command.isEnabled = false
            let token = command.addTarget { [weak self] event in
                guard let request = map(event) else { return .commandFailed }
                guard event.command.isEnabled else { return .noActionableNowPlayingItem }
                // The event must be applied to the same player before reporting success.
                let handle = { @MainActor [weak self] in
                    self?.action?(request) ?? .noActionableNowPlayingItem
                }
                if Thread.isMainThread { return MainActor.assumeIsolated { handle() } }
                return DispatchQueue.main.sync { handle() }
            }
            registrations.append((command, token))
        }
        register(center.playCommand) { _ in .play }
        register(center.pauseCommand) { _ in .pause }
        register(center.togglePlayPauseCommand) { _ in .toggle }
        register(center.changePlaybackPositionCommand) { event in
            guard let position = event as? MPChangePlaybackPositionCommandEvent else { return nil }
            return .seek(position.positionTime)
        }
    }

    private var lastRoute: [String] = []
    private var lastRequest: Int?
    func configureAudio(_ engine: MPVEngine) {
        let session = AVAudioSession.sharedInstance()
        guard let target = MPVEngine.outputChannels(source: engine.decodedChannels,
                                                     maximum: session.maximumOutputNumberOfChannels) else { return }
        let outputs = session.currentRoute.outputs.map(\.uid)
        guard !outputs.isEmpty, lastRequest != target || lastRoute != outputs else { return }
        lastRoute = outputs
        lastRequest = target
        if target > 2 || session.preferredOutputNumberOfChannels > 2 {
            do { try session.setPreferredOutputNumberOfChannels(target) }
            catch {
                engine.requestChannels(2)
                return
            }
        }
        engine.requestChannels(target)
    }

    func publish(_ player: DiscPlayer, title: String, rate: Double, interruptions: PlaybackInterruptions) {
        guard Self.owner === self else { return }
        let center = MPNowPlayingInfoCenter.default()
        let commands = MPRemoteCommandCenter.shared()
        let ready = player.failure == nil && !player.menuVisible && !player.isOpening
            && player.duration.isFinite && player.duration > 0
        let available = ready && !interruptions.interrupted
        func enable(_ command: MPRemoteCommand, _ enabled: Bool) {
            if command.isEnabled != enabled { command.isEnabled = enabled }
        }
        enable(commands.playCommand, available)
        enable(commands.pauseCommand, available || (ready && interruptions.resumePending))
        enable(commands.togglePlayPauseCommand, commands.pauseCommand.isEnabled)
        enable(commands.changePlaybackPositionCommand, available)
        guard ready else {
            center.nowPlayingInfo = nil
            return
        }
        center.nowPlayingInfo = [
            MPMediaItemPropertyTitle: player.discTitle ?? title,
            MPMediaItemPropertyPlaybackDuration: player.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: min(player.displayTime, player.duration),
            MPNowPlayingInfoPropertyDefaultPlaybackRate: rate,
            MPNowPlayingInfoPropertyPlaybackRate: player.isPaused || player.waitingForSource || interruptions.interrupted ? 0 : rate,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue
        ]
    }

    func unbind() {
        for (command, token) in registrations {
            command.removeTarget(token)
            if Self.owner === self { command.isEnabled = false }
        }
        registrations.removeAll()
        action = nil
        if Self.owner === self {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            Self.owner = nil
        }
    }
}

/// Use the route's own volume control. Some external outputs have fixed volume.
@MainActor final class RouteVolume {
    weak var view: MPVolumeView?
    var level: Double { Double(AVAudioSession.sharedInstance().outputVolume) }
    private var slider: UISlider? {
        view?.subviews.compactMap { $0 as? UISlider }.first(where: { !$0.isHidden && $0.isEnabled })
    }
    var adjustable: Bool { slider != nil }
    func update(_ level: Double) -> Bool {
        guard let slider else { return false }
        slider.setValue(Float(level), animated: false)
        slider.sendActions(for: .valueChanged)
        return true
    }
}

struct VolumeControl: UIViewRepresentable {
    let route: RouteVolume
    func makeUIView(context: Context) -> MPVolumeView {
        let control = MPVolumeView()
        route.view = control
        return control
    }
    func updateUIView(_ view: MPVolumeView, context: Context) {}
}
