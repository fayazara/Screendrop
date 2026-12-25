import AppKit
import Foundation

/// The annotation editor: the document, the selection, the current tool and the in-flight
/// interaction. Ported from the drawing-app's `Editor/Editor.swift`.
///
/// Page space is the screenshot's own pixel space. The canvas hands the editor a `viewport`
/// describing where the image sits on screen and at what scale, and every screen/page conversion
/// goes through that - so panning, zooming and the background layout stay owned by the existing
/// Screendrop chrome while the engine stays a pure model.

@MainActor
final class AnnoEditor {
    private(set) var document = AnnoDocument()
    var selectedIds: Set<AnnoShapeID> = []
    var viewport = AnnoViewport() {
        didSet { if viewport != oldValue { onViewportChange?() } }
    }
    /// Processed redactions, shared by every canvas layer that draws this document.
    let redactionPreviews = AnnoRedactionPreviewCache()

    var tool: AnnotationTool = .rectangle {
        didSet {
            guard tool != oldValue else { return }
            stopEditingText()
            if tool != .select { selectedIds.removeAll() }
        }
    }

    /// The styles applied to newly created shapes.
    var currentSwatch: AnnotationSwatch = .red
    /// Stroke width as the inspector's slider value; converted to page units on creation.
    var currentStrokeWidth: Double = 4
    var currentRedactionDensity: Double = 0.55
    var currentTextFontSize: Double = 48
    var currentFontFamily: AnnoFontFamily = .pro
    var currentTextIsBold = true
    var currentTextIsItalic = false
    var currentTextIsUnderline = false
    var currentTextAlign: TextAlign = .start
    var currentArrowheadStart: Arrowhead = .none
    var currentArrowheadEnd: Arrowhead = .arrow

    /// The shape being typed into: a text, or a callout's number. The canvas goes on drawing it;
    /// the text view over it only adds the caret and the selected range.
    var editingTextId: AnnoShapeID?
    /// What to select in it as it opens.
    var textSelection = TextSelection.all
    enum TextStyleKey { case bold, italic, underline }
    /// ⌘B, ⌘I and ⌘U while typing.
    var onTextStyleKey: ((TextStyleKey) -> Void)?
    var onEditingTextChanged: ((AnnoShapeID?) -> Void)?

    /// The part of page space an export contains: the image, or the whole
    /// canvas when it has a background. Shapes are kept inside it while
    /// they are moved, resized or reshaped. `nil` leaves them free.
    var pageLimits: Box?

    private(set) var interaction: AnnoInteraction = .idle
    /// The brush rectangle while box-selecting, in page space.
    private(set) var brush: Box?
    /// The shape an arrow terminal would bind to if the pointer were released now.
    private(set) var hintedBindingId: AnnoShapeID?
    /// The shape a click would pick up.
    private(set) var hoveredId: AnnoShapeID?
    /// What the drag is held against.
    private(set) var snapGuides: [SnapGuide] = []

    /// Whether the last press could be the first of a double click. One that drew something or
    /// closed a text can't.
    var lastPressCanDouble = false

    /// An undo step a drag has open, and what was selected before it.
    private var openStep: (selection: Set<AnnoShapeID>, tool: AnnotationTool)?

    private var undoStack: [AnnoDocument.Snapshot] = []
    private var redoStack: [AnnoDocument.Snapshot] = []
    /// What the last `markUndo` cleared, for a step that turns out to have changed nothing.
    private var redoBeforeMark: [AnnoDocument.Snapshot] = []

    /// A continuous control being dragged, whose changes make a single undo step.
    private struct StyleStream {
        let control: StyleControl
        let selection: Set<AnnoShapeID>
        let documentVersion: Int
        let time: ContinuousClock.Instant
    }

    private var styleStream: StyleStream?

    /// Called after every change, for the canvas to redraw itself.
    var onChange: (() -> Void)?
    /// Called when only what is drawn over the shapes changed.
    var onOverlayChange: (() -> Void)?
    /// Called when the page moves under the view, for the caret to follow.
    var onViewportChange: (() -> Void)?

