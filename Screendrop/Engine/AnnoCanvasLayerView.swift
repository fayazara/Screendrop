import AppKit
import SwiftUI

/// The annotation layer: one `NSView` that draws every shape and the selection chrome.
///
/// It is a pure renderer. Pointer input still arrives through `AnnotationCanvas`'s existing
/// gesture, which already unprojects the camera transform and owns zoom and pan - so the engine
/// gets clean page-space points without this view having to re-implement any of that.
///
/// Ported in spirit from the drawing-app's `UI/CanvasView.swift`, minus the parts that belong to
/// Screendrop's chrome (grid, background, its own camera).
struct AnnoCanvasLayer: NSViewRepresentable {
    /// What one layer draws. A blurred scene is drawn with its shapes elsewhere, under a crisp
    /// layer of selection chrome, so handles stay sharp and only one view owns the text caret.
    enum Role {
        /// Shapes and selection chrome, and the caret while text is being typed.
        case everything
        /// The shapes alone; still the view that hosts the caret.
        case shapes
        /// Nothing, while a blurred scene shows the shapes; still the view that hosts the caret.
        case standby
        /// The selection chrome alone.
        case chrome

        var drawsShapes: Bool { self == .everything || self == .shapes }
        var drawsChrome: Bool { self == .everything || self == .chrome }
        var hostsCaret: Bool { self != .chrome }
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

    private var textOverlay: AnnoTextEditorOverlay?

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
        /// Drawn by its text overlay instead.
        var editingTextId: AnnoShapeID?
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
        var brush: CGRect?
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
        textOverlay?.removeFromSuperview()
        textOverlay = nil
        if role.hostsCaret {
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

    /// Transparent to the pointer except where the text caret is: the drag gesture that drives the
    /// engine lives in SwiftUI, and it only fires if this view declines the event.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let textOverlay else { return nil }
        return textOverlay.frame.contains(convert(point, from: superview)) ? textOverlay : nil
    }

