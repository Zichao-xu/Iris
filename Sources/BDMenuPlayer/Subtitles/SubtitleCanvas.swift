import AppKit
import SwiftUI

/// Only the cropped subtitle bitmap is uploaded to Core Animation. No video
/// callbacks, CPU video copies, SwiftUI text layout or per-glyph view hierarchy.
struct SubtitleCanvas: NSViewRepresentable {
    @ObservedObject var subtitles: SubtitleSession
    func makeNSView(context: Context) -> CanvasView {
        let view = CanvasView()
        view.onViewport = { [weak subtitles] width, height in subtitles?.setViewport(width: width, height: height) }
        return view
    }
    func updateNSView(_ view: CanvasView, context: Context) {
        view.aspect = subtitles.aspectRatio
        view.bitmap = subtitles.bitmap
        view.needsLayout = true
    }
    final class CanvasView: NSView {
        var onViewport: ((Int, Int) -> Void)?
        var aspect = 16.0/9.0
        var bitmap: SubtitleBitmap? { didSet { updateImage() } }
        private let imageLayer = CALayer()
        private var picture = CGRect.zero
        override var isFlipped: Bool { true }
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            imageLayer.contentsGravity = .resize
            imageLayer.magnificationFilter = .linear
            layer?.addSublayer(imageLayer)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func layout() {
            super.layout()
            let video = fit(16.0/9.0, in: bounds)
            picture = fit(aspect, in: video)
            let scale = window?.backingScaleFactor ?? 2
            onViewport?(max(1,Int((picture.width*scale).rounded())),max(1,Int((picture.height*scale).rounded())))
            updateFrame()
        }
        override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); needsLayout = true }
        private func updateImage() {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            if let bitmap, let provider = CGDataProvider(data: bitmap.bytes as CFData) {
                imageLayer.contents = CGImage(width: bitmap.width, height: bitmap.height, bitsPerComponent: 8,
                    bitsPerPixel: 32, bytesPerRow: bitmap.width*4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                    provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
            } else { imageLayer.contents = nil }
            updateFrame()
            CATransaction.commit()
        }
        private func updateFrame() {
            guard let bitmap else { return }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            let scaleX=picture.width/Double(bitmap.canvasWidth), scaleY=picture.height/Double(bitmap.canvasHeight)
            imageLayer.frame=CGRect(x:picture.minX+Double(bitmap.x)*scaleX,y:picture.minY+Double(bitmap.y)*scaleY,
                width:Double(bitmap.width)*scaleX,height:Double(bitmap.height)*scaleY)
            CATransaction.commit()
        }
        private func fit(_ aspect: Double, in rect: CGRect) -> CGRect {
            guard aspect > 0 else { return rect }
            var size=CGSize(width:rect.width,height:rect.width/aspect)
            if size.height>rect.height { size=CGSize(width:rect.height*aspect,height:rect.height) }
            return CGRect(x:rect.midX-size.width/2,y:rect.midY-size.height/2,width:size.width,height:size.height)
        }
    }
}
