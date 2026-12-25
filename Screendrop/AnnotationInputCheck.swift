//
//  AnnotationInputCheck.swift
//  Screendrop
//
//  Debug-only headless check that presses get where they should in the
//  screenshot editor's real canvas. Launch the binary with
//  `-annotationInputCheck <image>`: it hosts the canvas out of sight and sends
//  it clicks and drags through the window, flat, cropped, blurred and tilted.
//  What the engine does with them is checked by check-annotation-engine.sh.
//

#if DEBUG
import AppKit
import SwiftUI

enum AnnotationInputCheck {
    /// Takes itself for the window in use, which it can't be out of sight.
    private final class KeyWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var canBecomeKey: Bool { true }
        var pointer = CGPoint.zero
        override var mouseLocationOutsideOfEventStream: NSPoint { pointer }
    }

    /// The first click on an app in the background only brings it forward, and this one stays there.
    private static func takeFirstClicks() {
        guard let method = class_getInstanceMethod(NSView.self, #selector(NSView.acceptsFirstMouse(for:))) else { return }
        let always: @convention(block) (NSView, NSEvent?) -> Bool = { _, _ in true }
        method_setImplementation(method, imp_implementationWithBlock(always))
    }

    static func runIfRequested() -> Bool {
        guard let path = UserDefaults.standard.string(forKey: "annotationInputCheck") else { return false }
        takeFirstClicks()
        Task {
            let failures = await Hands(image: path)?.run() ?? ["the image did not load"]
            failures.forEach { print("FAILED: \($0)") }
            if failures.isEmpty { print("PASS: clicks and drags reach the canvas, its handles and the crop box") }
            exit(failures.isEmpty ? 0 : 1)
        }
        return true
    }

    private final class Hands {
        let model = AnnotationEditorModel()
        let window: KeyWindow
        let host: NSView
        var failures: [String] = []

        init?(image path: String) {
            model.load(url: URL(fileURLWithPath: path), dismiss: EnvironmentValues().dismiss)
            guard let image = model.previewImage else { return nil }
            model.engine.replaceDocument(shapes: [])
            model.engine.tool = .select
            model.backgroundSettings = AnnotationBackgroundSettings()
            model.backgroundSettings.style = .solid(.blue)
            let size = CGSize(width: 1200, height: 800)
            window = KeyWindow(
                contentRect: CGRect(origin: CGPoint(x: -30000, y: -30000), size: size),
                styleMask: .borderless, backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            host = NSHostingView(rootView: AnnotationCanvas(
                model: model, image: image, showsFrameHandles: true, onEditorInteraction: {}
            )
            // As in the window, whose panel leaves on its own animation.
            .motion(.panel, value: model.isCropping)
            .frame(width: size.width, height: size.height))
            window.contentView = host
            window.orderBack(nil)
        }

        func expect(_ condition: Bool, _ message: @autoclosure () -> String) {
            if !condition { failures.append(message()) }
        }

        func settle() async { try? await Task.sleep(for: .milliseconds(250)) }

        /// `point` is in the canvas, from its top left.
        func send(_ type: NSEvent.EventType, _ point: CGPoint, clicks: Int = 1) {
            window.pointer = host.convert(point, to: nil)
            let event = NSEvent.mouseEvent(
                with: type, location: window.pointer, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: clicks, pressure: 1
            )
            if let event { window.sendEvent(event) }
        }

        func click(_ point: CGPoint, clicks: Int = 1) {
            send(.leftMouseDown, point, clicks: clicks)
            send(.leftMouseUp, point, clicks: clicks)
        }

        func drag(_ start: CGPoint, by delta: CGSize) async {
            send(.leftMouseDown, start)
            for step in 1...5 {
                try? await Task.sleep(for: .milliseconds(16))
                let t = CGFloat(step) / 5
                send(.leftMouseDragged, CGPoint(x: start.x + delta.width * t, y: start.y + delta.height * t))
            }
            send(.leftMouseUp, CGPoint(x: start.x + delta.width, y: start.y + delta.height))
            await settle()
        }

        func screen(_ x: Double, _ y: Double) -> CGPoint { model.engine.pageToScreen(Vec(x, y)).cgPoint }

        /// Where the pointer has to be to press the page at `flat`, on a tilted picture.
        func tilted(_ flat: CGPoint, _ input: AnnoCanvasInputView) -> CGPoint? {
            guard let unproject = input.unproject else { return nil }
            var point = flat
            for _ in 0..<200 {
                let seen = unproject(point)
                point.x += (flat.x - seen.x) * 0.5
                point.y += (flat.y - seen.y) * 0.5
            }
            let seen = unproject(point)
            return hypot(seen.x - flat.x, seen.y - flat.y) < 0.1 ? point : nil
        }

        /// Crops, crops again, cancels, undoes and redoes, and looks at where the picture, the
        /// shapes and the whole original are each time.
        func checkCropping() async -> [String] {
            var failures: [String] = []
            func expect(_ condition: Bool, _ message: String) { if !condition { failures.append(message) } }
            func settled() async { try? await Task.sleep(for: .milliseconds(500)) }
            let engine = model.engine, whole = CGRect(origin: .zero, size: model.originalImageSize)
            guard let first = engine.shapes.first else { return ["no shape to crop with"] }
            let start = Vec(first.x, first.y)
            func select(_ rect: CGRect) {
                model.crop?.setSize(width: rect.width)
                model.crop?.setSize(height: rect.height)
                guard let now = model.crop?.rect else { return }
                model.crop?.nudge(by: CGSize(width: rect.minX - now.minX, height: rect.minY - now.minY))
            }
            func at(_ crop: CGRect?, _ step: String) {
                let origin = crop?.origin ?? .zero
                expect(model.appliedCrop == crop, "\(step): the crop is \(String(describing: model.appliedCrop))")
                expect(model.imageSize == crop?.size ?? whole.size, "\(step): the picture is \(model.imageSize)")
                expect(model.previewCGImage.map { CGSize(width: $0.width, height: $0.height) } == model.imageSize
                    || model.isPreviewDownscaled, "\(step): the preview is another size")
                let shape = engine.document.shape(first.id)
                expect(shape?.x == start.x - Double(origin.x) && shape?.y == start.y - Double(origin.y),
                       "\(step): the shape moved over the picture")
                expect(!model.isCropping && !model.isCanvasFlat, "\(step): crop mode was not left")
                expect(model.canvasViewport.isFitting, "\(step): the canvas did not go to its fit")
            }

            /// Runs a change of mode, which must leave the picture where it is on screen.
            func still(_ step: String, _ change: () -> Void) async {
                let before = model.originalFrame ?? .zero
                let drawn = shown()
                change()
                let after = model.originalFrame ?? .zero
                let moved = max(abs(before.minX - after.minX), abs(before.minY - after.minY), abs(before.width - after.width))
                expect(moved < 0.01, "\(step): the picture jumped by \(moved) points")
                // The canvas tells the engine where it draws on every frame of the move.
                var path = [drawn]
                let clock = ContinuousClock(), start = clock.now
                while clock.now - start < .milliseconds(550) {
                    try? await Task.sleep(for: .milliseconds(4))
                    let now = shown()
                    if now != path.last { path.append(now) }
                }
                func distance(_ a: CGRect, _ b: CGRect) -> CGFloat {
                    max(abs(a.minX - b.minX), abs(a.minY - b.minY), abs(a.maxX - b.maxX), abs(a.maxY - b.maxY))
                }
                let whole = distance(drawn, path.last ?? drawn)
                let steps = zip(path, path.dropFirst()).map { distance($0, $1) }
                let largest = steps.max() ?? 0
                print("\(step): moved \(Int(whole)) points in \(path.count - 1) frames, at most \(Int(largest.rounded(.up))) at once")
                expect(largest <= max(whole * 0.2, 12), "\(step): jumped \(largest) of \(whole) points at once")
                expect(steps.first ?? 0 <= max(whole * 0.08, 12), "\(step): set off with a jump of \(steps.first ?? 0) of \(whole) points")
            }
            /// The whole original, where the canvas last drew it.
            func shown() -> CGRect {
                let frame = engine.viewport.imageFrame
                let part = model.isCropping ? whole : model.appliedCrop ?? whole
                let scale = frame.width / part.width
                return CGRect(x: frame.minX - part.minX * scale, y: frame.minY - part.minY * scale,
                              width: whole.width * scale, height: whole.height * scale)
            }

            let a = CGRect(x: 40, y: 30, width: (whole.width * 0.7).rounded(), height: (whole.height * 0.6).rounded())
            let b = CGRect(x: 90, y: 70, width: (whole.width * 0.3).rounded(), height: (whole.height * 0.8).rounded())
            await still("into crop mode") { model.beginCropping() }
            select(a)
            expect(model.crop?.rect == a, "the selection is \(String(describing: model.crop?.rect))")
            await still("applying") { model.applyCrop() }
            await settled()
            at(a, "cropped")

            engine.markUndo()
            engine.document.update(first.id) { $0.opacity = 0.5 }
            engine.notifyChanged()
            await still("into crop mode") { model.beginCropping() }
            await settled()
            expect(model.imageSize == whole.size && model.crop?.rect == a, "cropping again did not open on the original")
            expect(engine.document.shape(first.id)?.x == start.x, "the shape is off the original")
            expect(model.isCanvasFlat, "the canvas is not flat for cropping")
            select(b)
            await still("cancelling") { model.cancelCrop() }
            await settled()
            at(a, "cancelled")
            expect(engine.canUndo, "cancelling lost the undo history")
            engine.undo()

            await still("into crop mode") { model.beginCropping() }
            select(b)
            await still("applying") { model.applyCrop() }
            await settled()
            at(b, "cropped again")
            await still("undoing") { model.undo() }
            await settled()
            at(a, "undone")
            await still("redoing") { model.redo() }
            await settled()
            at(b, "redone")
            await still("into crop mode") { model.beginCropping() }
            model.crop?.reset()
            await still("applying") { model.applyCrop() }
            await settled()
            at(nil, "cropped to everything")
            model.undo(); model.undo(); model.undo()
            await settled()
            at(nil, "all undone")
            expect(!model.canUndo, "there is more to undo")
            return failures
        }

        func run() async -> [String] {
            await settle()
            guard let input = find(AnnoCanvasInputView.self, in: host) else { return ["no input view in the canvas"] }
            let engine = model.engine, width = Double(model.imageSize.width), height = Double(model.imageSize.height)

            var geo = GeoProps()
            geo.w = (width / 5).rounded()
            geo.h = (height / 5).rounded()
            geo.fill = .solid
            let box = AnnoShape(x: (width / 10).rounded(), y: (height / 10).rounded(), kind: .geo(geo))
            var words = TextProps()
            words.text = "Words"
            words.fontSize = height / 12
            let text = AnnoShape(x: (width / 2).rounded(), y: (height / 2).rounded(), kind: .text(words))
            engine.replaceDocument(shapes: [box, text])
            await settle()

            func center(_ id: AnnoShapeID) -> CGPoint {
                let bounds = engine.document.pageBounds(id) ?? Box(0, 0, 0, 0)
                return screen(bounds.x + bounds.w / 2, bounds.y + bounds.h / 2)
            }
            /// Drags the box from where it is pressed, and says how far off it lands, in points.
            func missed(from start: CGPoint? = nil) async -> Double {
                engine.replaceDocument(shapes: [box, text])
                await settle()
                await drag(start ?? center(box.id), by: CGSize(width: 90, height: 170))
                let scale = engine.viewport.scale
                guard let now = engine.document.shape(box.id) else { return .infinity }
                return hypot((now.x - box.x) * scale - 90, (now.y - box.y) * scale - 170)
            }

            expect(hit(center(box.id)) === input, "a press on a shape goes to \(String(describing: hit(center(box.id))))")
            // It may have been held by a guide, a few points away.
            var miss = await missed()
            expect(miss < 9, "a dragged shape is \(miss) points off the pointer")

            click(center(text.id))
            click(center(text.id), clicks: 2)
            await settle()
            expect(engine.editingTextId == text.id, "a double click did not open the text")
            expect(window.firstResponder === input.textOverlay, "the text did not get the keys")
            input.textOverlay?.selectAll(nil)
            input.textOverlay?.insertText("Changed", replacementRange: NSRange(location: NSNotFound, length: 0))
            await settle()
            expect(window.firstResponder === input.textOverlay, "typing lost the keys")
            click(screen(width * 0.9, height * 0.1))
            await settle()
            expect(engine.editingTextId == nil, "a click elsewhere did not close the text")
            if case let .text(props)? = engine.document.shape(text.id)?.kind {
                expect(props.text == "Changed", "the typed text is \(props.text)")
            } else {
                expect(false, "the text is gone")
            }

            // The padding's grip, on the edge of the card, comes before the canvas.
            engine.selectedIds.removeAll()
            engine.notifyChanged()
            await settle()
            let grip = screen(width, height / 2)
            // It shows once the pointer is over the canvas.
            click(screen(width * 0.9, height * 0.1))
            await settle()
            // SwiftUI's own gestures don't take made-up events, so this is as far as it can be followed.
            expect(hit(grip) != nil && hit(grip) !== input, "a press on the padding's grip goes to the canvas under it")

            model.beginCropping()
            await settle()
            let whole = model.originalImageSize
            await drag(screen(width, height), by: CGSize(width: -100, height: -80))
            let cut = model.crop?.rect ?? .zero
            expect(cut.width < whole.width && cut.height < whole.height && cut.origin == .zero,
                   "the crop's corner did not take the drag")
            model.cancelCrop()
            expect(model.imageSize == whole && model.appliedCrop == nil, "cancelling did not leave the picture whole")
            await settle()
            failures += await checkCropping()

            model.backgroundSettings.progressiveBlur.isEnabled = true
            model.backgroundSettings.progressiveBlur.edgeMode = .bleed
            await settle()
            miss = await missed()
            expect(miss < 9, "over a blurred scene a dragged shape is \(miss) points off")

            model.backgroundSettings.progressiveBlur.isEnabled = false
            model.backgroundSettings.camera.tiltXDegrees = 14
            model.backgroundSettings.camera.rollDegrees = 8
            await settle()
            engine.selectedIds.removeAll()
            engine.replaceDocument(shapes: [box, text])
            await settle()
            if let point = tilted(center(box.id), input) {
                expect(hypot(point.x - center(box.id).x, point.y - center(box.id).y) > 5, "the picture did not tilt")
                click(point)
                await settle()
                expect(engine.selectedIds == [box.id], "a click on a tilted shape did not pick it")
            } else {
                expect(false, "the canvas is not tilted")
            }

            window.contentView = nil
            window.close()
            model.releaseEditorResources()
            return failures
        }

        func hit(_ point: CGPoint) -> NSView? {
            host.hitTest(host.superview?.convert(host.convert(point, to: nil), from: nil) ?? point)
        }

        func find<View: NSView>(_ type: View.Type, in view: NSView) -> View? {
            if let view = view as? View { return view }
            for child in view.subviews { if let found = find(type, in: child) { return found } }
            return nil
        }
    }
}
#endif
