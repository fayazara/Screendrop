import AppKit
import SwiftUI

/// The annotation layer: one `NSView` that draws every shape and the selection chrome.
///
/// It is a pure renderer. The pointer and the text caret belong to `AnnoCanvasInputView`, which
/// lies over it.
struct AnnoCanvasLayer: NSViewRepresentable {
    /// What one layer draws. A blurred scene is drawn with its shapes elsewhere, under a crisp
    /// layer of selection chrome, so handles stay sharp.
    enum Role {
        /// Shapes and selection chrome.
        case everything
        /// The shapes alone.
        case shapes
        /// Nothing, while a blurred scene shows the shapes. It keeps its place in the tree.
        case standby
        /// The selection chrome alone.
        case chrome

        var drawsShapes: Bool { self == .everything || self == .shapes }
        var drawsChrome: Bool { self == .everything || self == .chrome }
        /// The one of a pair that stays when the other goes.
        var isBase: Bool { self != .chrome }
    }

    let editor: AnnoEditor
    var role = Role.everything
    let sourceImage: CGImage?
    let imageFrame: CGRect
    let imageSize: CGSize
    let spotlightClip: CGPath?
    /// Bumped by the model on every change, so SwiftUI knows to push a redraw through.
    let revision: Int

    func makeNSView(context: Context) -> AnnoCanvasNSView {
        let view = AnnoCanvasNSView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: AnnoCanvasNSView, context: Context) {
        view.configure(
            editor: editor,
            role: role,
            sourceImage: sourceImage,
            imageFrame: imageFrame,
            imageSize: imageSize,
            spotlightClip: spotlightClip
        )
    }

    static func dismantleNSView(_ view: AnnoCanvasNSView, coordinator: ()) {
        view.releaseResources()
    }
}

/// Draws in panes laid over each other. Usually one holds every shape. While the same shapes keep
/// changing, as in a drag, they get a pane of their own between what is under and over them, and
/// each step redraws only that. The selection chrome is always apart, so selecting something
/// doesn't redraw the shapes.
@MainActor
final class AnnoCanvasNSView: NSView {
    /// How much work the shapes staying put must be (`cost(of:)`) before keeping them apart is
    /// worth the memory. Timing them can't tell: a view's drawing is recorded, and painted later.
    var splitCost = 12

    private var editor: AnnoEditor?
    private var role = AnnoCanvasLayer.Role.everything
    private var sourceImage: CGImage?
    private var imageFrame: CGRect = .zero
    private var imageSize: CGSize = .zero
    private var spotlightClip: CGPath?

    private let below = AnnoCanvasPane()
    private let moving = AnnoCanvasPane()
    private let above = AnnoCanvasPane()
    private let chrome = AnnoCanvasPane()

    /// Where the shapes sit and what they are drawn from. SwiftUI updates this view for any change
    /// around it, a pointer moving over the canvas included, and most have nothing to redraw.
    private struct ShapeLayout: Equatable {
        var drawsShapes: Bool
        var source: ObjectIdentifier?
        var imageFrame: CGRect
        var imageSize: CGSize
        var spotlightClip: CGPath?
    }

    /// Everything the selection chrome depends on.
    private struct ChromeState: Equatable {
        var drawsChrome: Bool
        var imageFrame: CGRect
        var imageSize: CGSize
        var documentVersion: Int
        var tool: AnnotationTool
        var selectedIds: Set<AnnoShapeID>
        var editingTextId: AnnoShapeID?
        var hintedBindingId: AnnoShapeID?
        var hoveredId: AnnoShapeID?
        var brush: CGRect?
        var guides: [SnapGuide]
    }

