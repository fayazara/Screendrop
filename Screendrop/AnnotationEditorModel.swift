//
//  AnnotationEditorModel.swift
//  Screendrop
//

import AppKit
import Observation
import SwiftUI

/// The editor window's model.
///
/// Annotations themselves live in `engine` - the ported drawing-app editor - which owns the
/// document, the selection and the pointer state machine. This type keeps the things that are
/// Screendrop's rather than the engine's: the image being edited, the background recipe, crop, zoom
/// and the inspector's current style.
@MainActor
@Observable
final class AnnotationEditorModel {
    /// The shape engine. Not observable itself, so `revision` stands in for it.
    @ObservationIgnored let engine = AnnoEditor()
    /// Bumped on every engine change. Views read this to pick up edits the engine made.
    private(set) var revision = 0

    /// The display/history image being edited. Used to match the preview item
    /// and to locate the sidecar document.
    var sourceURL: URL?
    /// The untouched image the annotations are rendered on top of. When
    /// re-editing an existing document this is the preserved base image;
    /// otherwise it is the same as `sourceURL`.
    var baseImageURL: URL?
    var previewImage: NSImage?
    /// The preview image's pixels, for the canvas's redaction passes to sample.
    @ObservationIgnored private(set) var previewCGImage: CGImage?
    /// Whether the currently displayed `previewImage` is a downscaled copy of
    /// the source (low-resolution preview preference). Exports are unaffected.
    var isPreviewDownscaled = false
    var imageSize: CGSize = .zero {
        didSet { refreshContentExtent() }
    }
    /// The page area the canvas and the export cover (`AnnoContentExtent`): the screenshot, grown
    /// to take in pasted images.
    private(set) var contentExtent: CGRect = .zero

    var selectedTool: AnnotationTool = .rectangle
    var selectedSwatch: AnnotationSwatch = .red
    var strokeWidth: CGFloat = 4
    var redactionDensity: CGFloat = 0.55
    var backgroundSettings = AnnotationBackgroundSettings()
    var appliedBackgroundPresetID: AnnotationBackgroundPreset.ID?
    /// A fill shown on the canvas while the pointer rests on it in the
    /// background picker. Never saved or exported; picking it writes the
    /// settings.
    var previewBackground: AnnotationBackgroundStyle?
    var errorMessage: String?
    var isSmartRedacting = false
    var smartRedactionMessage: String?

    // MARK: Crop
    /// Whether the modal crop overlay is currently active.
    var isCropping = false
    /// The working crop selection in image pixels (top-left origin), on
    /// whole pixels. Only meaningful while `isCropping` is true.
    var cropPixelRect: CGRect = .zero
    /// The crop drag in progress (AnnotationEditorCrop.swift).
    var cropDrag: CropDrag?
    /// The aspect-ratio constraint applied while cropping.
    var cropAspect: CropAspectRatio = .freeform

    // MARK: Zoom & pan
    /// The rendered camera and active gesture are committed as one value.
    var canvasViewport = AnnotationCanvasViewport()
    /// Bumped when the viewport has been placed where the image already shows
    /// and should now animate to the fit; the canvas runs that animation.
    var canvasRevealID = 0
    /// While cropping, the image is fit with this much breathing room (in
    /// points) on every side so the crop resize handles - which are centered on
    /// the crop edges - never spill outside the interactive canvas bounds.
    static let cropHandleMargin: CGFloat = 26

    // Text style defaults (applied to new text, updated when selecting existing text)
    var textFontFamily: AnnoFontFamily = .pro
    var textFontSize: CGFloat = 48
    var textIsBold = true
    var textIsItalic = false
    var textIsUnderline = false
    var textAlignment: NSTextAlignment = .left

    /// A full snapshot of the editor's image state, captured before a crop so
    /// the operation can be undone/redone.
    private struct CropSnapshot {
        var baseImageURL: URL?
        var imageSize: CGSize
        var shapes: [AnnoShape]
        var bindings: [ArrowBinding]
    }

    private var cropUndoStack: [CropSnapshot] = []
    private var cropRedoStack: [CropSnapshot] = []
    private var ownedCropURLs: Set<URL> = []

    /// Longest-edge cap (in pixels) for the downscaled editing preview.
    private let previewImageMaxPixelSize: CGFloat = 2880
    @ObservationIgnored private var wallpaperCacheLease: BoundedCGImageCache.Lease?
    @ObservationIgnored private var smartRedactionTask: Task<Void, Never>?
    private var smartRedactionGeneration = UUID()

    init() {
        // The macOS arrow is AppKit's, read on the main actor; fetched now so
        // a background export of a shown pointer can draw it.
        AnnoPointerArtwork.prepare()
        engine.onChange = { [weak self] in
            self?.revision &+= 1
            self?.refreshContentExtent()
        }
    }

    // MARK: - Content extent

