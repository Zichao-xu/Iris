import IrisCore
import SwiftUI

struct CastPanel: View {
    let player: DiscPlayer
    @Binding var interruptions: PlaybackInterruptions
    @Environment(\.scenePhase) private var phase
    @State private var address = ""
    @State private var renderer: DLNARenderer?
    @State private var task: Task<Void, Never>?
    @State private var relay: CastRelay?
    @State private var status = ""
    @State private var casting = false
    @State private var sentPlay = false
    @FocusState private var editing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let renderer {
                Label(renderer.name, systemImage: "tv").lineLimit(2)
                if task == nil {
                    Button { start(renderer) } label: { Text("从头投屏").card(true) }
                    Button("更换设备") { self.renderer = nil; status = "" }
                }
            } else {
                TextField("电视的局域网 IP 地址", text: $address)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focused($editing).submitLabel(.search).onSubmit { find() }
                    .padding(12).background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
                    .disabled(task != nil)
                if task == nil {
                    Button { find() } label: { Text("查找设备").card(false) }
                        .disabled(address.isEmpty).opacity(address.isEmpty ? 0.5 : 1)
                }
            }
            if !status.isEmpty { Text(status).foregroundStyle(.secondary) }
            if task != nil {
                Button { stop() } label: { Text(casting ? "停止投屏" : "取消").card(false) }
            }
            Text("电视需开启 DLNA 播放，支持当前文件格式。也可输入设备描述网址。投送完整文件，请保持 Iris 在前台，关闭此面板会停止投屏。本机保留原进度。")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .onDisappear { stop() }
        .onChange(of: phase) { if phase == .background { stop() } }
    }

    private func find() {
        guard task == nil, !address.isEmpty else { return }
        editing = false
        status = "正在查找电视…"
        task = Task { @MainActor in
            do {
                let device = try await DLNARenderer.find(address)
                guard !Task.isCancelled else { return }
                renderer = device
                status = ""
            } catch {
                guard !Task.isCancelled else { return }
                status = (error as? URLError)?.code == .badURL ? "请输入局域网 IPv4 地址或 HTTP 设备描述网址" : "未找到可投屏的电视，请检查地址和局域网权限"
            }
            task = nil
        }
    }

    private func start(_ device: DLNARenderer) {
        guard task == nil, !interruptions.interrupted, let media = player.castMedia else {
            status = "当前无法投屏，请返回播放页检查片源"
            return
        }
        casting = true
        _ = interruptions.begin(.casting, playing: false)
        if !player.isPaused { player.togglePause() }
        status = "正在连接电视…"
        task = Task { @MainActor in
            do {
                let size = try await media.size()
                try Task.checkCancellation()
                let stream = try CastRelay(peer: device.peer, media: media, total: size)
                relay = stream
                let url = try await stream.start(address: device.local)
                try Task.checkCancellation()
                try await device.command("SetAVTransportURI", "<CurrentURI>\(url)</CurrentURI><CurrentURIMetaData></CurrentURIMetaData>")
                try Task.checkCancellation()
                sentPlay = true
                try await device.command("Play", "<Speed>1</Speed>")
                try Task.checkCancellation()
                status = "等待电视读取影片…"
                let deadline = ContinuousClock.now + .seconds(15)
                while !stream.delivered {
                    guard !stream.failed, ContinuousClock.now < deadline else { throw URLError(.timedOut) }
                    try await Task.sleep(for: .milliseconds(200))
                }
                status = "正在向电视传送影片"
                while !stream.failed {
                    try await Task.sleep(for: .seconds(3))
                    let ended = try? await device.ended()
                    try Task.checkCancellation()
                    if ended == true {
                        sentPlay = false
                        stop()
                        status = "电视已停止播放"
                        return
                    }
                }
                throw URLError(.cannotOpenFile)
            } catch {
                guard !Task.isCancelled else { return }
                stop()
                status = "投屏未完成，请检查电视支持的格式和网络连接"
            }
        }
    }

    private func stop() {
        task?.cancel()
        task = nil
        relay?.close()
        relay = nil
        if casting {
            _ = interruptions.end(.casting, allowed: false)
            if sentPlay, let renderer { Task { _ = try? await renderer.command("Stop") } }
        }
        sentPlay = false
        casting = false
        status = ""
    }
}