    private var shapeLayout: ShapeLayout?
    private var chromeState: ChromeState?
    /// What the shape panes were last asked to show.
    private var shownVersion = -1
    private var shownOrder: [AnnoShapeID] = []
    private var lastChanged: ClosedRange<Int>?
    /// The steps `moving` draws, out of how many; nil while `below` draws them all.
    private(set) var split: (steps: ClosedRange<Int>, count: Int)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for pane in [below, moving, above, chrome] {
            pane.frame = bounds
            pane.autoresizingMask = [.width, .height]
            addSubview(pane)
        }
        moving.isShown = false
        above.isShown = false
        below.content = { [weak self] context in
            guard let self else { return }
            guard let split = self.split else {
                self.drawShapes(in: context) { $0[...] }
                return
            }
            self.drawShapes(in: context) { $0.prefix(split.steps.lowerBound) }
        }
        moving.content = { [weak self] context in
            guard let self, let split = self.split else { return }
            self.drawShapes(in: context) {
                $0.dropFirst(split.steps.lowerBound).dropLast(split.count - 1 - split.steps.upperBound)
            }
        }
        above.content = { [weak self] context in
            guard let self, let split = self.split else { return }
            self.drawShapes(in: context) { $0.suffix(split.count - 1 - split.steps.upperBound) }
        }
        chrome.content = { [weak self] context in
            guard let self, let editor = self.editor, self.role.drawsChrome,
                  self.imageSize.width > 0, self.imageFrame.width > 0 else { return }
            self.drawOverlays(editor: editor, in: context)
        }
    }

    required init?(coder: NSCoder) { nil }

    func releaseResources() {
        if role.isBase {
            editor?.redactionPreviews.releaseResources()
            AnnoShapeDrawing.clearCaches()
        }
        editor = nil
        sourceImage = nil
        spotlightClip = nil
        shapeLayout = nil
        chromeState = nil
        shownVersion = -1
        shownOrder = []
        lastChanged = nil
        split = nil
        for pane in [below, moving, above, chrome] { pane.isShown = false }
    }

    /// Page space is y-down, like the image and like the engine.
    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(
        editor: AnnoEditor,
        role: AnnoCanvasLayer.Role,
        sourceImage: CGImage?,
        imageFrame: CGRect,
        imageSize: CGSize,
        spotlightClip: CGPath?
    ) {
        self.editor = editor
        self.role = role
        if role.drawsChrome {
            editor.onOverlayChange = { [weak self] in
                guard let self, let editor = self.editor else { return }
                updateChrome(editor)
            }
        }
        self.sourceImage = sourceImage
        editor.redactionPreviews.configure(source: sourceImage, imageFrame: imageFrame)
        self.spotlightClip = spotlightClip
        self.imageFrame = imageFrame
        self.imageSize = imageSize
        // The editor's camera has to track the layout even when no pointer event has fired -
        // otherwise a window resize leaves the selection chrome drawing against a stale frame.
        editor.viewport = AnnoViewport(imageFrame: imageFrame, imageSize: imageSize)

        updateChrome(editor)
        updateShapes(editor)
    }

    private func updateChrome(_ editor: AnnoEditor) {
        let state = ChromeState(
            drawsChrome: role.drawsChrome,
            imageFrame: imageFrame,
            imageSize: imageSize,
            documentVersion: editor.document.version,
            tool: editor.tool,
            selectedIds: editor.selectedIds,
            editingTextId: editor.editingTextId,
            hintedBindingId: editor.hintedBindingId,
            hoveredId: editor.hoveredId,
            brush: editor.brush?.cgRect,
            guides: editor.snapGuides
        )
        guard state != chromeState else { return }
        chromeState = state
        chrome.isShown = role.drawsChrome
            && (editor.hintedBindingId != nil || editor.brush != nil || editor.hoveredId != nil
                || !editor.snapGuides.isEmpty || !editor.selectedIds.isEmpty)
        chrome.needsDisplay = true
    }

    private func updateShapes(_ editor: AnnoEditor) {
        let layout = ShapeLayout(
            drawsShapes: role.drawsShapes,
            source: sourceImage.map(ObjectIdentifier.init),
            imageFrame: imageFrame,
            imageSize: imageSize,
            spotlightClip: spotlightClip
        )
        let document = editor.document
        guard layout != shapeLayout || document.version != shownVersion else { return }

        let steps = AnnoShapeDrawing.steps(document)
        let order = steps.flatMap { $0.shapes.map(\.id) }
        defer {
            shapeLayout = layout
            shownVersion = document.version
            shownOrder = order
        }
        // A mask samples the layers beneath it. Keep them in one pane so moving an image
        // also invalidates the mask and its spotlight sample.
        let composite = document.shapes.contains(where: { $0.isImage }) && document.shapes.contains(where: { $0.isRedaction })
        guard !composite, layout == shapeLayout, order == shownOrder else {
            lastChanged = nil
            show(split: nil, isEmpty: !role.drawsShapes || steps.isEmpty)
            return
        }

        let changed = steps.indices.filter { index in
            steps[index].shapes.contains { document.hasChanged($0.id, since: shownVersion) }
        }
        guard let first = changed.first, let last = changed.last else { return }
        let range = first...last
        defer { lastChanged = range }
        if let split, split.count == steps.count, split.steps.contains(first), split.steps.contains(last) {
            moving.needsDisplay = true
        } else if range == lastChanged,
                  Self.cost(of: steps[..<first]) + Self.cost(of: steps[(last + 1)...]) >= splitCost {
            show(split: (range, steps.count), isEmpty: false)
        } else {
            show(split: nil, isEmpty: !role.drawsShapes)
        }
    }

    /// Roughly, in plain shapes: a dozen of those take about a millisecond on a large canvas.
    private static func cost(of steps: ArraySlice<AnnoShapeDrawing.Step>) -> Int {
        steps.reduce(0) { total, step in
            switch step {
            case .redaction, .spotlight: total + 6
            case let .shape(shape): if case .draw = shape.kind { total + 3 } else { total + 1 }
            }
        }
    }

    private func show(split: (steps: ClosedRange<Int>, count: Int)?, isEmpty: Bool) {
        self.split = split
        below.isShown = !isEmpty && split?.steps.lowerBound != 0
        moving.isShown = split != nil
        above.isShown = split.map { $0.steps.upperBound < $0.count - 1 } ?? false
        for pane in [below, moving, above] { pane.needsDisplay = true }
    }

    // MARK: - Drawing

    private var pageToView: CGAffineTransform {
        let scale = imageFrame.width / imageSize.width
        return CGAffineTransform(translationX: imageFrame.minX, y: imageFrame.minY)
            .scaledBy(x: scale, y: scale)
    }

    private func drawShapes(
        in context: CGContext,
        _ choose: ([AnnoShapeDrawing.Step]) -> ArraySlice<AnnoShapeDrawing.Step>
    ) {
        guard let editor, role.drawsShapes, imageSize.width > 0, imageFrame.width > 0 else { return }
        let target = AnnoShapeDrawing.Target(
            transform: pageToView,
            pageSize: imageSize,
            samplesPerPageUnit: sourceImage.map { CGFloat($0.width) / imageSize.width } ?? 1,
            sample: { [sourceImage] rect in
                // The rect arrives in view coordinates; both spaces are y-down, so this is a
                // straight scale into the screenshot's own pixels.
                guard let sourceImage, self.imageFrame.width > 0, self.imageFrame.height > 0 else { return nil }
                let sx = CGFloat(sourceImage.width) / self.imageFrame.width
                let sy = CGFloat(sourceImage.height) / self.imageFrame.height
                let crop = CGRect(
                    x: (rect.minX - self.imageFrame.minX) * sx,
                    y: (rect.minY - self.imageFrame.minY) * sy,
                    width: rect.width * sx,
                    height: rect.height * sy
                ).integral.intersection(
                    CGRect(x: 0, y: 0, width: sourceImage.width, height: sourceImage.height)
                )
                guard crop.width >= 1, crop.height >= 1 else { return nil }
                return sourceImage.cropping(to: crop)
            },
            samplableRect: imageFrame,
            spotlightClip: spotlightClip,
            isFlippedContext: true,
            redactionPreviewCache: editor.redactionPreviews,
            previewSource: sourceImage
        )

        let steps = AnnoShapeDrawing.steps(editor.document)
        AnnoShapeDrawing.draw(choose(steps), of: editor.document, in: context, target: target)
    }

    // MARK: - Overlays

    /// What is drawn over the shapes, in view space so it keeps a constant weight at any zoom.
    private func drawOverlays(editor: AnnoEditor, in context: CGContext) {
        if let id = editor.hintedBindingId { drawHint(id, editor, in: context) }
        if let id = editor.hoveredId, !editor.selectedIds.contains(id) { drawHover(id, editor, in: context) }
        if let brush = editor.brush {
            fillAndStroke(CGPath(rect: brush.cgRect.applying(pageToView), transform: nil), in: context)
        }
        drawSelection(editor, in: context)
        drawGuides(editor.snapGuides, in: context)
    }

    private static let lineWidth = 1.5

    private func fillAndStroke(_ path: CGPath, in context: CGContext) {
        context.addPath(path)
        context.setFillColor(AnnoTheme.selectionFill.cgColor)
        context.fillPath()
        stroke(path, in: context)
    }

    private func stroke(_ path: CGPath, _ color: NSColor = AnnoTheme.selectionStroke, in context: CGContext) {
        context.addPath(path)
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(Self.lineWidth)
        context.strokePath()
    }

    /// The line a shape is, on screen.
    private func outline(_ shape: AnnoShape, _ editor: AnnoEditor) -> CGPath {
        var transform = shape.pageTransform.cgAffineTransform.concatenating(pageToView)
        if shape.isArrow, let info = editor.document.arrowInfo(shape.id) {
            return ArrowPath.body(info).solidPath().copy(using: &transform) ?? CGMutablePath()
        }
        let geometry = editor.document.geometry(shape), path = CGMutablePath()
        path.addLines(between: geometry.vertices.map(\.cgPoint), transform: transform)
        if geometry.isClosed { path.closeSubpath() }
        return path
    }

    /// The shape an arrow is about to attach to.
    private func drawHint(_ id: AnnoShapeID, _ editor: AnnoEditor, in context: CGContext) {
        guard let shape = editor.document.shape(id) else { return }
        let path = outline(shape, editor)
        if shape.drawProps == nil { fillAndStroke(path, in: context) } else { stroke(path, in: context) }
    }

    /// The shape a click would pick up.
    private func drawHover(_ id: AnnoShapeID, _ editor: AnnoEditor, in context: CGContext) {
        guard let shape = editor.document.shape(id) else { return }
        stroke(outline(shape, editor), in: context)
    }

    private func drawSelection(_ editor: AnnoEditor, in context: CGContext) {
        guard editor.tool == .select || editor.editingTextId != nil, let bounds = editor.selectionBounds else { return }

        if let arrow = editor.selectedArrow, let info = editor.document.arrowInfo(arrow.id) {
            // Where an attached arrow is aimed, past its visible tip.
            var transform = arrow.pageTransform.cgAffineTransform.concatenating(pageToView)
            if let aim = ArrowPath.handles(info).solidPath().copy(using: &transform) {
                context.setLineDash(phase: 0, lengths: [4, 4])
                context.addPath(aim)
                context.setStrokeColor(AnnoTheme.selectionStroke.withAlphaComponent(0.5).cgColor)
                context.setLineWidth(1)
                context.strokePath()
                context.setLineDash(phase: 0, lengths: [])
            }
            for handle in editor.arrowHandles(arrow) {
                let point = editor.pageToScreen(handle.page)
                drawHandle(CGPath(ellipseIn: CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8), transform: nil), in: context)
            }
            return
        }

        let frame = CGMutablePath()
        frame.addRect(bounds.box.cgRect, transform: bounds.transform.cgAffineTransform.concatenating(pageToView))
        stroke(frame, in: context)
        // While typing the frame shows what is being typed into, and there is nothing to grab.
        guard editor.showsHandles else { return }

        // Only the corners are drawn. The sides and the turning zones stay live but unseen, which
        // is what keeps the selection quiet. On a small shape they shrink, to leave it visible.
        let shortest = Swift.min(bounds.box.w, bounds.box.h) * editor.viewport.scale
        let side = clamp(shortest / 2.5, 5, 8)
        let turn = CGAffineTransform(rotationAngle: bounds.rotation)
        for corner in bounds.pageCorners {
            let center = editor.pageToScreen(corner)
            let square = CGMutablePath()
            square.addRect(
                CGRect(x: -side / 2, y: -side / 2, width: side, height: side),
                transform: turn.concatenating(CGAffineTransform(translationX: center.x, y: center.y))
            )
            drawHandle(square, in: context)
        }
    }

    private func drawHandle(_ path: CGPath, in context: CGContext) {
        context.addPath(path)
        context.setFillColor(AnnoTheme.handleFill.cgColor)
        context.fillPath()
        stroke(path, in: context)
    }

    private func drawGuides(_ guides: [SnapGuide], in context: CGContext) {
        guard !guides.isEmpty else { return }
        context.setStrokeColor(AnnoTheme.snapGuide.cgColor)
        context.setLineWidth(1)
        for guide in guides {
            func point(_ along: Double) -> CGPoint {
                (guide.isVertical ? CGPoint(x: guide.position, y: along) : CGPoint(x: along, y: guide.position))
                    .applying(pageToView)
            }
            let start = point(guide.start), end = point(guide.end)
            context.move(to: start)
            context.addLine(to: end)
            // An equal gap is a line between two ticks.
            if guide.gap != nil {
                let tick = guide.isVertical ? CGVector(dx: 4, dy: 0) : CGVector(dx: 0, dy: 4)
                for end in [start, end] {
                    context.move(to: CGPoint(x: end.x - tick.dx, y: end.y - tick.dy))
                    context.addLine(to: CGPoint(x: end.x + tick.dx, y: end.y + tick.dy))
                }
            }
        }
        context.strokePath()
    }
}

/// One see-through layer of the canvas.
@MainActor
final class AnnoCanvasPane: NSView {
    var content: ((CGContext) -> Void)?

    /// Hidden panes give their pixels back.
    var isShown = true {
        didSet {
            guard isShown != oldValue else { return }
            isHidden = !isShown
            if isShown { needsDisplay = true } else { layer?.contents = nil }
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func setFrameSize(_ size: NSSize) {
        let isNew = size != frame.size
        super.setFrameSize(size)
        if isNew { needsDisplay = true }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        // Every colour is dynamic; resolving them needs the view's appearance to be current.
        effectiveAppearance.performAsCurrentDrawingAppearance { content?(context) }
    }
}
