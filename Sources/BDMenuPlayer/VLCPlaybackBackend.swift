import CVLCBridge
import Foundation

actor VLCCommandActor {
    private var bridge: OpaquePointer?

    init(pluginPath: String) {
        bridge = pluginPath.withCString { vlcbridge_create($0) }
    }

    isolated deinit {
        if let bridge { vlcbridge_destroy(bridge) }
    }

    func isReady() -> Bool { bridge != nil }

    func bridgeAddress() -> UInt? {
        bridge.map { UInt(bitPattern: $0) }
    }

    func play(discPath: String) -> (result: Int32, error: String?) {
        guard let bridge else { return (-1, "无法初始化播放器") }
        let result = discPath.withCString { vlcbridge_play_bluray(bridge, $0) }
        return (result, error(fallback: "播放失败"))
    }

    func stop() {
        guard let bridge else { return }
        vlcbridge_stop(bridge)
    }

    func setDiscCaptionsHidden(_ hidden: Bool) {
        guard let bridge else { return }
        vlcbridge_set_disc_captions_hidden(bridge, hidden ? 1 : 0)
    }

    func togglePause() {
        guard let bridge else { return }
        vlcbridge_toggle_pause(bridge)
    }

    func navigate(_ navigation: Int) {
        guard let bridge else { return }
        let value: VLCBridgeNavigation = switch navigation {
        case 1: VLCBridgeNavigateUp
        case 2: VLCBridgeNavigateDown
        case 3: VLCBridgeNavigateLeft
        case 4: VLCBridgeNavigateRight
        case 5: VLCBridgeNavigatePopup
        default: VLCBridgeNavigateActivate
        }
        vlcbridge_navigate(bridge, value)
    }

    func playerState() -> Int32 {
        guard let bridge else { return 7 }
        return vlcbridge_player_state(bridge)
    }

    func hasVideoOutput() -> Bool {
        guard let bridge else { return false }
        return vlcbridge_has_video_output(bridge) != 0
    }

    func frameRate() -> Double {
        guard let bridge else { return 24 }
        return vlcbridge_player_frame_rate(bridge)
    }

    func titleIndex() -> Int {
        guard let bridge else { return -1 }
        return Int(vlcbridge_player_title(bridge))
    }

    func playbackTimeMilliseconds() -> Int64 {
        guard let bridge else { return -1 }
        return vlcbridge_player_time(bridge)
    }

    func playbackLengthMilliseconds() -> Int64 {
        guard let bridge else { return -1 }
        return vlcbridge_player_length(bridge)
    }

    func setPlaybackTime(milliseconds: Int64) {
        guard let bridge else { return }
        vlcbridge_set_player_time(bridge, milliseconds)
    }

    func previousChapter() {
        guard let bridge else { return }
        vlcbridge_previous_chapter(bridge)
    }

    func nextChapter() {
        guard let bridge else { return }
        vlcbridge_next_chapter(bridge)
    }

    func audioState() -> (volume: Int32, muted: Bool) {
        guard let bridge else { return (100, false) }
        return (vlcbridge_audio_volume(bridge), vlcbridge_audio_muted(bridge) != 0)
    }

    func setVolume(_ volume: Int32) {
        guard let bridge else { return }
        vlcbridge_set_audio_volume(bridge, volume)
    }

    func toggleMute() {
        guard let bridge else { return }
        vlcbridge_toggle_audio_mute(bridge)
    }

    func logErrors() -> String {
        guard let bridge else { return "" }
        var buffer = [CChar](repeating: 0, count: 1024)
        vlcbridge_copy_log_errors(bridge, &buffer, buffer.count)
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private func error(fallback: String) -> String {
        guard let bridge, let error = vlcbridge_last_error(bridge) else { return fallback }
        return String(cString: error)
    }
}

