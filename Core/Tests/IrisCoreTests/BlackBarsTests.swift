import CoreGraphics
import Testing
@testable import IrisCore

struct BlackBarsTests {
    /// A frame that is black apart from the given boxes.
    private func look(_ boxes: [CGRect], width: Int = 640, height: Int = 360) -> BlackBars.Sample? {
        var pixels = [UInt8](repeating: 3, count: width * height * 4)
        for box in boxes {
            for y in Int(box.minY)..<Int(box.maxY) { for x in Int(box.minX)..<Int(box.maxX) { pixels[(y * width + x) * 4 + 1] = 120 } }
        }
        return pixels.withUnsafeBytes { BlackBars.sample($0.baseAddress!, width: width, height: height, stride: width * 4) }
    }
    private let full = CGRect(x: 0, y: 0, width: 640, height: 360)
    private let wide = CGRect(x: 0, y: 44, width: 640, height: 272)

    @Test func recognisesFormats() {
        #expect(look([full]) == .init(empty: .zero, isBar: true))
        #expect(look([wide]) == .init(empty: CGSize(width: 0, height: 44.0 / 360), isBar: true))
        #expect(look([CGRect(x: 80, y: 0, width: 480, height: 360)]) == .init(empty: CGSize(width: 0.125, height: 0), isBar: true))
        #expect(look([CGRect(x: 80, y: 44, width: 480, height: 272)])?.isBar == true)
    }

    @Test func ignoresCardsAndDarkScenes() {
        #expect(look([]) == nil)
        #expect(look([CGRect(x: 250, y: 160, width: 140, height: 40)])?.isBar == false)     // words on black
        #expect(look([CGRect(x: 0, y: 200, width: 640, height: 160)])?.isBar == true)       // one dark half is no bar
        #expect(look([CGRect(x: 0, y: 200, width: 640, height: 160)])?.empty == .zero)
        #expect(look([CGRect(x: 300, y: 50, width: 20, height: 260)])?.isBar == false)      // a lit doorway
    }

    @Test func waitsToGrowAndGivesWayAtOnce() throws {
        let boxed = try #require(look([wide])), whole = try #require(look([full]))
        var bars = BlackBars()
        bars.add(whole)
        #expect(!bars.undecided)
        bars.add(boxed); bars.add(boxed)
        #expect(bars.inset == .zero && bars.undecided)
        bars.add(boxed)
        #expect(!bars.undecided)
        #expect(bars.inset.height > 0.12)
        let kept = bars.inset
        bars.add(try #require(look([CGRect(x: 250, y: 160, width: 140, height: 40)])))
        #expect(bars.inset == kept)                                                       // a card inside keeps the format
        bars.add(whole)
        #expect(bars.inset == .zero)
        for _ in 0..<3 { bars.add(boxed) }
        bars.add(try #require(look([wide, CGRect(x: 200, y: 330, width: 240, height: 16)])))
        #expect(bars.inset == .zero)                                                      // words in the bar are never cut
    }

    @Test func zoomStopsAtTheNearestEdge() throws {
        var bars = BlackBars()
        for _ in 0..<3 { bars.add(try #require(look([wide]))) }
        let phone = CGSize(width: 912, height: 420), tall = CGSize(width: 747, height: 420)
        // 2.35:1 is close enough to the phone to fill it. A 2.95:1 card is not and stops at the sides.
        #expect(abs(bars.zoom(picture: tall, window: phone, canvas: phone, filling: true) - 420 / (420 * 272.0 / 360)) < 0.001)
        #expect(abs(bars.zoom(picture: tall, window: phone, canvas: phone, filling: false) - 912.0 / 747) < 0.001)
        var card = BlackBars()
        for _ in 0..<3 { card.add(try #require(look([CGRect(x: 0, y: 72, width: 640, height: 216)]))) }
        #expect(abs(card.zoom(picture: tall, window: phone, canvas: phone, filling: true) - 912.0 / 747) < 0.001)
        // A film stored without bars gets the same treatment.
        #expect(abs(BlackBars().zoom(picture: CGSize(width: 912, height: 912 / 2.35), window: phone, canvas: phone, filling: true) - 420 / (912 / 2.35)) < 0.001)
        // Portrait and tablets already use the full width.
        #expect(bars.zoom(picture: CGSize(width: 420, height: 236), window: CGSize(width: 420, height: 912), canvas: CGSize(width: 513, height: 236), filling: true) == 1)
        #expect(BlackBars().zoom(picture: tall, window: phone, canvas: phone, filling: true) == 1)
    }
}