    func configure(
        editor: AnnoEditor,
        role: AnnoCanvasLayer.Role,
        sourceImage: CGImage?,
        imageFrame: CGRect,
        imageSize: CGSize,
        spotlightClip: CGPath?
    ) {
        let isNewHost = role.hostsCaret && (self.editor !== editor || !self.role.hostsCaret)
        self.editor = editor
        self.role = role
        if isNewHost {
            editor.onEditingTextChanged = { [weak self] id in
                self?.updateTextOverlay(for: id)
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

        // Attach or tear down the caret to match the engine, and keep it lined up with its shape
        // as the document, the camera or the layout move underneath it.
        if role.hostsCaret {
            if textOverlay?.window != nil || editor.editingTextId != nil {
                updateTextOverlay(for: editor.editingTextId)
            }
            textOverlay?.sync()
        }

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
            brush: editor.brush?.cgRect
        )
        guard state != chromeState else { return }
        chromeState = state
        chrome.isShown = role.drawsChrome
            && (editor.hintedBindingId != nil || editor.brush != nil || !editor.selectedIds.isEmpty)
        chrome.needsDisplay = true
    }

    private func updateShapes(_ editor: AnnoEditor) {
        let layout = ShapeLayout(
            drawsShapes: role.drawsShapes,
            source: sourceImage.map(ObjectIdentifier.init),
            imageFrame: imageFrame,
            imageSize: imageSize,
            spotlightClip: spotlightClip,
            editingTextId: editor.editingTextId
        )
        let document = editor.document
        guard layout != shapeLayout || document.version != shownVersion else { return }

        let steps = AnnoShapeDrawing.steps(document, skipping: editor.editingTextId)
        let order = steps.flatMap { $0.shapes.map(\.id) }
        defer {
            shapeLayout = layout
            shownVersion = document.version
            shownOrder = order
        }
        guard layout == shapeLayout, order == shownOrder else {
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

    /// Attach, detach or retarget the editing overlay to follow `editingTextId`.
    private func updateTextOverlay(for id: AnnoShapeID?) {
        guard let editor else { return }
        if let id, textOverlay?.editedShapeId == id { return }

        textOverlay?.removeFromSuperview()
        textOverlay = nil
        guard let id else { return }

        let overlay = AnnoTextEditorOverlay(editor: editor, shapeId: id)
        addSubview(overlay)
        overlay.loadText()
        window?.makeFirstResponder(overlay)
        textOverlay = overlay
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
            redactionPreviewCache: editor.redactionPreviews
        )

        // The shape being typed into is drawn by its text overlay instead, so the two don't double
        // up while the caret is live.
        let steps = AnnoShapeDrawing.steps(editor.document, skipping: editor.editingTextId)
        AnnoShapeDrawing.draw(choose(steps), of: editor.document, in: context, target: target)
    }

    // MARK: - Overlays

    /// Selection, handles and the brush, drawn in view space so they keep a constant weight at any
    /// zoom.
    private func drawOverlays(editor: AnnoEditor, in context: CGContext) {
        let accent = AnnoTheme.selectionStroke
        let lineWidth = 1.5

        if let hintedId = editor.hintedBindingId, let corners = editor.document.pageCorners(hintedId) {
            let path = CGMutablePath()
            path.addLines(between: corners.map { editor.pageToScreen($0).cgPoint })
            path.closeSubpath()
            context.addPath(path)
            context.setStrokeColor(accent.cgColor)
            context.setLineWidth(lineWidth)
            context.strokePath()
            context.addPath(path)
            context.setFillColor(AnnoTheme.selectionFill.cgColor)
            context.fillPath()
        }

        if let brush = editor.brush {
            let origin = editor.pageToScreen(Vec(brush.minX, brush.minY))
            let end = editor.pageToScreen(Vec(brush.maxX, brush.maxY))
            let rect = CGRect(x: origin.x, y: origin.y, width: end.x - origin.x, height: end.y - origin.y)
            context.setFillColor(AnnoTheme.selectionFill.cgColor)
            context.fill(rect)
            context.setStrokeColor(accent.cgColor)
            context.setLineWidth(lineWidth)
            context.stroke(rect)
        }

        // While text is being typed the selection frame stays hidden - the text view is the only
        // affordance.
        guard editor.editingTextId == nil, editor.tool == .select, !editor.selectedIds.isEmpty else { return }

        // A lone arrow shows its own handles, since resizing it as a box makes no sense.
        if editor.selectedIds.count == 1, let shape = editor.selectedShapes.first, shape.isArrow,
           let info = editor.document.arrowInfo(shape.id) {
            let transform = shape.pageTransform
            var combined = transform.cgAffineTransform.concatenating(pageToView)
            if let guidePath = ArrowPath.handles(info).solidPath().copy(using: &combined) {
                context.addPath(guidePath)
                context.setStrokeColor(accent.withAlphaComponent(0.5).cgColor)
                context.setLineWidth(1)
                context.setLineDash(phase: 0, lengths: [4, 4])
                context.strokePath()
                context.setLineDash(phase: 0, lengths: [])
            }

            for point in [info.start.handle, info.middle, info.end.handle] {
                drawRoundHandle(at: editor.pageToScreen(transform.applyToPoint(point)), in: context)
            }
            return
        }

        guard let bounds = editor.selectionBounds else { return }

        // Draw in the selection's own frame so the box and its corner squares follow a rotated
        // shape. Sizes are divided by the scale to come out fixed on screen.
        let transform = bounds.transform.cgAffineTransform.concatenating(pageToView)
        let scale = imageFrame.width / imageSize.width
        let box = bounds.box

        let framePath = CGMutablePath()
        framePath.addRect(box.cgRect, transform: transform)
        context.addPath(framePath)
        context.setStrokeColor(accent.cgColor)
        context.setLineWidth(lineWidth)
        context.strokePath()

        // Only the corners are drawn. The edge and rotate handles stay live for hit testing but are
        // invisible, which is what keeps the selection quiet.
        let handleSize = 8.0 / scale
        let cornersPath = CGMutablePath()
        for corner in box.corners {
            cornersPath.addRect(
                CGRect(
                    x: corner.x - handleSize / 2,
                    y: corner.y - handleSize / 2,
                    width: handleSize,
                    height: handleSize
                ),
                transform: transform
            )
        }
        context.addPath(cornersPath)
        context.setFillColor(AnnoTheme.handleFill.cgColor)
        context.fillPath()
        context.addPath(cornersPath)
        context.setStrokeColor(accent.cgColor)
        context.setLineWidth(lineWidth)
        context.strokePath()
    }

    private func drawRoundHandle(at point: Vec, in context: CGContext) {
        let rect = CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8)
        context.setFillColor(AnnoTheme.handleFill.cgColor)
        context.fillEllipse(in: rect)
        context.setStrokeColor(AnnoTheme.selectionStroke.cgColor)
        context.setLineWidth(1.5)
        context.strokeEllipse(in: rect)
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
