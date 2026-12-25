import QuartzCore
#if os(iOS)
import UIKit
#endif

/// Runs the screen at its fastest rate while something moves, and lets go afterwards so a film sets its own pace.
@MainActor public final class MotionRate: NSObject {
    public static let shared = MotionRate()
    /// Called on every refresh with the rate the system really grants. Low power mode and heat lower it.
    var refreshed: ((Double) -> Void)?

    #if os(iOS)
    private var link: CADisplayLink?
    private var end = 0.0

    public func hold(_ seconds: Double) {
        end = max(end, CACurrentMediaTime() + seconds)
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(refresh))
        let fastest = Float(UIScreen.main.maximumFramesPerSecond)
        link.preferredFrameRateRange = .init(minimum: min(80, fastest), maximum: fastest, preferred: fastest)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func refresh(_ link: CADisplayLink) {
        let interval = link.targetTimestamp - link.timestamp
        if interval > 0 { refreshed?((1 / interval).rounded()) }
        guard link.timestamp > end else { return }
        link.invalidate()
        self.link = nil
    }
    #else
    public func hold(_ seconds: Double) {}
    #endif
}
