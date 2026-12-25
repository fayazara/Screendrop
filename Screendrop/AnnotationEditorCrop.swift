//
//  AnnotationEditorCrop.swift
//  Screendrop
//
//  Cropping a screenshot. The original image is never cut: a crop is the part
//  of it the editor shows and exports, so cropping again opens on the whole
//  picture with the last selection in place, also after the screenshot was
//  saved. Shapes live in the shown part's pixels, and move along when it
//  changes.
//
//  Every change of part starts from the picture exactly where it is on
//  screen and moves to its new fit from there. The crop box itself doesn't
//  fade: it is there from the first frame and gone on the last.
//

import AppKit

extension AnnotationEditorModel {
    /// Auto-scroll starts this close to a viewport edge (points) and reaches
    /// `cropAutoscrollSpeed` points per second at the edge itself.
    private static let cropAutoscrollZone: CGFloat = 36
    private static let cropAutoscrollSpeed: CGFloat = 900

    /// A crop and the shapes on it, to go back to.
    struct CropSnapshot {
        var crop: CGRect?
        var shapes: [AnnoShape]
        var bindings: [ArrowBinding]
    }

    /// The canvas as crop mode found it.
    struct CropEntry {
        let state: AnnoEditor.SavedState
        let snapshot: CropSnapshot
        let preview: NSImage?
        let isPreviewDownscaled: Bool
    }

    var isCropping: Bool { crop != nil }

    /// The part of the original on the canvas: all of it while cropping.
    private var shownPart: CGRect {
        (isCropping ? nil : appliedCrop) ?? CGRect(origin: .zero, size: originalImageSize)
    }

    // MARK: Mode

    func beginCropping() {
        guard imageSize != .zero, !isCropping else { return }

        commitTextEditing()
        cancelSmartRedaction()
        engine.selectedIds.removeAll()

        let entry = CropEntry(
            state: engine.savedState(),
            snapshot: CropSnapshot(crop: appliedCrop, shapes: engine.shapes, bindings: engine.document.bindings),
            preview: previewImage, isPreviewDownscaled: isPreviewDownscaled
        )
        let frame = originalFrame
        if appliedCrop != nil, !show(nil, of: entry.snapshot) { return }
        let session = CropSession(size: originalImageSize, selection: appliedCrop)
        cropEntry = entry
        crop = session
        reveal(from: frame)

        if let baseImageURL {
            Task { [weak session] in
                let edges = await CropEdgeMap.load(baseImageURL)
                session?.edges = edges
            }
        }
    }

    func cancelCrop() {
        guard isCropping, let entry = cropEntry else { return }
        let frame = originalFrame
        if appliedCrop != nil {
            show(appliedCrop, of: nil, preview: entry.preview)
            isPreviewDownscaled = entry.isPreviewDownscaled
        }
        engine.restore(entry.state)
        leaveCrop(from: frame)
    }

    func toggleCropping() {
        isCropping ? cancelCrop() : beginCropping()
    }

    func applyCrop() {
        guard let session = crop, let entry = cropEntry else { return }
        let next = session.rect == session.bounds ? nil : session.rect
        guard next != appliedCrop else { return cancelCrop() }

        let frame = originalFrame
        // Crop mode has the original decoded already, which reading it again would take longer than all the rest.
        let size = next?.size ?? originalImageSize
        let preview = fullPreviewFits(size) ? next.flatMap { session.edges?.image(of: $0) } : nil
        let shapes = CropSnapshot(crop: nil, shapes: engine.shapes, bindings: engine.document.bindings)
        guard show(next, of: shapes, preview: preview.map { NSImage(cgImage: $0, size: size) }) else {
            cancelCrop()
            errorMessage = "Unable to crop the image."
            return
        }
        appliedCrop = next
        cropUndoStack.append(entry.snapshot)
        cropRedoStack.removeAll()
        if preview != nil { isPreviewDownscaled = false }
        errorMessage = nil
        leaveCrop(from: frame)
    }

    private func leaveCrop(from frame: CGRect?) {
        crop = nil
        cropEntry = nil
        reveal(from: frame)
    }

    // MARK: Undo

    /// Undoing a crop starts the shapes' own history afresh, so anything in it
    /// is newer than the undone crop, and redoing that crop would drop it.
    var canRedoCrop: Bool { !cropRedoStack.isEmpty && !engine.canUndo }

    func undoCrop() { step(from: \.cropUndoStack, to: \.cropRedoStack) }
    func redoCrop() { step(from: \.cropRedoStack, to: \.cropUndoStack) }

