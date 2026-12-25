// From the repository root:
// xcrun swiftc iOS/Sources/PlayerViewport.swift scripts/check-iris-camera.swift -o "$TMPDIR/iris-camera" && "$TMPDIR/iris-camera"
import SwiftUI

@main enum CheckCamera {
    static func main() {
        var count = 0
        func check(_ camera: PlayerCamera, _ frame: CGRect, _ expected: CGFloat) {
            let actual = camera.overlap(frame)
            precondition(actual == expected, "frame \(frame), camera \(camera.rect), expected \(expected), got \(actual)")
            count += 1
        }

        // iPhone Air landscape with a 68 pt horizontal inset. Test the same
        // panel passing a sensor, its opposite edge and an unoccluded window.
        let width: CGFloat = 912
        let depth: CGFloat = 68
        let margin: CGFloat = 18
        for right in [false,true] {
            var camera = PlayerCamera()
            camera.right = right
            camera.rect = CGRect(x: right ? width-depth : 0, y: 120, width: depth, height: 180)
            let row = CGRect(x: right ? width-338 : margin, y: 180, width: 320, height: 44)
            check(camera, row, depth-margin)
            check(camera, row.offsetBy(dx: 0, dy: -120), 0)
            check(camera, row.offsetBy(dx: 0, dy: 120), 0)
            check(camera, row.offsetBy(dx: right ? -556 : 556, dy: 0), 0)
            check(PlayerCamera(), row, 0)
            // Animated drawer must never reserve more than the sensor itself.
            for delta in stride(from: 0, through: width, by: 1) {
                let moving = row.offsetBy(dx: right ? delta : -delta, dy: 0)
                let amount = camera.overlap(moving)
                precondition(amount >= 0 && amount <= depth)
                count += 1
            }
        }
        print("通过 \(count) 项边缘布局检查")
    }
}
