import AVFoundation
import IrisCore
import SwiftUI

@main struct IrisApp: App {
    @UIApplicationDelegateAdaptor private var orientation: Orientation
    @State private var store = ServerStore()

    init() { try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback) }

    var body: some Scene {
        WindowGroup { HomeView().environment(store).tint(.klein) }
    }
}

/// Holds a phone in landscape while a disc plays. SwiftUI has no way to ask for this.
final class Orientation: NSObject, UIApplicationDelegate {
    private static var allowed: UIInterfaceOrientationMask = .allButUpsideDown

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        UIDevice.current.userInterfaceIdiom == .phone ? Self.allowed : .all
    }
    static func lock(_ orientations: UIInterfaceOrientationMask) {
        allowed = orientations
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        var top = scene.keyWindow?.rootViewController
        while let next = top {
            next.setNeedsUpdateOfSupportedInterfaceOrientations()
            top = next.presentedViewController
        }
        // Freed, the phone would stay sideways until it is moved, so turn it back.
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: orientations.contains(.portrait) ? .portrait : orientations))
    }
}

extension Color {
    static let klein = Color(red: 0, green: 0.184, blue: 0.655)
}