    /// Held still while a shape is being moved or resized: the canvas refits to the extent, and
    /// refitting under the pointer would move the shape being dragged. It catches up on release.
    private func refreshContentExtent() {
        guard !isTransformingExistingAnnotation else { return }
        let extent = AnnoContentExtent.rect(imageSize: imageSize, shapes: engine.shapes)
        guard extent != contentExtent else { return }
        withAnimation(.canvasMoveIfAllowed) { contentExtent = extent }
    }

    /// Where the screenshot sits inside the content's displayed frame.
    func screenshotFrame(inContentFrame contentFrame: CGRect) -> CGRect {
        AnnoContentExtent.screenshotFrame(in: contentFrame, extent: contentExtent, imageSize: imageSize)
    }

    // MARK: - Engine surface

    var shapes: [AnnoShape] { engine.shapes }
    var bindings: [ArrowBinding] { engine.document.bindings }
    var selectionCount: Int { engine.selectedIds.count }
    var editingTextID: AnnoShapeID? { engine.editingTextId }

    var isTransformingExistingAnnotation: Bool {
        switch engine.interaction {
        case .translating, .resizing, .rotating, .draggingArrowHandle: true
        default: false
        }
    }

    private var selectedShape: AnnoShape? {
        engine.selectedIds.count == 1 ? engine.selectedShapes.first : nil
    }

    var inspectedTool: AnnotationTool? {
        selectedShape?.tool
            ?? engine.selectedShapes.first?.tool
            ?? (selectedTool.createsAnnotation ? selectedTool : nil)
    }

    var isColorStyleAvailable: Bool { isStyleAvailable { $0.supportsColorStyle } }
    var isStrokeStyleAvailable: Bool { isStyleAvailable { $0.supportsStrokeStyle } }
    var isRedactionStyleAvailable: Bool { isStyleAvailable { $0.supportsRedactionDensityStyle } }

    var hasInspectorStyleControls: Bool {
        isTextStyleAvailable || isColorStyleAvailable || isStrokeStyleAvailable || isRedactionStyleAvailable
    }

    private func isStyleAvailable(_ supportsStyle: (AnnotationTool) -> Bool) -> Bool {
        let selected = engine.selectedShapes
        if selected.isEmpty {
            return inspectedTool.map(supportsStyle) ?? false
        }
        return selected.contains { supportsStyle($0.tool) }
    }

    // MARK: - Loading

    func load(url: URL?, dismiss: DismissAction) {
        cancelSmartRedaction()
        guard let url else {
            dismiss()
            return
        }

        wallpaperCacheLease = AnnotationBackgroundRenderer.beginWallpaperUse()
        removeOwnedCropFiles()
        applyAnnotationPreset()
        resetZoom()
        sourceURL = url

        let document: AnnotationDocument?
        do {
            document = try ScreenshotHistoryStore.shared.loadEditDocument(for: url)
            for shape in document?.shapes ?? [] {
                if case let .image(props) = shape.kind, AnnoImageCache.image(for: props) == nil {
                    throw CocoaError(.fileReadCorruptFile)
                }
            }
        } catch {
            // Never let Done or Upload interpret an unreadable project as an intentional clear.
            releaseEditorResources()
            errorMessage = "Unable to open the saved edit. \(error.localizedDescription)"
            return
        }
        let candidateBaseURL = ScreenshotHistoryStore.baseImageURL(for: url)
        let renderSourceURL: URL
        // Background-only and crop-only edits still have a preserved base.
        // Reopening their composite would bake the previous styling into the
        // image and apply it again. Legacy v1 shapes remain raster-only.
        if let document, document.version >= 2,
           FileManager.default.fileExists(atPath: candidateBaseURL.path) {
            renderSourceURL = candidateBaseURL
            backgroundSettings = document.backgroundSettings
            appliedBackgroundPresetID = nil
        } else {
            renderSourceURL = url
            let presetStore = AnnotationBackgroundPresetStore.shared
            let activePreset = presetStore.activePreset
            backgroundSettings = document?.backgroundSettings ?? activePreset?.settings ?? AnnotationBackgroundSettings()
            appliedBackgroundPresetID = document == nil ? activePreset?.id : nil
        }

        baseImageURL = renderSourceURL
        imageSize = ScreenshotImageLoader.imageSize(at: renderSourceURL) ?? .zero
        previewImage = makePreviewImage(from: renderSourceURL)
        previewCGImage = previewImage?.cgImage(forProposedRect: nil, context: nil, hints: nil)

        engine.viewport = AnnoViewport(imageFrame: .zero, imageSize: imageSize)
        engine.replaceDocument(
            shapes: document?.shapes ?? [],
            bindings: document?.bindings ?? []
        )
        engine.tool = selectedTool

        isCropping = false
        cropPixelRect = .zero
        cropDrag = nil
        cropAspect = .freeform
        cropUndoStack = []
        cropRedoStack = []
        RedactionImageProcessor.removeAllCachedPreviewImages()
        errorMessage = nil
        smartRedactionMessage = nil

        if previewImage == nil || imageSize == .zero {
            errorMessage = "Unable to load screenshot."
        }

        markSaved()
    }

