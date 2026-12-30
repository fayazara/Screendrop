import CoreGraphics
import Foundation
import Testing
@testable import Screendrop

/// The engine's arithmetic, and the files its shapes are kept in.
struct EngineGeometryTests {
    @Test func transformsComeApartAndBack() {
        var random = Seeded(state: 3)
        for _ in 0..<2000 {
            let x = Double.random(in: -500...500, using: &random), y = Double.random(in: -500...500, using: &random)
            let angle = Double.random(in: -3.1...3.1, using: &random)
            let transform = Mat.compose(x: x, y: y, rotation: angle)
            let parts = transform.decomposed
            require(abs(parts.x - x) < 1e-6 && abs(parts.y - y) < 1e-6 && abs(parts.rotation - angle) < 1e-6, "\(parts) instead of \(x), \(y), \(angle)")
            let point = Vec(y, x)
            require(Vec.dist(transform.inverse.applyToPoint(transform.applyToPoint(point)), point) < 1e-6, "the inverse doesn't undo it")
            let own = point.cgPoint.applying(transform.cgAffineTransform)
            require(Vec.dist(Vec(own), transform.applyToPoint(point)) < 1e-6, "Core Graphics disagrees")
        }
    }

    @Test func nothingBecomesNaN() {
        #expect(Vec.zero.uni == .zero && Vec.angleBetween(.zero, Vec(1, 0)) == 0)
        #expect(Mat(0, 0, 0, 0, 1, 1).inverse == .identity)
        #expect(Vec.nearestPointOnLineSegment(Vec(1, 1), Vec(1, 1), Vec(5, 5)) == Vec(1, 1))
        #expect(Box.fromPoints([]) == Box())
    }

    @Test func boxes() {
        let box = Box.common([Box(0, 0, 10, 10), Box(20, -5, 5, 5)])
        #expect(box == Box(0, -5, 25, 15) && box.contains(Vec(25, 10)) && !box.contains(Vec(26, 0)))
        #expect(box.contains(Box(0, 0, 10, 10)) && Box.fromPoints(box.corners) == box)
    }

    @Test func everyKindOfShapeIsSaved() throws {
        var random = Seeded(state: 8)
        let editor = AnnotationEngineTests.makeEditor()
        for tool in [AnnotationTool.rectangle, .ellipse, .filledRectangle, .arrow, .line, .freehand, .numberedCircle, .highlight, .blur, .pixelate] {
            editor.tool = tool
            AnnotationEngineTests.press(editor, from: Vec(.random(in: 20...300, using: &random), .random(in: 20...300, using: &random)),
                                        to: Vec(.random(in: 400...780, using: &random), .random(in: 400...580, using: &random)))
        }
        #expect(editor.shapes.count == 10)
        let document = AnnotationDocument(shapes: editor.shapes, background: AnnotationBackgroundSettings())
        #expect(try JSONDecoder().decode(AnnotationDocument.self, from: JSONEncoder().encode(document)) == document)
    }
}