    func notifyChanged() { onChange?() }

    func setInteraction(_ interaction: AnnoInteraction) { self.interaction = interaction }
    func setBrush(_ brush: Box?) { self.brush = brush }
    func setHintedBinding(_ id: AnnoShapeID?) { hintedBindingId = id }
    func setSnapGuides(_ guides: [SnapGuide]) { snapGuides = guides }

    func setHovered(_ id: AnnoShapeID?) {
        guard hoveredId != id else { return }
        hoveredId = id
        onOverlayChange?()
    }

    // MARK: - Camera

    func pageToScreen(_ p: Vec) -> Vec {
        let s = viewport.scale
        return Vec(
            Double(viewport.imageFrame.minX) + p.x * s,
            Double(viewport.imageFrame.minY) + p.y * s
        )
    }

    func screenToPage(_ p: Vec) -> Vec {
        let s = viewport.scale
        guard s != 0 else { return p }
        return Vec(
            (p.x - Double(viewport.imageFrame.minX)) / s,
            (p.y - Double(viewport.imageFrame.minY)) / s
        )
    }

    /// A screen-space distance expressed in page units, so hit margins and handle sizes stay a
    /// constant number of points no matter how far the canvas is zoomed.
    func pageDistance(forScreen distance: Double) -> Double {
        let s = viewport.scale
        return s == 0 ? distance : distance / s
    }

    // MARK: - Document access

    func replaceDocument(shapes: [AnnoShape], bindings: [ArrowBinding] = []) {
        document.restore(AnnoDocument.Snapshot(shapes: shapes, bindings: bindings))
        selectedIds.removeAll()
        editingTextId = nil
        interaction = .idle
        openStep = nil
        brush = nil
        hintedBindingId = nil
        hoveredId = nil
        snapGuides = []
        onEditingTextChanged?(nil)
        undoStack.removeAll()
        redoStack.removeAll()
        redoBeforeMark.removeAll()
        styleStream = nil
        notifyChanged()
    }

    var shapes: [AnnoShape] { document.shapes }

    /// The shapes with their undo history, for a mode that puts other shapes
    /// on the canvas and may have to give these back as they were.
    struct SavedState {
        fileprivate let document: AnnoDocument.Snapshot
        fileprivate let undoStack: [AnnoDocument.Snapshot]
        fileprivate let redoStack: [AnnoDocument.Snapshot]
    }

    func savedState() -> SavedState {
        SavedState(document: document.snapshot(), undoStack: undoStack, redoStack: redoStack)
    }

    func restore(_ state: SavedState) {
        replaceDocument(shapes: state.document.shapes, bindings: state.document.bindings)
        undoStack = state.undoStack
        redoStack = state.redoStack
        notifyChanged()
    }

    // MARK: - Undo

    func markUndo() {
        undoStack.append(document.snapshot())
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoBeforeMark = redoStack
        redoStack.removeAll()
        styleStream = nil
    }