    private func makePreviewImage(from url: URL) -> NSImage? {
        if ScreendropPreferences.lowResolutionEditorPreview {
            isPreviewDownscaled = max(imageSize.width, imageSize.height) > previewImageMaxPixelSize
            return ScreenshotImageLoader.downsampledImage(at: url, maxPixelSize: previewImageMaxPixelSize)
        } else {
            isPreviewDownscaled = false
            return ScreenshotImageLoader.fullResolutionImage(at: url)
        }
    }

    func releaseEditorResources() {
        cancelSmartRedaction()
        wallpaperCacheLease = nil
        // A closed SwiftUI scene can outlive its window. Release decoded
        // pixels and edit history now instead of waiting for model deinit.
        savedSnapshot = nil
        sourceURL = nil
        baseImageURL = nil
        previewImage = nil
        previewCGImage = nil
        imageSize = .zero
        isPreviewDownscaled = false
        isCropping = false
        cropUndoStack.removeAll()
        cropRedoStack.removeAll()
        engine.replaceDocument(shapes: [])
        removeOwnedCropFiles()
        RedactionImageProcessor.removeAllCachedPreviewImages()
    }

    /// Renders the composite, writes the `.screendrop` sidecar, and repoints
    /// the editor at the preserved base image so continued edits don't re-bake
    /// annotations onto an already-composited picture. Returns nil when there
    /// is nothing to persist.
    ///
    /// This is the only thing that puts annotations on disk, so every route
    /// out of the editor - Done, Save, Upload, the close prompt - goes
    /// through it.
    private(set) var isCommitting = false

    @discardableResult
    func commitEdits() async throws -> URL? {
        guard !isCommitting else { throw CocoaError(.userCancelled) }
        guard let sourceURL = self.sourceURL else { return nil }
        isCommitting = true
        defer { isCommitting = false }
        var committedSnapshot = currentSnapshot()

        let baseURL = self.baseImageURL ?? sourceURL
        let shapes = self.shapes
        let bindings = self.bindings
        let backgroundSettings = self.backgroundSettings
        let hasContent = !shapes.isEmpty || backgroundSettings.hasRenderableContent || self.isCropped
        let hadDocument = ScreenshotHistoryStore.shared.hasEditDocument(for: sourceURL)

        // Nothing drawn and nothing previously saved: there is no work to lose.
        guard hasContent || hadDocument else {
            self.markSaved()
            return nil
        }

        let resultURL: URL
        if hasContent {
            let annotatedURL = try await AnnotationRenderer.renderToTemporaryFileInBackground(
                sourceURL: baseURL,
                shapes: shapes,
                backgroundSettings: backgroundSettings
            )
            let document = AnnotationDocument(
                shapes: shapes,
                bindings: bindings,
                background: backgroundSettings
            )
            resultURL = try ScreenshotHistoryStore.shared.commitAnnotations(
                displayURL: sourceURL,
                baseURL: baseURL,
                renderedURL: annotatedURL,
                document: document
            )
            self.baseImageURL = ScreenshotHistoryStore.baseImageURL(for: resultURL)
        } else {
            // All annotations were cleared on a previously-edited image:
            // restore the untouched original.
            resultURL = try ScreenshotHistoryStore.shared.removeAnnotations(displayURL: sourceURL)
            self.baseImageURL = resultURL
        }

        committedSnapshot.baseImageURL = self.baseImageURL
        savedSnapshot = committedSnapshot
        return resultURL
    }

    // MARK: - Unsaved changes

    /// Everything a commit would persist. The crop rides along as the base
    /// image URL, since cropping replaces the image the annotations render on
    /// rather than adding anything to the document.
    private struct EditSnapshot: Equatable {
        var baseImageURL: URL?
        var shapes: [AnnoShape]
        var bindings: [ArrowBinding]
        var background: StoredBackground
    }

    private var savedSnapshot: EditSnapshot?

    private func currentSnapshot() -> EditSnapshot {
        EditSnapshot(
            baseImageURL: baseImageURL,
            shapes: shapes,
            bindings: bindings,
            background: StoredBackground(backgroundSettings)
        )
    }

    /// Whether closing now would throw work away. The baseline is taken at the
    /// end of `load` rather than from an empty document, so a background
    /// preset applied automatically on open is not mistaken for a user edit.
    var hasUnsavedChanges: Bool {
        // The engine isn't observable; touching `revision` is what makes this
        // recompute when a shape is drawn, moved, or deleted.
        _ = revision
        guard sourceURL != nil, let savedSnapshot else { return false }
        return currentSnapshot() != savedSnapshot
    }

