import CoreGraphics
import Foundation
import Testing
@testable import Screendrop

/// Choosing the part of the screen to record.
struct AreaGeometryTests {
    private typealias Area = RecordingAreaGeometry
    private let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)

    @Test func theFarSideStaysPut() {
        let rect = CGRect(x: 100, y: 100, width: 400, height: 300)
        #expect(Area.resized(rect, handle: .right, to: CGPoint(x: 700, y: 0), ratio: nil, in: screen) == CGRect(x: 100, y: 100, width: 600, height: 300))
        #expect(Area.resized(rect, handle: .bottomLeft, to: CGPoint(x: 50, y: 60), ratio: nil, in: screen) == CGRect(x: 50, y: 60, width: 450, height: 340))
        let folded = Area.resized(rect, handle: .left, to: CGPoint(x: 900, y: 0), ratio: nil, in: screen)
        #expect(folded.width == Area.minimumSide && folded.maxX == 500, "an edge stops before the other")
    }

    @Test func drawing() {
        #expect(Area.drawn(from: CGPoint(x: 300, y: 300), to: CGPoint(x: 100, y: 200), ratio: nil, fromCenter: false, in: screen)
                == CGRect(x: 100, y: 200, width: 200, height: 100))
        #expect(Area.drawn(from: CGPoint(x: 300, y: 300), to: CGPoint(x: 400, y: 350), ratio: nil, fromCenter: true, in: screen)
                == CGRect(x: 200, y: 250, width: 200, height: 100))
    }

    @Test func ratiosAreNamedAndRead() {
        #expect(RecordingAreaAspect(1920, 1080).title == "16:9" && RecordingAreaAspect(1847, 1036).title == "1.78:1")
        #expect(RecordingAreaAspect.of(pixelWidth: 1921, pixelHeight: 1080) == RecordingAreaAspect(16, 9))
        #expect(RecordingAreaAspect(storageValue: "9:16") == RecordingAreaAspect(9, 16))
        for bad in ["", "9", "0:4", "a:b", "1:2:3"] { #expect(RecordingAreaAspect(storageValue: bad) == nil) }
    }

    /// Random drags, with and without a ratio, stay on the screen and in shape.
    @Test func randomDrags() {
        var random = Seeded(state: 4)
        let ratios: [CGFloat?] = [nil] + RecordingAreaAspect.allPresets.map(\.ratio)
        func point() -> CGPoint { CGPoint(x: .random(in: -200...1700, using: &random), y: .random(in: -200...1100, using: &random)) }
        func check(_ rect: CGRect, _ ratio: CGFloat?, _ what: String) {
            require(screen.insetBy(dx: -0.01, dy: -0.01).contains(rect), "\(what) left the screen: \(rect)")
            if let ratio, rect.height > 1 { require(abs(rect.width / rect.height - ratio) < 0.01, "\(what) lost its ratio: \(rect)") }
        }
        for _ in 0..<5000 {
            let ratio = ratios.randomElement(using: &random)!
            let anchor = CGPoint(x: .random(in: 0...1440, using: &random), y: .random(in: 0...900, using: &random))
            let drawn = Area.drawn(from: anchor, to: point(), ratio: ratio, fromCenter: .random(using: &random), in: screen)
            check(drawn, ratio, "drawing")
            guard Area.isLargeEnough(drawn) else { continue }
            check(Area.resized(drawn, handle: RecordingAreaHandle.allCases.randomElement(using: &random)!, to: point(), ratio: ratio, in: screen), ratio, "resizing")
            let moved = Area.moved(drawn, by: CGSize(width: point().x, height: point().y), in: screen)
            check(moved, nil, "moving")
            require(moved.size == drawn.size, "moving changed the size")
            let snapped = Area.snapped(drawn, scale: 2, ratio: nil, in: screen)
            require((snapped.width * 2).rounded() == snapped.width * 2 && (snapped.minX * 2).rounded() == snapped.minX * 2, "off the pixel grid: \(snapped)")
            check(Area.reshaped(drawn, to: 16.0 / 9, in: screen), 16.0 / 9, "reshaping")
        }
    }
}