    /// Takes back the last `markUndo` if nothing changed since: a press that only selected a shape,
    /// or an arrow too short to keep. Otherwise undo would appear to do nothing, and redo would be
    /// lost to a click.
    func discardEmptyUndoStep() {
        guard let last = undoStack.last, redoStack.isEmpty, last == document.snapshot() else { return }
        undoStack.removeLast()
        redoStack = redoBeforeMark
        redoBeforeMark = []
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    /// Opens the step a drag makes, so that Escape can take it back whole.
    func beginStep() {
        guard openStep == nil else { return }
        openStep = (selectedIds, tool)
        markUndo()
    }

    /// Closes the step, dropping it if the drag came to nothing.
    func endStep() {
        guard openStep != nil else { return }
        openStep = nil
        discardEmptyUndoStep()
    }

    /// Takes the open step back, as if the drag had never started.
    func cancelStep() {
        guard let step = openStep, let snapshot = undoStack.popLast() else { return }
        openStep = nil
        document.restore(snapshot)
        redoStack = redoBeforeMark
        redoBeforeMark = []
        tool = step.tool
        selectedIds = step.selection.filter { document.shape($0) != nil }
    }

    func undo() { stepHistory(from: \.undoStack, to: \.redoStack) }
    func redo() { stepHistory(from: \.redoStack, to: \.undoStack) }

    private func stepHistory(
        from source: ReferenceWritableKeyPath<AnnoEditor, [AnnoDocument.Snapshot]>,
        to destination: ReferenceWritableKeyPath<AnnoEditor, [AnnoDocument.Snapshot]>
    ) {
        // Mid-drag, undo means the drag.
        if !interaction.isIdle {
            cancelInteraction()
            return
        }
        // What is being typed is a step like any other once it is closed.
        stopEditingText()
        guard let snapshot = self[keyPath: source].popLast() else { return }
        self[keyPath: destination].append(document.snapshot())
        styleStream = nil
        document.restore(snapshot)
        selectedIds = selectedIds.filter { document.shape($0) != nil }
        if let hoveredId, document.shape(hoveredId) == nil { self.hoveredId = nil }
        notifyChanged()
    }

    // MARK: - Selection

    var selectedShapes: [AnnoShape] {
        document.shapes.filter { selectedIds.contains($0.id) }
    }

    /// The selection frame. A lone shape keeps its own rotated frame; several shapes share an
    /// axis-aligned page-space frame.
    var selectionBounds: AnnoSelectionBounds? {
        let selected = selectedShapes
        guard !selected.isEmpty else { return nil }
        if selected.count == 1 {
            let shape = selected[0]
            return AnnoSelectionBounds(box: document.geometry(shape).bounds, transform: shape.pageTransform, rotation: shape.rotation)
        }
        let boxes = selected.compactMap { document.pageBounds($0.id) }
        guard !boxes.isEmpty else { return nil }
        return AnnoSelectionBounds(box: Box.common(boxes), transform: .identity)
    }

    // MARK: - Style

    /// Stroke width in page units. The inspector's slider is authored against a 900px image, the
    /// same reference the old renderer used, so existing presets keep their look.
    func pageStrokeWidth(_ sliderValue: Double) -> Double {
        let edge = Swift.max(Double(viewport.imageSize.width), Double(viewport.imageSize.height))
        guard edge > 0 else { return sliderValue }
        return Swift.max(1, sliderValue * edge / 900)
    }

    func sliderStrokeWidth(_ pageWidth: Double) -> Double {
        let edge = Swift.max(Double(viewport.imageSize.width), Double(viewport.imageSize.height))
        guard edge > 0 else { return pageWidth }
        return pageWidth * 900 / edge
    }

    /// Controls that send a stream of values while they are dragged.
    enum StyleControl {
        case strokeWidth, redactionDensity, fontSize, nudge
    }

    /// Restyles the selection. Values streaming from one `control` collapse into one undo step, so
    /// a slider drag neither takes fifty undos to reverse nor pushes real history off the stack.
    func applyStyleToSelection(from control: StyleControl? = nil, _ apply: (inout AnnoShape) -> Void) {
        guard !selectedIds.isEmpty else { return }
        performStream(control) {
            for shape in selectedShapes {
                var next = shape
                apply(&next)
                // Text grows from where it is aligned to, whatever made it grow.
                if let before = shape.textProps, let after = next.textProps { shiftToAlignment(&next, before, after) }
                if next != shape { document.update(next) }
            }
        }
    }

    /// Runs a change as an undo step of its own, or as part of the one the same control just made.
    func performStream(_ control: StyleControl?, _ change: () -> Void) {
        let now = ContinuousClock.now
        let continuesStream = styleStream.map {
            $0.control == control && $0.selection == selectedIds
                && $0.documentVersion == document.version && now - $0.time < .milliseconds(700)
        } ?? false
        if !continuesStream { markUndo() }
        change()
        styleStream = control.map {
            StyleStream(control: $0, selection: selectedIds, documentVersion: document.version, time: now)
        }
        if !continuesStream, control == nil { discardEmptyUndoStep() }
        notifyChanged()
    }
}