    /// Re-baselines after a successful commit, and at the end of a load.
    func markSaved() {
        savedSnapshot = currentSnapshot()
    }

    // MARK: - Pointer

    /// Keep the engine's camera in step with where the canvas is drawing the image.
    func updateViewport(imageFrame: CGRect) {
        engine.viewport = AnnoViewport(imageFrame: imageFrame, imageSize: imageSize)
    }

    /// Tells the engine which part of the page an export contains, so moved
    /// and resized shapes stay inside it.
    private func updatePageLimits(boundaryFrame: CGRect) {
        guard !boundaryFrame.isEmpty else {
            engine.pageLimits = nil
            return
        }
        let topLeft = engine.screenToPage(Vec(boundaryFrame.origin))
        let bottomRight = engine.screenToPage(Vec(CGPoint(x: boundaryFrame.maxX, y: boundaryFrame.maxY)))
        engine.pageLimits = Box(topLeft.x, topLeft.y, bottomRight.x - topLeft.x, bottomRight.y - topLeft.y)
    }

    private func pointer(at location: CGPoint) -> PointerInfo {
        let flags = NSEvent.modifierFlags
        let screenPoint = Vec(location)
        return PointerInfo(
            screenPoint: screenPoint,
            pagePoint: engine.screenToPage(screenPoint),
            shift: flags.contains(.shift),
            alt: flags.contains(.option),
            command: flags.contains(.command)
        )
    }

    func beginInteraction(at location: CGPoint, imageFrame: CGRect, boundaryFrame: CGRect) {
        guard !isCropping else { return }
        updateViewport(imageFrame: imageFrame)
        updatePageLimits(boundaryFrame: boundaryFrame)
        // Drawing tools only start on the image (or its canvas), which is all
        // an export contains. A press outside still ends text editing.
        // Selecting is allowed everywhere so edge handles stay reachable.
        if engine.tool != .select, !boundaryFrame.contains(location) {
            engine.stopEditingText()
            selectedTool = engine.tool
            return
        }
        engine.pointerDown(pointer(at: location))
        selectedTool = engine.tool
        syncStyleFromSelection()
    }

    func updateInteraction(to location: CGPoint, imageFrame: CGRect, boundaryFrame: CGRect) {
        guard !isCropping else { return }
        updateViewport(imageFrame: imageFrame)
        engine.pointerMove(pointer(at: drawingLocation(location, in: boundaryFrame)))
        selectedTool = engine.tool
    }

    func endInteraction(at location: CGPoint, imageFrame: CGRect, boundaryFrame: CGRect) {
        guard !isCropping else { return }
        updateViewport(imageFrame: imageFrame)
        engine.pointerUp(pointer(at: drawingLocation(location, in: boundaryFrame)))
        selectedTool = engine.tool
        syncStyleFromSelection()
    }

    /// A shape being drawn stops at the boundary rather than running off
    /// the image. Moving and resizing existing shapes is left free.
    private func drawingLocation(_ location: CGPoint, in boundaryFrame: CGRect) -> CGPoint {
        guard engine.tool != .select, !boundaryFrame.isEmpty else { return location }
        return CGPoint(
            x: min(max(location.x, boundaryFrame.minX), boundaryFrame.maxX),
            y: min(max(location.y, boundaryFrame.minY), boundaryFrame.maxY)
        )
    }

    func hoveredAnnotation(at location: CGPoint, imageFrame: CGRect, boundaryFrame: CGRect) -> AnnoShape? {
        guard boundaryFrame.contains(location) else { return nil }
        updateViewport(imageFrame: imageFrame)
        return engine.hitShape(at: engine.screenToPage(Vec(location)))
    }

    func containsInteractionPoint(_ location: CGPoint, imageFrame: CGRect, boundaryFrame: CGRect) -> Bool {
        boundaryFrame.contains(location)
    }

    /// The resize direction for the pointer: the handle being dragged, or the one under the
    /// pointer while selecting. Expressed as a crop handle, which already maps to the system's
    /// frame-resize cursors, and turned with the shape so a rotated frame shows the right arrows.
    func selectionResizeDirection(at location: CGPoint, imageFrame: CGRect) -> CropHandle? {
        updateViewport(imageFrame: imageFrame)
        let handle: AnnoSelectionHandle
        switch engine.interaction {
        case let .resizing(active, _, _):
            handle = active
        case .idle:
            guard engine.tool == .select, let hovered = engine.handle(at: Vec(location)) else { return nil }
            handle = hovered
        default:
            return nil
        }
        guard let anchor = handle.anchor, let bounds = engine.selectionBounds else { return nil }

        // From the anchor to the handle, in the frame's own axes, then onto the screen.
        let angle = atan2(0.5 - anchor.y, 0.5 - anchor.x) + bounds.transform.rotation
        let octant = Int((angle / (.pi / 4)).rounded()) & 7
        // Screen space is y-down, so a positive angle turns clockwise from the right.
        let directions: [CropHandle] = [.right, .bottomRight, .bottom, .bottomLeft, .left, .topLeft, .top, .topRight]
        return directions[octant]
    }

