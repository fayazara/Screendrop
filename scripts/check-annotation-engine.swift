// Drives the annotation engine and its draw routine without the app: what the
// canvas shows and what an export contains must agree, and undo must only hold
// steps that changed something. Takes a few seconds.
//
// DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer scripts/check-annotation-engine.sh

import AppKit

func require(_ condition: Bool, _ message: @autoclosure () -> String) {
    guard !condition else { return }
    FileHandle.standardError.write(Data("FAILED: \(message())\n".utf8))
    exit(1)
}

@main
struct AnnotationEngineCheck {
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    static func bitmap(_ width: Int, _ height: Int) -> CGContext {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }

    static func pixels(_ context: CGContext) -> [UInt8] {
        let count = context.width * 4
        return (0..<context.height).flatMap { row in
            Array(UnsafeRawBufferPointer(start: context.data! + row * context.bytesPerRow, count: count))
        }
    }

    /// Largest and mean difference between two renders.
    static func difference(_ a: CGContext, _ b: CGContext) -> (max: Int, mean: Double) {
        var largest = 0, total = 0
        let x = pixels(a), y = pixels(b)
        for i in x.indices {
            let d = abs(Int(x[i]) - Int(y[i]))
            largest = max(largest, d)
            total += d
        }
        return (largest, Double(total) / Double(x.count))
    }

