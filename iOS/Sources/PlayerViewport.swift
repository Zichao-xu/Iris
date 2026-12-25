import SwiftUI

/// One coordinate system for the movie, overlays and both drawers. UIKit gives us
/// the sensor-side inset but not the sensor outline. Keep the same conservative
/// centre band as the floating dot, including half a touch target at each end.
struct PlayerCamera: Equatable, Sendable {
    static let target: CGFloat = 44
    var rect: CGRect = .null
    var right = false

    init() {}
    init(window: GeometryProxy, right: Bool?) {
        guard let right else { return }
        let safe = window.safeAreaInsets
        let depth = right ? safe.trailing : safe.leading
        guard depth > 0 else { return }
        let frame = window.frame(in: .global)
        let mid = frame.midY + (safe.bottom - safe.top)/2
        let radius = depth + Self.target/2
        self.right = right
        rect = CGRect(x: right ? frame.maxX : frame.minX - depth,
                      y: mid-radius, width: depth, height: radius*2)
    }

    func local(to frame: CGRect) -> CGRect {
        guard rect.intersects(frame) else { return .null }
        return rect.offsetBy(dx: -frame.minX, dy: -frame.minY)
    }

    func overlap(_ frame: CGRect) -> CGFloat {
        guard rect.intersects(frame) else { return 0 }
        return rect.intersection(frame).width.rounded(.up)
    }
}

private struct CameraKey: EnvironmentKey { static let defaultValue = PlayerCamera() }
extension EnvironmentValues {
    var playerCamera: PlayerCamera {
        get { self[CameraKey.self] }
        set { self[CameraKey.self] = newValue }
    }
}

/// Measure outside the padding so moving a control cannot undo its own clearance.
private struct ClearCamera: ViewModifier {
    @Environment(\.playerCamera) private var camera
    var trailingObstacle: CGRect
    @State private var inset: CGFloat = 0

    func body(content: Content) -> some View {
        content.padding(camera.right || !trailingObstacle.isNull ? .trailing : .leading, inset)
            .onGeometryChange(for: CGFloat.self) { proxy in
                let frame = proxy.frame(in: .global)
                let cutout = camera.overlap(frame)
                guard trailingObstacle.intersects(frame) else { return cutout }
                return max(cutout, frame.maxX - trailingObstacle.minX)
            } action: { inset = $0 }
    }
}
extension View {
    func clearCamera(avoidingTrailing obstacle: CGRect = .null) -> some View {
        modifier(ClearCamera(trailingObstacle: obstacle))
    }
}

/// A trailing drawer keeps its full width. Only rows currently passing the
/// camera shorten. Measure heights at the constrained width so scrolling a
/// multiline row past the camera cannot change the scroll position.
struct PlayerRows<Content: View>: View {
    @Environment(\.playerCamera) private var camera
    @State private var origin: CGPoint = .zero
    var spacing: CGFloat
    @ViewBuilder var content: () -> Content

    var body: some View {
        layout { content() }
            .onGeometryChange(for: CGPoint.self) { proxy in
                guard camera.right, !camera.rect.isNull else { return .zero }
                return proxy.frame(in: .global).integral.origin
            } action: { origin = $0 }
    }

    private var layout: AnyLayout {
        if camera.right, !camera.rect.isNull {
            return AnyLayout(Rows(spacing: spacing, camera: camera, origin: origin))
        }
        return AnyLayout(VStackLayout(alignment: .leading, spacing: spacing))
    }

    private struct Rows: Layout {
        let spacing: CGFloat
        let camera: PlayerCamera
        let origin: CGPoint

        private func measure(_ width: CGFloat, _ views: Subviews, place: CGRect?) -> CGFloat {
            // Never use the animated x position for the height proposal. During
            // slide-in the stack starts entirely outside the window.
            let narrow = max(0, width-camera.rect.width)
            var y: CGFloat = 0
            for view in views {
                let height = view.sizeThatFits(.init(width: narrow, height: nil)).height
                if let bounds = place {
                    let row = CGRect(x: origin.x, y: origin.y+y, width: width, height: height)
                    let available = max(0, width-camera.overlap(row))
                    view.place(at: CGPoint(x: bounds.minX, y: bounds.minY+y+height/2),
                               anchor: .leading, proposal: .init(width: available, height: height))
                }
                y += height + spacing
            }
            return max(0,y-spacing)
        }
        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
            return CGSize(width: width, height: measure(width, subviews, place: nil))
        }
        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            _ = measure(bounds.width, subviews, place: bounds)
        }
    }
}