    // MARK: - Tools and style

    func selectTool(_ tool: AnnotationTool) {
        selectedTool = tool
        engine.tool = tool
        saveAnnotationPreset()
    }

    func setSwatch(_ swatch: AnnotationSwatch) {
        selectedSwatch = swatch
        engine.currentSwatch = swatch
        saveAnnotationPreset()

        engine.applyStyleToSelection { shape in
            switch shape.kind {
            case var .geo(p): p.swatch = swatch; shape.kind = .geo(p)
            case var .draw(p): p.swatch = swatch; shape.kind = .draw(p)
            case var .arrow(p): p.swatch = swatch; shape.kind = .arrow(p)
            case var .text(p): p.swatch = swatch; shape.kind = .text(p)
            case var .numbered(p): p.swatch = swatch; shape.kind = .numbered(p)
            case .redaction, .highlight, .pointer, .image: break
            }
        }
    }

    func setStrokeWidth(_ width: CGFloat) {
        strokeWidth = width
        engine.currentStrokeWidth = Double(width)
        saveAnnotationPreset()

        let pageWidth = engine.pageStrokeWidth(Double(width))
        engine.applyStyleToSelection { shape in
            switch shape.kind {
            case var .geo(p): p.strokeWidth = pageWidth; shape.kind = .geo(p)
            case var .draw(p): p.strokeWidth = pageWidth; shape.kind = .draw(p)
            case var .arrow(p): p.strokeWidth = pageWidth; shape.kind = .arrow(p)
            default: break
            }
        }
    }

    func setRedactionDensity(_ density: CGFloat) {
        redactionDensity = density
        engine.currentRedactionDensity = Double(density)
        saveAnnotationPreset()

        engine.applyStyleToSelection { shape in
            if case var .redaction(p) = shape.kind {
                p.density = Double(density)
                shape.kind = .redaction(p)
            }
        }
    }

    /// Pull the inspector's values from whatever is selected, so selecting a shape shows its style.
    private func syncStyleFromSelection() {
        guard let shape = selectedShape else { return }
        if let swatch = shape.swatch, shape.tool.supportsColorStyle {
            selectedSwatch = swatch
            engine.currentSwatch = swatch
        }
        if shape.tool.supportsStrokeStyle, shape.strokeWidth > 0 {
            strokeWidth = CGFloat(engine.sliderStrokeWidth(shape.strokeWidth))
            engine.currentStrokeWidth = Double(strokeWidth)
        }
        if let props = shape.redactionProps {
            redactionDensity = CGFloat(props.density)
            engine.currentRedactionDensity = props.density
        }
        if let props = shape.textProps {
            textFontFamily = props.fontFamily
            textFontSize = CGFloat(props.fontSize)
            textIsBold = props.isBold
            textIsItalic = props.isItalic
            textIsUnderline = props.isUnderline
            textAlignment = props.align.nsTextAlignment
        }
    }

    // MARK: - Editing commands

    func deleteSelectedAnnotation() {
        engine.deleteSelected()
    }

    /// Pastes the clipboard's image over the screenshot, selected so it can be moved and resized
    /// straight away. Returns false when there is no image, so Command-V falls through.
    @discardableResult
    func pasteImage() -> Bool {
        guard !isCropping, imageSize.width > 0, imageSize.height > 0,
              let payload = AnnotationPastedImage.read(from: .general) else { return false }
        // Page space is the screenshot's pixels, so the paste keeps its own pixel size unless it
        // wouldn't fit comfortably inside the screenshot.
        let fit = min(
            1,
            imageSize.width * 0.8 / payload.pixelSize.width,
            imageSize.height * 0.8 / payload.pixelSize.height
        )
        let props = ImageProps(
            data: payload.data,
            w: Double(payload.pixelSize.width * fit),
            h: Double(payload.pixelSize.height * fit)
        )
        // Metadata alone can be readable even when the pixel stream is truncated.
        guard AnnoImageCache.image(for: props) != nil else {
            errorMessage = "The pasted image could not be decoded."
            return true
        }
        selectedTool = .select
        engine.insertImage(props, centeredAt: Vec(Double(imageSize.width) / 2, Double(imageSize.height) / 2))
        return true
    }

    func selectAllAnnotations() {
        selectedTool = .select
        engine.selectAll()
    }

    func commitTextEditing() {
        engine.stopEditingText()
    }

    func setText(_ text: String, for id: AnnoShapeID) {
        engine.updateEditingText(id, to: text)
    }

