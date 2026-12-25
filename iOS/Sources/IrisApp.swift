import AVFoundation
import IrisCore
import IrisMPV
import SwiftUI

private final class OrientationDelegate: NSObject, UIApplicationDelegate {
    static var mask: UIInterfaceOrientationMask = .portrait

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        UIDevice.current.userInterfaceIdiom == .phone ? Self.mask : .all
    }

    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        if session.role == .windowApplication { configuration.delegateClass = SceneDelegate.self }
        return configuration
    }
}

/// Follows the side the camera is on. SwiftUI sees no change when a phone flips between the two landscapes.
private final class SceneDelegate: NSObject, UIWindowSceneDelegate, ObservableObject {
    @Published private(set) var cameraOnRight: Bool?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        if let scene = scene as? UIWindowScene { update(scene.effectiveGeometry.interfaceOrientation) }
    }

    @available(iOS 26.0, *)
    func windowScene(_ scene: UIWindowScene, didUpdateEffectiveGeometry previous: UIWindowScene.Geometry) {
        update(scene.effectiveGeometry.interfaceOrientation)
    }

    @available(iOS, deprecated: 26.0)
    func windowScene(_ scene: UIWindowScene, didUpdate previous: any UICoordinateSpace,
                     interfaceOrientation: UIInterfaceOrientation, traitCollection: UITraitCollection) {
        update(scene.interfaceOrientation)
    }

    private func update(_ orientation: UIInterfaceOrientation) {
        let side = UIDevice.current.userInterfaceIdiom == .phone && orientation.isLandscape ? orientation == .landscapeLeft : nil
        if side != cameraOnRight { cameraOnRight = side }
    }
}

@main struct IrisApp: App {
    @UIApplicationDelegateAdaptor(OrientationDelegate.self) private var orientation
    @State private var store = ServerStore()

    init() {
        #if targetEnvironment(simulator)
        // MTLSimDevice traps when importing host memory for subtitle textures.
        // Restrict simulator extensions to WSI (2) and portability (4).
        setenv("MVK_CONFIG_ADVERTISE_EXTENSIONS", "6", 0)
        #endif
        // Enable diagnostics on request without overriding subsequent in-app changes.
        if ProcessInfo.processInfo.arguments.contains("--show-playback-info") {
            UserDefaults.standard.set(true, forKey: PlayerView.detailsKey)
        }
        let audio = AVAudioSession.sharedInstance()
        try? audio.setCategory(.playback, mode: .moviePlayback)
        try? audio.setSupportsMultichannelContent(true)
    }

    var body: some Scene {
        WindowGroup { ImmersivePlayer(store: store) }
    }
}

/// The player stays on screen while the viewer browses or switches sources.
struct ImmersivePlayer: View {
    let store: ServerStore
    @State private var location: SourceLocation = .add
    @State private var browsing = true
    @State private var playing: Playback?
    @State private var startup = true

    @AppStorage("player.landscape") private var landscape = true
    @State private var forcedPortrait = false
    @EnvironmentObject private var scene: SceneDelegate
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var orientation: UIInterfaceOrientationMask {
        if home { return .portrait }
        if playing != nil && !browsing && forcedPortrait { return .portrait }
        return playing == nil || browsing || landscape ? .landscape : .allButUpsideDown
    }
    private var home: Bool {
        playing == nil && location == .add
    }

    var body: some View {
        GeometryReader { window in
            layers
                .environment(\.playerCamera, PlayerCamera(window: window, right: scene.cameraOnRight))
                .ignoresSafeArea(.container, edges: home ? [] : .horizontal)
        }
    }

