// Drives the annotation engine, the canvas view and the compositor without the
// app: what the canvas and the live blurred scene show and what an export
// contains must agree through any run of edits, and undo must only hold steps
// that changed something. Takes a few seconds.
//
// DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer scripts/check-annotation-engine.sh

import AppKit
import IOSurface
import UniformTypeIdentifiers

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
        try! AnnotationRenderer.drawAnnotations(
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

    static func checkPastedImages() {
        let editor = makeEditor()
        let source = screenshot(800, 600)
        let data = NSBitmapImageRep(cgImage: screenshot(180, 120)).representation(using: .png, properties: [:])!
        let image = ImageProps(data: data, w: 180, h: 120)
        editor.insertImage(image, centeredAt: Vec(400, 300))
        let start = Vec(490, 360)
        editor.beginResize(.bottomRight, editor.selectionBounds!, PointerInfo(screenPoint: start, pagePoint: start))
        let end = Vec(580, 420)
        editor.pointerMove(PointerInfo(screenPoint: end, pagePoint: end))
        editor.insertImage(image, centeredAt: Vec(70, 70))
        require(editor.shapes.count == 1, "a paste during resize must not outlive the drag snapshot")
        editor.pointerUp(PointerInfo(screenPoint: end, pagePoint: end))
        let resized = editor.shapes
        editor.insertImage(image, centeredAt: Vec(70, 70))
        editor.undo()
        require(editor.shapes == resized, "undo paste must preserve the completed resize")

        // The mask spans both a pasted image and the dimmed screenshot. The view must
        // replay the spotlight in the sample, even with a transformed clip.
        let highlight = AnnoShape(x: 100, y: 100, kind: .highlight(HighlightProps()))
        let mask = redaction(.pixelate, CGRect(x: 70, y: 80, width: 460, height: 320))
        editor.replaceDocument(shapes: [highlight, mask] + resized)
        let rect = CGRect(x: 0, y: 0, width: 800, height: 600)
        let live = bitmap(800, 600)
        live.draw(source, in: rect)
        live.translateBy(x: 0, y: 600)
        live.scaleBy(x: 1, y: -1)
        AnnoShapeDrawing.draw(editor.document, in: live, target: .init(
            transform: .identity, pageSize: rect.size,
            spotlightClip: CGPath(rect: rect, transform: nil), isFlippedContext: true, previewSource: source
        ))
        let rendered = export(source, shapes: editor.shapes)
        require(difference(rendered, export(source, shapes: [highlight] + resized)).max > 20, "mask had no effect")
        require(difference(live, rendered).mean < 1, "pasted-image redaction differs from export")
        print("PASS: paste respects active transforms, undo and spotlight redaction")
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

    /// Save As over a file that exists: replaced when it works, kept when it doesn't.
    static func checkSaveOver() {
        let folder = FileManager.default.temporaryDirectory.appending(path: "screendrop-check-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appending(path: "source.png"), saved = folder.appending(path: "saved.png")
        try! NSBitmapImageRep(cgImage: screenshot(320, 200)).representation(using: .png, properties: [:])!.write(to: source)
        let old = Data("an older file".utf8)
        try! old.write(to: saved)
        func save(as type: UTType) throws {
            try AnnotationRenderer.render(
                sourceURL: source, shapes: [], bindings: [], destinationURL: saved, contentType: type
            )
        }
        require((try? save(as: .mpeg4Movie)) == nil, "an image can't be written as a movie")
        require((try? Data(contentsOf: saved)) == old, "a failed save lost the file it was replacing")
        try! save(as: .png)
        require(NSBitmapImageRep(data: try! Data(contentsOf: saved))?.pixelsWide == 320, "saving over a file should replace it")
        let left = try! FileManager.default.contentsOfDirectory(atPath: folder.path)
        require(left.count == 2, "saving left files behind (\(left))")
        print("PASS: saving over a file replaces it, and a failed save keeps it")
    }

    /// A crop kept beside the original exports what a picture cut beforehand does.
    static func checkCrop() {
        let folder = FileManager.default.temporaryDirectory.appending(path: "screendrop-check-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = screenshot(800, 600), crop = CGRect(x: 130, y: 70, width: 410, height: 333)
        func write(_ image: CGImage, _ name: String) -> URL {
            let url = folder.appending(path: name)
            try! NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: url)
            return url
        }
        let original = write(image, "original.png"), cut = write(image.cropping(to: crop)!, "cut.png")
        let shapes = [
            redaction(.blur, CGRect(x: 60, y: 60, width: 120, height: 80)),
            redaction(.pixelate, CGRect(x: 300, y: 240, width: 200, height: 200)),
            AnnoShape(x: 150, y: 100, kind: .geo(GeoProps())),
        ]
        var framed = AnnotationBackgroundSettings()
        framed.style = .solid(.blue)
        framed.padding = 0.1
        framed.shadow = 0.4
        for (index, settings) in [AnnotationBackgroundSettings(), framed].enumerated() {
            func render(_ source: URL, _ crop: CGRect?) -> CGContext {
                let url = folder.appending(path: "out-\(index).png")
                try! AnnotationRenderer.render(
                    sourceURL: source, sourceCrop: crop, shapes: shapes, bindings: [],
                    backgroundSettings: settings, destinationURL: url, contentType: .png
                )
                let result = NSBitmapImageRep(data: try! Data(contentsOf: url))!.cgImage!
                let context = bitmap(result.width, result.height)
                context.draw(result, in: CGRect(x: 0, y: 0, width: result.width, height: result.height))
                return context
            }
            let kept = render(original, crop), before = render(cut, nil)
            require(kept.width == before.width && kept.height == before.height, "a crop exports at another size")
            let d = difference(kept, before)
            require(d.max == 0, "a crop exports another picture than one cut beforehand (\(d))")
        }

        let document = AnnotationDocument(shapes: shapes, background: framed, crop: crop)
        let data = try! JSONEncoder().encode(document)
        require(try! JSONDecoder().decode(AnnotationDocument.self, from: data) == document, "a crop is lost when saved")
        var older = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
        require(older.removeValue(forKey: "crop") != nil, "the crop is not in the file")
        let opened = try? JSONDecoder().decode(AnnotationDocument.self, from: JSONSerialization.data(withJSONObject: older))
        require(opened?.crop == nil && opened?.shapes == shapes, "a file from before crops were kept does not open")
        // Glass borders are light unless a dark one shows.
        func saved(_ border: AnnotationScreenshotBorderSettings) -> AnnotationScreenshotBorderSettings.Tint {
            let data = try! JSONEncoder().encode(StoredScreenshotBorder(border))
            // As older versions wrote it, whether the border showed or not.
            var json = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
            json["tint"] = border.tint.rawValue
            return try! JSONDecoder().decode(
                StoredScreenshotBorder.self, from: JSONSerialization.data(withJSONObject: json)
            ).settings.tint
        }
        require(AnnotationScreenshotBorderSettings(style: .glass).tint == .light, "a new glass border is not light")
        require(saved(.init(style: .glass, tint: .dark)) == .light, "a border that was off comes on dark")
        require(saved(.init(style: .solid, tint: .dark, isEnabled: true)) == .light, "a solid border turns into dark glass")
        require(saved(.init(style: .glass, tint: .dark, isEnabled: true)) == .dark, "a dark glass border lost its tint")
        require(saved(.init(style: .glass, tint: .custom)) == .custom, "a custom tint is lost")
        print("PASS: crops export as a cut picture does, and are saved")
    }

    // MARK: - Shadow

    static func checkShadow() {
        var worst = 0
        for (size, card, blur) in [
            (CGSize(width: 1400, height: 1000), CGRect(x: 160, y: 140, width: 1080, height: 720), 140.0),
            (CGSize(width: 1400, height: 1000), CGRect(x: 600, y: 420, width: 120, height: 90), 260.0),
            // Cut off by the canvas on two sides.
            (CGSize(width: 1400, height: 1000), CGRect(x: 0, y: 0, width: 900, height: 700), 180.0),
        ] {
            let path = CGPath(roundedRect: card, cornerWidth: 24, cornerHeight: 24, transform: nil)
            func draw(_ body: (CGContext) -> Void) -> CGContext {
                let context = bitmap(Int(size.width), Int(size.height))
                context.setFillColor(CGColor(gray: 1, alpha: 1))
                context.fill(CGRect(origin: .zero, size: size))
                body(context)
                return context
            }
            let fast = draw { SoftShadow.draw(around: path, blur: blur, drop: 40, alpha: 0.6, in: $0) }
            let full = draw { SoftShadow.drawFullSize(around: path, blur: blur, drop: 40, alpha: 0.6, in: $0) }
            let d = difference(fast, full)
            require(difference(full, draw { _ in }).max > 8, "the shadow should show")
            require(d.max <= 5 && d.mean < 1, "the quick shadow differs from the full one (\(d))")
            worst = max(worst, d.max)
        }
        print("PASS: quick shadows match full ones (at most \(worst) of 255 levels)")
    }

    // MARK: - Live scene

    /// Detailed, so that frost over it shows.
    static let wallpaper: AnnotationCustomWallpaper = {
        let url = FileManager.default.temporaryDirectory.appending(path: "screendrop-check-wallpaper.png")
        try! NSBitmapImageRep(cgImage: screenshot(640, 400)).representation(using: .png, properties: [:])!.write(to: url)
        return AnnotationCustomWallpaper(url: url)
    }()

    static func randomSettings(_ random: inout Seeded, from old: AnnotationBackgroundSettings) -> AnnotationBackgroundSettings {
        var s = old
        switch Int.random(in: 0..<9, using: &random) {
        case 0: s.style = [.none, .solid(.blue), .solid(.white), .customWallpaper(wallpaper)]
            .randomElement(using: &random)!
        case 1: s.padding = .random(in: 0.02...0.2, using: &random)
        case 2: s.cornerRadius = .random(in: 0...0.06, using: &random)
        case 3: s.shadow = [0, 0.1, 0.3, 0.8].randomElement(using: &random)!
        case 4: s.shadowStyle = AnnotationShadowStyle.allCases.randomElement(using: &random)!
        case 5:
            s.camera = .init()
            if Bool.random(using: &random) {
                s.camera.tiltXDegrees = .random(in: -25...25, using: &random)
                s.camera.rollDegrees = .random(in: -10...10, using: &random)
                s.camera.panX = .random(in: -0.1...0.1, using: &random)
            }
        case 6:
            s.border.isEnabled = true
            s.border.blur = .random(in: 0.2...1, using: &random)
            s.border.style = AnnotationScreenshotBorderSettings.Style.allCases.randomElement(using: &random)!
            s.border.thickness = .random(in: 0...0.02, using: &random)
        case 7: s.alignment = AnnotationBackgroundAlignment.allCases.randomElement(using: &random)!
        default:
            s.progressiveBlur.strength = .random(in: 5...40, using: &random)
            s.progressiveBlur.mode = Bool.random(using: &random) ? .radial : .directional
            s.progressiveBlur.focusPosition.x = .random(in: 0.2...0.8, using: &random)
        }
        return s
    }

    static func bitmap(_ surface: IOSurface) -> CGContext {
        let ref = unsafeBitCast(surface, to: IOSurfaceRef.self)
        IOSurfaceLock(ref, .readOnly, nil)
        defer { IOSurfaceUnlock(ref, .readOnly, nil) }
        let result = bitmap(surface.width, surface.height)
        for y in 0..<surface.height {
            let from = (surface.baseAddress + y * surface.bytesPerRow).assumingMemoryBound(to: UInt8.self)
            let to = (result.data! + y * result.bytesPerRow).assumingMemoryBound(to: UInt8.self)
            for x in stride(from: 0, to: surface.width * 4, by: 4) {
                (to[x], to[x + 1], to[x + 2], to[x + 3]) = (from[x + 2], from[x + 1], from[x], from[x + 3])
            }
        }
        return result
    }

    /// One renderer keeps its parts through many changes; a stale part shows
    /// as a difference from an export made from scratch.
    static func checkLiveScene() async {
        var random = Seeded(state: 7)
        let image = screenshot(450, 300)
        let renderer = AnnotationLiveSceneRenderer()
        var settings = AnnotationBackgroundSettings()
        settings.style = .solid(.blue)
        settings.progressiveBlur.isEnabled = true
        settings.progressiveBlur.edgeMode = .bleed
        settings.progressiveBlur.strength = 20
        var shapes = [
            redaction(.blur, CGRect(x: 60, y: 60, width: 100, height: 60)),
            AnnoShape(x: 150, y: 100, kind: .geo(GeoProps())),
        ]
        var worst = (max: 0, mean: 0.0)
        func compare(_ what: String, _ width: CGFloat) async {
            guard let surface = await renderer.render(AnnotationLiveSceneRequest(
                source: image, pageSize: CGSize(width: 450, height: 300),
                extent: CGRect(x: 0, y: 0, width: 450, height: 300),
                shapes: shapes, bindings: [], settings: settings, contentPixelWidth: width
            )) else { return require(false, "the live scene did not render (\(what))") }
            let scale = width / 450
            let content = scale < 1
                ? try! AnnotationImageScaling.downscaled(image, scale: scale, colorSpace: space) : image
            let exported = try! AnnotationBackgroundRenderer.compose(
                contentImage: content, settings: settings, colorSpace: space,
                foregroundOverlay: { context, _, rect, clip in
                    try! AnnotationRenderer.drawAnnotations(
                        shapes, bindings: [], in: rect, pageSize: CGSize(width: 450, height: 300),
                        context: context, colorSpace: space, highlightClipPath: clip
                    )
                }
            )
            require(surface.width == exported.width && surface.height == exported.height,
                    "the live scene has another size (\(what))")
            let full = bitmap(exported.width, exported.height)
            full.draw(exported, in: CGRect(x: 0, y: 0, width: exported.width, height: exported.height))
            let d = difference(bitmap(surface), full)
            require(d.max <= 6 && d.mean < 0.6, "the live scene differs from the export (\(what), \(d), \(settings))")
            worst = (max(worst.max, d.max), max(worst.mean, d.mean))
        }
        for step in 0..<400 {
            if step % 3 == 0 {
                shapes[Int.random(in: 0..<2, using: &random)].x += .random(in: -40...40, using: &random)
            } else {
                settings = randomSettings(&random, from: settings)
            }
            guard settings.progressiveBlur.isActive else { continue }
            let width: CGFloat = step % 20 < 10 ? 450 : 250
            await compare("step \(step)", width)
        }
        // Straightening a card on nothing takes its shadow away.
        settings = AnnotationBackgroundSettings()
        settings.padding = 0.2
        settings.shadow = 0.1
        settings.progressiveBlur = .init(isEnabled: true)
        settings.progressiveBlur.edgeMode = .bleed
        for tilt in [8.0, 0, 8] {
            settings.camera.tiltXDegrees = tilt
            await compare("tilting to \(tilt)", 450)
        }
        // The frost in a glass border is part of the background, and moves with a tilted card.
        settings.style = .customWallpaper(wallpaper)
        settings.border.isEnabled = true
        settings.border.style = .glass
        settings.border.thickness = 0.06
        for blur in [0.2, 1] {
            settings.border.blur = blur
            await compare("frosting by \(blur)", 450)
        }
        settings.camera.rollDegrees = 12
        await compare("turning a frosted card", 450)
        print("PASS: the live scene shows what an export contains, through 400 changes (at most \(worst.max) levels, mean \(worst.mean))")
    }

    // MARK: - Canvas view

    /// What a view has on screen. Reading a view's pixels makes it draw again,
    /// which would hide a pane that was never told to; so this keeps what each
    /// pane last drew of its own accord.
    final class Screen {
        private let view: AnnoCanvasNSView
        private var drawn: Set<ObjectIdentifier> = []
        private var pictures: [ObjectIdentifier: CGImage] = [:]

        init(_ view: AnnoCanvasNSView) {
            self.view = view
            for case let pane as AnnoCanvasPane in view.subviews {
                let content = pane.content, id = ObjectIdentifier(pane)
                pane.content = { [weak self] context in
                    self?.drawn.insert(id)
                    content?(context)
                }
            }
        }

        func read() -> CGContext {
            view.window!.displayIfNeeded()
            CATransaction.flush()
            let fresh = drawn
            let screen = bitmap(Int(view.bounds.width), Int(view.bounds.height))
            for case let pane as AnnoCanvasPane in view.subviews {
                let id = ObjectIdentifier(pane)
                guard pane.isShown else { pictures[id] = nil; continue }
                if fresh.contains(id) {
                    let context = bitmap(screen.width, screen.height)
                    pane.layer!.render(in: context)
                    pictures[id] = context.makeImage()
                }
                guard let picture = pictures[id] else { continue }
                screen.draw(picture, in: view.bounds)
            }
            // Reading made them draw; that doesn't count.
            drawn = []
            return screen
        }
    }

    static func makeCanvas(_ size: CGSize) -> (AnnoCanvasNSView, NSWindow) {
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = AnnoCanvasNSView(frame: CGRect(origin: .zero, size: size))
        window.contentView = view
        return (view, window)
    }

    static func checkCanvas() {
        var random = Seeded(state: 11)
        let image = screenshot(800, 600)
        let size = CGSize(width: 800, height: 600)
        let editor = makeEditor()
        let (kept, keptWindow) = makeCanvas(size)
        // Splits as soon as it may, to test that more than few shapes would.
        kept.splitCost = 1
        let keptScreen = Screen(kept)
        var frame = CGRect(origin: .zero, size: size)
        func configure(_ view: AnnoCanvasNSView) {
            view.configure(editor: editor, role: .everything, sourceImage: image, imageFrame: frame, imageSize: size, spotlightClip: nil)
        }
        func compare(_ what: String) {
            configure(kept)
            let (fresh, window) = makeCanvas(size)
            fresh.splitCost = .max
            let freshScreen = Screen(fresh)
            configure(fresh)
            let shown = keptScreen.read()
            let d = difference(shown, freshScreen.read())
            // Laying panes over each other rounds see-through edges once more.
            require(d.max <= 3, "after \(what) the canvas shows something stale (\(d))")
            fresh.releaseResources()
            window.close()
        }
        func point() -> Vec { Vec(.random(in: 20...780, using: &random), .random(in: 20...580, using: &random)) }

        // A box with an arrow attached, which has to follow it.
        editor.tool = .filledRectangle
        press(editor, from: Vec(500, 200), to: Vec(700, 400))
        editor.tool = .arrow
        press(editor, from: Vec(100, 300), to: Vec(600, 300))
        let box = editor.shapes[0].id

        var splits = 0, steps = 0
        let tools: [AnnotationTool] = [.filledRectangle, .arrow, .freehand, .numberedCircle, .highlight, .blur, .pixelate]
        for round in 0..<70 {
            let action = Int.random(in: 0..<8, using: &random)
            switch editor.shapes.count < 6 ? 0 : action {
            case 0, 1:
                editor.tool = tools.randomElement(using: &random)!
                let from = point()
                editor.pointerDown(PointerInfo(screenPoint: editor.pageToScreen(from), pagePoint: from))
                for _ in 0..<4 {
                    let to = point()
                    editor.pointerMove(PointerInfo(screenPoint: editor.pageToScreen(to), pagePoint: to))
                    compare("drawing with \(editor.tool) (round \(round))")
                    splits += kept.split == nil ? 0 : 1; steps += 1
                }
                editor.pointerUp(PointerInfo(screenPoint: editor.pageToScreen(from), pagePoint: from))
            case 2, 3, 4:
                editor.tool = .select
                editor.selectedIds = action == 4 && editor.document.shape(box) != nil ? [box]
                    : Set((0...Int.random(in: 0...1, using: &random)).map { _ in
                        editor.shapes.randomElement(using: &random)!.id
                    })
                for _ in 0..<4 {
                    editor.nudgeSelected(dx: .random(in: -30...30, using: &random), dy: .random(in: -30...30, using: &random))
                    compare("moving shapes (round \(round))")
                    splits += kept.split == nil ? 0 : 1; steps += 1
                }
            case 5: editor.undo()
            case 6: editor.redo()
            default: frame = frame.width == 800 ? CGRect(x: 40, y: 30, width: 640, height: 480) : CGRect(origin: .zero, size: size)
            }
            compare("action \(action) (round \(round))")
        }
        require(splits > steps / 4, "drags should get a pane of their own (\(splits) of \(steps))")
        kept.releaseResources()
        keptWindow.close()
        print("PASS: the canvas redraws all that \(steps) random edits touch (\(splits) in a pane of their own)")
    }

    static func main() async {
        _ = NSApplication.shared
        checkBoundArrow()
        checkRedactions()
        checkPastedImages()
        checkUndo()
        checkInteraction()
        writePictures()
        checkSaveOver()
        checkCrop()
        checkShadow()
        await checkLiveScene()
        checkCanvas()
    }
}

/// The same sequence on every run, so a failure can be looked into.
struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