    var canUndo: Bool {
        _ = revision
        return !isCropping && (engine.canUndo || !cropUndoStack.isEmpty)
    }

    var canRedo: Bool {
        _ = revision
        return !isCropping && (engine.canRedo || !cropRedoStack.isEmpty)
    }

    func undo() {
        guard !isCropping else { return }
        if engine.canUndo {
            engine.undo()
            return
        }
        undoCrop()
    }

    func redo() {
        guard !isCropping else { return }
        if engine.canRedo {
            engine.redo()
            return
        }
        redoCrop()
    }

    // MARK: - Smart redaction

    func smartRedact(using tool: AnnotationTool) {
        guard tool.isRedactionTool,
              !isSmartRedacting,
              let recognitionURL = baseImageURL ?? sourceURL else {
            return
        }

        let loadedSourceURL = sourceURL
        isSmartRedacting = true
        smartRedactionMessage = nil

        let generation = UUID()
        smartRedactionGeneration = generation
        smartRedactionTask = Task { @MainActor [weak self] in
            let regions = await SmartRedactionRecognizer.sensitiveRegions(at: recognitionURL)

            guard !Task.isCancelled, let self, self.smartRedactionGeneration == generation else { return }
            self.smartRedactionTask = nil
            self.isSmartRedacting = false
            guard self.sourceURL == loadedSourceURL,
                  self.baseImageURL == recognitionURL || self.sourceURL == recognitionURL else { return }

            self.applySmartRedactionRegions(regions, tool: tool)
        }
    }

    private func cancelSmartRedaction() {
        smartRedactionGeneration = UUID()
        smartRedactionTask?.cancel()
        smartRedactionTask = nil
        isSmartRedacting = false
    }

    private func applySmartRedactionRegions(_ regions: [SmartRedactionRegion], tool: AnnotationTool) {
        // Recognition reports normalized rects; page space is image pixels.
        let renderable = regions.compactMap { region -> AnnoShape? in
            let rect = CGRect(
                x: region.bounds.minX * imageSize.width,
                y: region.bounds.minY * imageSize.height,
                width: region.bounds.width * imageSize.width,
                height: region.bounds.height * imageSize.height
            )
            guard rect.width >= 2, rect.height >= 2 else { return nil }
            var props = RedactionProps()
            props.kind = tool == .blur ? .blur : .pixelate
            props.density = Double(redactionDensity)
            props.w = Double(rect.width)
            props.h = Double(rect.height)
            return AnnoShape(x: Double(rect.minX), y: Double(rect.minY), kind: .redaction(props))
        }

        guard !renderable.isEmpty else {
            smartRedactionMessage = "No sensitive text found."
            return
        }

        engine.markUndo()
        for shape in renderable { engine.document.add(shape) }
        engine.selectedIds = Set(renderable.map(\.id))
        selectedTool = tool
        engine.tool = tool
        engine.notifyChanged()
        smartRedactionMessage = "Added \(renderable.count) redaction\(renderable.count == 1 ? "" : "s")."
    }

    // MARK: - Bounds

    func annotationBounds(for imageFrame: CGRect, boundaryFrame: CGRect) -> CGRect {
        guard imageFrame.width > 0, imageFrame.height > 0 else {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        return CGRect(
            x: (boundaryFrame.minX - imageFrame.minX) / imageFrame.width,
            y: (boundaryFrame.minY - imageFrame.minY) / imageFrame.height,
            width: boundaryFrame.width / imageFrame.width,
            height: boundaryFrame.height / imageFrame.height
        )
    }

    // MARK: - Presets

    /// The tool chosen in Settings, Select unless changed, or the last one
    /// picked when the setting asks for that.
    private static func startingTool(lastUsed: AnnotationTool) -> AnnotationTool {
        let choice = UserDefaults.standard.string(forKey: ScreendropPreferences.annotationStartingToolKey)
            ?? AnnotationTool.select.rawValue
        if choice == ScreendropPreferences.startingToolLastUsed { return lastUsed }
        return AnnotationTool(rawValue: choice) ?? .select
    }

    private func applyAnnotationPreset() {
        let preset = AnnotationPresetStore.load()
        selectedTool = Self.startingTool(lastUsed: preset.selectedTool)
        selectedSwatch = preset.swatch
        strokeWidth = CGFloat(preset.strokeWidth)
        redactionDensity = CGFloat(preset.redactionDensity)
        textFontFamily = AnnoFontFamily(rawValue: preset.textFontName) ?? .pro
        textFontSize = CGFloat(preset.textFontSize)
        textIsBold = preset.textIsBold
        textIsItalic = preset.textIsItalic
        textIsUnderline = preset.textIsUnderline
        textAlignment = preset.textAlignment

        engine.tool = selectedTool
        engine.currentSwatch = selectedSwatch
        engine.currentStrokeWidth = Double(strokeWidth)
        engine.currentRedactionDensity = Double(redactionDensity)
        engine.currentFontFamily = textFontFamily
        engine.currentTextFontSize = Double(textFontSize)
        engine.currentTextIsBold = textIsBold
        engine.currentTextIsItalic = textIsItalic
        engine.currentTextIsUnderline = textIsUnderline
        engine.currentTextAlign = TextAlign(textAlignment)
    }

    func saveAnnotationPreset() {
        let customSwatch = AnnotationSwatch.allCases.contains(selectedSwatch) ? nil : CodableSwatch(swatch: selectedSwatch)
        let preset = AnnotationStylePreset(
            selectedToolRawValue: selectedTool.rawValue,
            swatchID: selectedSwatch.id,
            customSwatch: customSwatch,
            strokeWidth: Double(strokeWidth),
            redactionDensity: Double(redactionDensity),
            textFontName: textFontFamily.rawValue,
            textFontSize: Double(textFontSize),
            textIsBold: textIsBold,
            textIsItalic: textIsItalic,
            textIsUnderline: textIsUnderline,
            textAlignmentRawValue: textAlignment.rawValue
        )
        AnnotationPresetStore.save(preset)
    }

    /// Applies the complete reusable background recipe to this editor.
    func applyBackgroundPreset(_ preset: AnnotationBackgroundPreset) {
        backgroundSettings = preset.settings
        appliedBackgroundPresetID = preset.id
    }
}

// MARK: - Crop

extension AnnotationEditorModel {
    /// Whether the image has been cropped in this editing session (and can be undone).
    var isCropped: Bool { !cropUndoStack.isEmpty }