    private var layers: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let playing {
                PlayerView(name: playing.name, player: playing.player, engine: playing.engine, client: playing.client,
                           browse: { browsing = true }, dismiss: stop,
                           returnToLogin: { stop(); location = .add },
                           hasDirectory: playing.origin != .add,
                           rotate: { forcedPortrait.toggle() },
                           lastRecovery: playing.recoveredAt,
                           versionFolder: playing.file == nil ? nil : playing.path,
                           switchVersion: { try await changeVersion($0, from: playing) },
                           retry: { automatic in
                               if automatic {
                                   let result = await playing.player.checkRecovery(client: playing.client, path: playing.path, file: playing.file)
                                   guard result == .ready else { return result }
                               }
                               guard !Task.isCancelled, self.playing?.player === playing.player, !browsing else { return .unavailable }
                               open(playing.client.server, playing.path, playing.file, recoveredAt: automatic ? playing.player.time : nil)
                               return .ready
                           })
                    .id(ObjectIdentifier(playing.player))
                    .allowsHitTesting(!browsing)
                    .accessibilityHidden(browsing)
            }
            if home {
                AddServerView(home: true, startup: startup, connected: connected)
                    .environment(store)
            } else if browsing {
                if playing != nil {
                    Color.black.opacity(0.24).ignoresSafeArea()
                        .onTapGesture { browsing = false }
                }
                HStack(spacing: 0) {
                    if playing == nil { IdleDisc() }
                    else { Spacer(minLength: 0) }
                    SourcePanel(store: store, location: $location, close: playing == nil ? nil : { browsing = false },
                                connected: connected, play: play)
                        .frame(maxWidth: 354)
                        .padding(12)
                }
                .transition(reduceMotion ? .opacity : AnyTransition.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .motion(value: browsing)
        .motion(value: location)
        .preferredColorScheme(.dark)
        .statusBarHidden(!home).persistentSystemOverlays(home ? .automatic : .hidden)
        .onChange(of: orientation, initial: true) { _, mask in
            guard UIDevice.current.userInterfaceIdiom == .phone else { return }
            OrientationDelegate.mask = mask
            for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask))
            }
        }
        .onChange(of: playing != nil) { _, active in
            UIApplication.shared.isIdleTimerDisabled = active
        }
        .onDisappear { stop() }
    }

    private func connected(_ server: WebDAVServer, disc: String?) {
        startup = false
        if let disc {
            location = .add
            play(server, disc, nil)
        } else {
            location = .folder(server, "")
        }
    }

    private func play(_ server: WebDAVServer, _ path: String, _ file: String?) {
        open(server, path, file, recoveredAt: nil)
    }

    private func open(_ server: WebDAVServer, _ path: String, _ file: String?, recoveredAt: Double?, startAt: Double? = nil, paused: Bool = false) {
        if recoveredAt == nil && startAt == nil { forcedPortrait = false }
        playing?.close()
        let client = store.client(for: server)
        let source = WebDAVDiscSource(client: client, path: path)
        let engine = MPVEngine(screen: UIScreen.main.nativeBounds.size)
        let player = file.map { DiscPlayer(source: source, file: $0, engine: engine, rememberPosition: true, startAt: startAt) }
            ?? DiscPlayer(source: source, engine: engine, rememberPosition: true)
        if paused { player.togglePause() }
        let title = file ?? "蓝光原盘"
        playing = Playback(recoveredAt: recoveredAt, name: title, path: path, file: file, player: player, engine: engine, client: client, origin: location)
        browsing = false
    }

    private func changeVersion(_ version: VideoVersion, from old: Playback) async throws {
        guard playing?.player === old.player, !browsing else { throw CancellationError() }
        let source = WebDAVDiscSource(client: old.client, path: old.path)
        let probe = DiscPlayer(source: source, file: version.id, engine: MPVEngine(headless: true))
        defer { probe.close() }
        try await probe.validateVersion(version, matching: old.player)
        guard playing?.player === old.player, !browsing, UIApplication.shared.applicationState == .active else {
            throw CancellationError()
        }
        open(old.client.server, old.path, version.id, recoveredAt: nil,
             startAt: old.player.time, paused: old.player.isPaused)
    }

    private func stop() {
        // Browsing while watching must not change the return destination.
        if let origin = playing?.origin {
            if case .folder(let server, _) = origin, !store.servers.contains(server) {
                location = .add
            } else {
                location = origin
            }
        }
        playing?.close()
        playing = nil
        browsing = true
    }

    private struct Playback {
        let recoveredAt: Double?
        let name: String
        let path: String
        let file: String?
        let player: DiscPlayer
        let engine: MPVEngine
        let client: WebDAVClient
        let origin: SourceLocation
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
