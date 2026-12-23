import AVFoundation
import IrisCore
import IrisMPV
import SwiftUI

@main struct IrisApp: App {
    @State private var store = ServerStore()

    init() { try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback) }

    var body: some Scene {
        WindowGroup { ImmersivePlayer(store: store) }
    }
}

/// The player stays on screen while the viewer browses or switches sources.
struct ImmersivePlayer: View {
    let store: ServerStore
    @State private var location: SourceLocation
    @State private var browsing = true
    @State private var playing: Playback?

    init(store: ServerStore) {
        self.store = store
        if store.servers.count == 1, let server = store.servers.first {
            _location = State(initialValue: .folder(server, ""))
        } else {
            _location = State(initialValue: .servers)
        }
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let playing {
                PlayerView(name: playing.name, player: playing.player,
                           browse: { browsing = true }, dismiss: stop)
                    .id(ObjectIdentifier(playing.player))
                    .allowsHitTesting(!browsing)
                    .accessibilityHidden(browsing)
            }
            if browsing {
                if playing != nil {
                    Color.black.opacity(0.24).ignoresSafeArea()
                        .onTapGesture { browsing = false }
                }
                HStack(spacing: 0) {
                    if playing == nil { IdleDisc() }
                    else { Spacer(minLength: 0) }
                    SourcePanel(store: store, location: $location, close: playing == nil ? nil : { browsing = false },
                                play: play)
                        .frame(maxWidth: 354)
                        .padding(.vertical, 12).padding(.horizontal, 12)
                }
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.18), value: browsing)
        .preferredColorScheme(.dark)
        .statusBarHidden().persistentSystemOverlays(.hidden)
        .onChange(of: playing != nil) { _, active in
            UIApplication.shared.isIdleTimerDisabled = active
        }
        .onDisappear { stop() }
    }

    private func play(_ server: WebDAVServer, _ path: String, _ file: String?) {
        playing?.close()
        let client = store.client(for: server)
        let source = WebDAVDiscSource(client: client, path: path)
        let engine = MPVEngine(screen: UIScreen.main.nativeBounds.size)
        let player = file.map { DiscPlayer(source: source, file: $0, engine: engine) }
            ?? DiscPlayer(source: source, engine: engine)
        let title = file ?? "蓝光原盘"
        playing = Playback(name: title, player: player, client: client)
        browsing = false
    }

    private func stop() {
        playing?.close()
        playing = nil
        browsing = true
    }

    private struct Playback {
        let name: String
        let player: DiscPlayer
        let client: WebDAVClient
        @MainActor func close() {
            player.close()
            client.invalidate()
        }
    }
}

private struct IdleDisc: View {
    var body: some View {
        GeometryReader { space in
            let size = min(space.size.width, space.size.height)
            let rim = AngularGradient(colors: [.black, .white, .gray, .black, .white, .gray, .black], center: .center)
            ZStack {
                Circle().fill(rim).opacity(0.14)
                    .overlay(Circle().stroke(rim, lineWidth: 1).opacity(0.4))
                Circle().stroke(rim, lineWidth: size * 0.012).padding(size * 0.04).opacity(0.22)
                Circle().fill(.black).padding(size * 0.18)
                    .overlay(Circle().stroke(rim, lineWidth: 1).padding(size * 0.18))
                Text("Iris").font(.system(size: size * 0.115, weight: .semibold, design: .rounded))
            }
            .frame(width: size * 0.8, height: size * 0.8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