    /// Bake the crop into a new full-resolution base image, move the shapes with it, and exit crop
    /// mode. Page space is image pixels, so a crop is a translation plus a scale on every shape.
    func applyCrop() {
        guard isCropping else { return }

        let crop = imageSize.width > 0 && imageSize.height > 0
            ? CGRect(
                x: cropPixelRect.minX / imageSize.width,
                y: cropPixelRect.minY / imageSize.height,
                width: cropPixelRect.width / imageSize.width,
                height: cropPixelRect.height / imageSize.height
            ).intersection(CropGeometry.unit)
            : .zero
        // Leaving starts from what is on screen: the whole image, or after a
        // crop, the box it was cut from.
        let shownImageFrame = displayedImageFrame
        var revealFrom = shownImageFrame
        defer {
            isCropping = false
            cropDrag = nil
            // The fading box settles on the whole (new) image.
            cropPixelRect = cropBounds
            cropAspect = .freeform
            revealCanvasLeavingCrop(imageAt: revealFrom)
        }

        guard !crop.isEmpty, crop != CropGeometry.unit else { return }

        guard let baseURL = baseImageURL,
              let result = AnnotationImageCropper.crop(url: baseURL, normalizedRect: crop) else {
            errorMessage = "Unable to crop the image."
            return
        }

        guard let snapshot = currentCropSnapshot() else {
            try? FileManager.default.removeItem(at: result.url)
            errorMessage = "Unable to preserve the image for crop undo."
            return
        }

        let oldImageSize = imageSize
        let usedCrop = result.normalizedRect
        let newImageSize = result.pixelSize

        let offsetX = Double(usedCrop.minX * oldImageSize.width)
        let offsetY = Double(usedCrop.minY * oldImageSize.height)
        let scaleX = usedCrop.width > 0 ? Double(newImageSize.width) / Double(usedCrop.width * oldImageSize.width) : 1
        let scaleY = usedCrop.height > 0 ? Double(newImageSize.height) / Double(usedCrop.height * oldImageSize.height) : 1
        let uniform = (scaleX + scaleY) / 2

        let moved = engine.shapes.map { shape -> AnnoShape in
            var shape = shape
            shape.x = (shape.x - offsetX) * scaleX
            shape.y = (shape.y - offsetY) * scaleY
            scaleShapeContents(&shape, sx: scaleX, sy: scaleY, uniform: uniform)
            return shape
        }

        baseImageURL = result.url
        ownedCropURLs.insert(result.url)
        imageSize = newImageSize
        previewImage = makePreviewImage(from: result.url)
        previewCGImage = previewImage?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        engine.viewport = AnnoViewport(imageFrame: engine.viewport.imageFrame, imageSize: imageSize)
        engine.replaceDocument(shapes: moved, bindings: engine.document.bindings)

        cropUndoStack.append(snapshot)
        cropRedoStack.removeAll()

        revealFrom = shownImageFrame.map { frame in
            CGRect(x: frame.minX + usedCrop.minX * frame.width,
                   y: frame.minY + usedCrop.minY * frame.height,
                   width: usedCrop.width * frame.width,
                   height: usedCrop.height * frame.height)
        }
        errorMessage = nil
    }

