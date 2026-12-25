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
            ).frame(width: size.width, height: size.height))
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
            let whole = model.cropPixelRect
            await drag(screen(width, height), by: CGSize(width: -100, height: -80))
            expect(model.cropPixelRect.width < whole.width && model.cropPixelRect.height < whole.height
                && model.cropPixelRect.origin == whole.origin, "the crop's corner did not take the drag")
            model.cancelCrop()
            await settle()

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