    /// Smooth and position-dependent, so a shifted or stretched sample shows.
    static func screenshot(_ width: Int, _ height: Int) -> CGImage {
        let context = bitmap(width, height)
        let gradient = CGGradient(colorsSpace: space, colors: [
            CGColor(red: 1, green: 0, blue: 0, alpha: 1), CGColor(red: 0, green: 0, blue: 1, alpha: 1),
        ] as CFArray, locations: nil)!
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: height), options: [])
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        for i in stride(from: 0, to: width, by: 80) { context.fill(CGRect(x: i, y: 0, width: 20, height: height)) }
        return context.makeImage()!
    }

    static func export(
        _ image: CGImage, shapes: [AnnoShape], bindings: [ArrowBinding] = [],
        scale: CGFloat = 1, offset: CGPoint = .zero, canvas: CGSize? = nil
    ) -> CGContext {
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        let context = bitmap(Int(canvas?.width ?? size.width), Int(canvas?.height ?? size.height))
        context.translateBy(x: offset.x, y: offset.y)
        context.interpolationQuality = .high
        let rect = CGRect(origin: .zero, size: size)
        context.draw(image, in: rect)
        AnnotationRenderer.drawAnnotations(
            shapes, bindings: bindings, in: rect,
            pageSize: CGSize(width: image.width, height: image.height),
            context: context, colorSpace: space, highlightClipPath: nil
        )
        return context
    }

    static func redaction(_ kind: RedactionKind, _ rect: CGRect) -> AnnoShape {
        var props = RedactionProps()
        props.kind = kind
        props.density = 0.5
        props.w = rect.width
        props.h = rect.height
        return AnnoShape(x: rect.minX, y: rect.minY, kind: .redaction(props))
    }

    static func press(_ editor: AnnoEditor, from: Vec, to: Vec) {
        func info(_ p: Vec) -> PointerInfo { PointerInfo(screenPoint: editor.pageToScreen(p), pagePoint: p) }
        editor.pointerDown(info(from))
        if from != to { editor.pointerMove(info(to)) }
        editor.pointerUp(info(to))
    }

    static func makeEditor() -> AnnoEditor {
        let editor = AnnoEditor()
        editor.viewport = AnnoViewport(
            imageFrame: CGRect(x: 0, y: 0, width: 800, height: 600),
            imageSize: CGSize(width: 800, height: 600)
        )
        return editor
    }

    static func checkBoundArrow() {
        let editor = makeEditor()
        editor.tool = .filledRectangle
        press(editor, from: Vec(500, 200), to: Vec(700, 400))
        editor.tool = .arrow
        press(editor, from: Vec(100, 300), to: Vec(600, 300))
        require(editor.document.bindings.count == 1, "the arrow should attach to the box it was dropped on")
        // The box moves; the arrow follows it.
        editor.tool = .select
        editor.selectedIds = [editor.shapes[0].id]
        editor.nudgeSelected(dx: 0, dy: 150)

        let image = screenshot(800, 600)
        let live = bitmap(800, 600)
        live.interpolationQuality = .high
        live.draw(image, in: CGRect(x: 0, y: 0, width: 800, height: 600))
        AnnoShapeDrawing.draw(editor.document, in: live, target: .init(
            transform: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: 600),
            pageSize: CGSize(width: 800, height: 600)
        ))
        let exported = export(image, shapes: editor.shapes, bindings: editor.document.bindings)
        let d = difference(live, exported)
        require(d.max == 0, "an attached arrow exports differently from the canvas (\(d))")
        let detached = difference(live, export(image, shapes: editor.shapes))
        require(detached.max > 20, "leaving the attachments out should show, or this checks nothing")
        print("PASS: attached arrows export where the canvas shows them")
    }

    static func checkRedactions() {
        let image = screenshot(800, 600)
        for kind in [RedactionKind.blur, .pixelate] {
            let shape = redaction(kind, CGRect(x: 120, y: 90, width: 300, height: 200))
            let plain = export(image, shapes: [shape])
            require(difference(plain, export(image, shapes: [])).max > 20, "\(kind) should change the picture")

            // A tilted screenshot is drawn into a larger, shifted bitmap.
            let shifted = export(
                image, shapes: [shape], offset: CGPoint(x: 64, y: 40), canvas: CGSize(width: 928, height: 680)
            )
            let cropped = bitmap(800, 600)
            cropped.interpolationQuality = .none
            cropped.draw(shifted.makeImage()!, in: CGRect(x: -64, y: -40, width: 928, height: 680))
            let offset = difference(plain, cropped)
            require(offset.max <= 2, "\(kind) samples the wrong pixels in a shifted bitmap (\(offset))")

            // A half-size preview against the full render brought down to half size.
            let small = export(image, shapes: [shape], scale: 0.5)
            let reduced = bitmap(400, 300)
            reduced.interpolationQuality = .high
            reduced.draw(plain.makeImage()!, in: CGRect(x: 0, y: 0, width: 400, height: 300))
            let scaled = difference(small, reduced)
            require(scaled.mean < 2.5, "\(kind) looks different at preview size (\(scaled))")

            // Hanging over the edge must not change what is inside.
            let inside = export(image, shapes: [redaction(kind, CGRect(x: 640, y: 480, width: 160, height: 120))])
            let over = export(image, shapes: [redaction(kind, CGRect(x: 640, y: 480, width: 400, height: 300))])
            let edge = difference(inside, over)
            require(edge.max <= 2, "\(kind) stretches when it hangs over the edge (\(edge))")
        }
        print("PASS: redactions agree when shifted, downscaled, and over the edge")
    }

    static func checkUndo() {
        let editor = makeEditor()
        editor.tool = .filledRectangle
        press(editor, from: Vec(100, 100), to: Vec(200, 200))
        press(editor, from: Vec(150, 150), to: Vec(180, 150))
        require(editor.shapes[0].x == 130, "the box should have moved")
        editor.undo()
        require(editor.canRedo, "an undone move can be redone")
        press(editor, from: Vec(150, 150), to: Vec(150, 150))
        require(editor.canRedo, "clicking a shape must not throw redo away")
        editor.undo()
        require(editor.shapes.isEmpty && !editor.canUndo, "clicking a shape must not add an undo step")
        editor.redo()
        editor.redo()
        require(editor.shapes.first?.x == 130, "redo should restore the move")

        editor.selectedIds = [editor.shapes[0].id]
        let before = editor.document.snapshot()
        for i in 1...300 {
            editor.applyStyleToSelection(from: .strokeWidth) { shape in
                guard case var .geo(p) = shape.kind else { return }
                p.strokeWidth = Double(i)
                shape.kind = .geo(p)
            }
        }
        editor.undo()
        require(editor.document.snapshot() == before, "a slider drag should undo in one step")
        editor.undo()
        editor.undo()
        require(editor.shapes.isEmpty, "a slider drag must not push history off the stack")

        editor.tool = .arrow
        press(editor, from: Vec(10, 10), to: Vec(11, 11))
        require(editor.shapes.isEmpty && !editor.canUndo, "a discarded arrow must not leave an undo step")
        print("PASS: undo steps, redo kept across clicks, slider drags")
    }

    static func main() {
        checkBoundArrow()
        checkRedactions()
        checkUndo()
    }
}