    /// Scale a shape's own dimensions, so a crop that changes the image's resolution keeps
    /// annotations the same size relative to the picture.
    private func scaleShapeContents(_ shape: inout AnnoShape, sx: Double, sy: Double, uniform: Double) {
        switch shape.kind {
        case var .geo(p):
            p.w *= sx; p.h *= sy
            p.strokeWidth *= uniform
            p.cornerRadius *= uniform
            shape.kind = .geo(p)
        case var .redaction(p):
            p.w *= sx; p.h *= sy
            shape.kind = .redaction(p)
        case var .highlight(p):
            p.w *= sx; p.h *= sy
            shape.kind = .highlight(p)
        case var .numbered(p):
            p.diameter *= uniform
            shape.kind = .numbered(p)
        case var .pointer(p):
            p.scale *= uniform
            shape.kind = .pointer(p)
        case var .image(p):
            p.w *= sx; p.h *= sy
            shape.kind = .image(p)
        case var .draw(p):
            p.points = p.points.map { Vec($0.x * sx, $0.y * sy, $0.z) }
            p.strokeWidth *= uniform
            shape.kind = .draw(p)
        case var .arrow(p):
            p.start = Vec(p.start.x * sx, p.start.y * sy)
            p.end = Vec(p.end.x * sx, p.end.y * sy)
            p.bend *= uniform
            p.strokeWidth *= uniform
            shape.kind = .arrow(p)
        case var .text(p):
            p.fontSize *= uniform
            p.w *= sx
            shape.kind = .text(p)
        }
    }

    private func undoCrop() {
        guard let previous = cropUndoStack.last else { return }
        guard let current = currentCropSnapshot() else {
            errorMessage = "Unable to preserve the image for crop redo."
            return
        }
        cropUndoStack.removeLast()
        cropRedoStack.append(current)
        restore(previous)
    }

    private func redoCrop() {
        guard let next = cropRedoStack.last else { return }
        guard let current = currentCropSnapshot() else {
            errorMessage = "Unable to preserve the image for crop undo."
            return
        }
        cropRedoStack.removeLast()
        cropUndoStack.append(current)
        restore(next)
    }

    private func currentCropSnapshot() -> CropSnapshot? {
        let stableBaseURL: URL?
        if let baseImageURL {
            guard let snapshotURL = stableCropSnapshotURL(for: baseImageURL) else { return nil }
            stableBaseURL = snapshotURL
        } else {
            stableBaseURL = nil
        }

        return CropSnapshot(
            baseImageURL: stableBaseURL,
            imageSize: imageSize,
            shapes: engine.shapes,
            bindings: engine.document.bindings
        )
    }

    /// Crop history must never point at a History display URL, because annotation commits can
    /// replace that file while this editor stays open.
    private func stableCropSnapshotURL(for url: URL) -> URL? {
        if ownedCropURLs.contains(url) { return url }

        let fileExtension = url.pathExtension.isEmpty ? "png" : url.pathExtension
        let destinationURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("Screendrop_CropSnapshot_\(UUID().uuidString.prefix(8))")
            .appendingPathExtension(fileExtension)

        do {
            try FileManager.default.copyItem(at: url, to: destinationURL)
            ownedCropURLs.insert(destinationURL)
            return destinationURL
        } catch {
            try? FileManager.default.removeItem(at: destinationURL)
            return nil
        }
    }

    private func restore(_ snapshot: CropSnapshot) {
        baseImageURL = snapshot.baseImageURL
        imageSize = snapshot.imageSize
        previewImage = snapshot.baseImageURL.flatMap(makePreviewImage(from:))
        previewCGImage = previewImage?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        engine.viewport = AnnoViewport(imageFrame: engine.viewport.imageFrame, imageSize: imageSize)
        engine.replaceDocument(shapes: snapshot.shapes, bindings: snapshot.bindings)
        resetZoom()
    }

    private func removeOwnedCropFiles() {
        for url in ownedCropURLs {
            try? FileManager.default.removeItem(at: url)
        }
        ownedCropURLs.removeAll()
    }

}

// MARK: - Background preview

extension AnnotationEditorModel {
    /// Shows or clears a hovered fill. Leaving one fill can arrive after
    /// entering the next, so only the fill being left is cleared.
    func previewBackground(_ background: AnnotationBackgroundStyle, isHovering: Bool) {
        if isHovering {
            previewBackground = background
        } else if previewBackground == background {
            previewBackground = nil
        }
    }

    /// The fill the canvas draws. A preview only swaps one fill for another:
    /// adding or removing the background would resize the canvas under the
    /// pointer, so those wait for the click.
    var displayedBackgroundStyle: AnnotationBackgroundStyle {
        guard let previewBackground, previewBackground != .none,
              backgroundSettings.style != .none
        else { return backgroundSettings.style }
        return previewBackground
    }
}