    private func step(
        from source: ReferenceWritableKeyPath<AnnotationEditorModel, [CropSnapshot]>,
        to destination: ReferenceWritableKeyPath<AnnotationEditorModel, [CropSnapshot]>
    ) {
        guard let target = self[keyPath: source].last else { return }
        let current = CropSnapshot(crop: appliedCrop, shapes: engine.shapes, bindings: engine.document.bindings)
        let frame = originalFrame
        guard show(target.crop, of: target) else {
            errorMessage = "Unable to open the image."
            return
        }
        appliedCrop = target.crop
        self[keyPath: source].removeLast()
        self[keyPath: destination].append(current)
        reveal(from: frame)
    }

    // MARK: Showing a part

    /// Puts a part of the original on the canvas, nil for all of it, with the
    /// shapes of `snapshot`, which lie on its own part. False when the
    /// original can't be read, with nothing changed.
    @discardableResult
    private func show(_ part: CGRect?, of snapshot: CropSnapshot?, preview: NSImage? = nil) -> Bool {
        guard let preview = preview ?? baseImageURL.flatMap({ makePreviewImage(from: $0, crop: part) }) else { return false }
        imageSize = part?.size ?? originalImageSize
        previewImage = preview
        previewCGImage = preview.cgImage(forProposedRect: nil, context: nil, hints: nil)
        engine.viewport = AnnoViewport(imageFrame: engine.viewport.imageFrame, imageSize: imageSize)
        if let snapshot {
            let x = Double((snapshot.crop?.minX ?? 0) - (part?.minX ?? 0))
            let y = Double((snapshot.crop?.minY ?? 0) - (part?.minY ?? 0))
            engine.replaceDocument(
                shapes: snapshot.shapes.map { shape in
                    var shape = shape
                    shape.x += x
                    shape.y += y
                    return shape
                },
                bindings: snapshot.bindings
            )
        }
        return true
    }

    /// Where the whole original is, or would be, in the viewport right now.
    var originalFrame: CGRect? {
        guard let frame = displayedImageFrame, frame.width > 0 else { return nil }
        let part = shownPart
        guard part.width > 0 else { return nil }
        let scale = frame.width / part.width
        return CGRect(
            x: frame.minX - part.minX * scale, y: frame.minY - part.minY * scale,
            width: originalImageSize.width * scale, height: originalImageSize.height * scale
        )
    }

    /// Leaves every pixel where it was with the original at `frame`, for the
    /// canvas to move the new part to its fit from there.
    private func reveal(from frame: CGRect?) {
        let part = shownPart
        revealCanvas(imageAt: frame.map { frame in
            let scale = frame.width / originalImageSize.width
            return CGRect(
                x: frame.minX + part.minX * scale, y: frame.minY + part.minY * scale,
                width: part.width * scale, height: part.height * scale
            )
        })
    }

    // MARK: Dragging

    func beginCropDrag(at pointer: CGPoint) {
        guard let frame = displayedImageFrame else { return }
        crop?.beginDrag(at: pointer, in: frame)
    }

    func updateCropDrag(to pointer: CGPoint) {
        guard let frame = displayedImageFrame else { return }
        crop?.updateDrag(to: pointer, in: frame)
    }

    /// Scrolls the canvas while a drag holds the pointer near a viewport edge,
    /// then re-applies the drag so the selection keeps following the pointer.
    /// An edge the drag began near only scrolls once the pointer moves further
    /// in, so grabbing a handle at the viewport edge doesn't set it sliding.
    func autoscrollCropDrag(elapsed: TimeInterval) {
        guard let crop, let drag = crop.drag, drag.hasTravelled, let layout = canvasViewport.layout else { return }
        let zone = Self.cropAutoscrollZone
        let visible = CGRect(x: 0, y: 0, width: layout.viewportSize.width, height: layout.fitHeight)

        func push(_ depth: CGFloat, startDepth: CGFloat) -> CGFloat {
            let gained = depth - max(startDepth, 0)
            guard depth > 0, gained > 0 else { return 0 }
            let reach = min(gained / zone, 1.5)
            return Self.cropAutoscrollSpeed * reach * reach
        }
        let now = drag.pointer
        let start = drag.startPointer
        let velocity = CGSize(
            width: push(zone - now.x, startDepth: zone - start.x)
                - push(now.x - (visible.maxX - zone), startDepth: start.x - (visible.maxX - zone)),
            height: push(zone - now.y, startDepth: zone - start.y)
                - push(now.y - (visible.maxY - zone), startDepth: start.y - (visible.maxY - zone))
        )
        guard velocity != .zero else { return }

        let before = canvasViewport.frame.origin
        canvasViewport.pan(by: CGSize(width: velocity.width * elapsed, height: velocity.height * elapsed))
        guard canvasViewport.frame.origin != before, let frame = displayedImageFrame else { return }
        crop.updateDrag(in: frame)
    }
}
