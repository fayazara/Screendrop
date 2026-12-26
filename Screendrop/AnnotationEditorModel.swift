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
    /// otherwise it is the same as `sourceURL`. Never cropped: `appliedCrop`
    /// is the part of it the editor shows.
    var baseImageURL: URL?
    var previewImage: NSImage?
    /// The preview image's pixels, for the canvas's redaction passes to sample.
    @ObservationIgnored var previewCGImage: CGImage?
    /// Whether the currently displayed `previewImage` is a downscaled copy of
    /// the source (low-resolution preview preference). Exports are unaffected.
    var isPreviewDownscaled = false
    /// The size of what is on the canvas: the original's, or a crop's.
    var imageSize: CGSize = .zero {
        didSet { refreshContentExtent() }
    }
    private(set) var contentExtent: CGRect = .zero

    private func refreshContentExtent() {
        guard engine.interaction.isIdle else { return }
        let next = AnnoContentExtent.rect(imageSize: imageSize, shapes: engine.shapes)
        guard next != contentExtent else { return }
        contentExtent = next
    }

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

    // MARK: Crop (AnnotationEditorCrop.swift)
    /// The selection being made, while cropping.
    var crop: CropSession?
    /// The part of the original that is shown and exported, in its pixels.
    /// Nil for all of it.
    var appliedCrop: CGRect?
    /// The size of the original, whichever part of it is shown.
    var originalImageSize: CGSize = .zero
    @ObservationIgnored var cropEntry: CropEntry?
    var cropUndoStack: [CropSnapshot] = []
    var cropRedoStack: [CropSnapshot] = []

    // MARK: Zoom & pan
    /// The rendered camera and active gesture are committed as one value.
    var canvasViewport = AnnotationCanvasViewport()
    /// Bumped when the viewport has been placed where the image already shows
    /// and should now animate to the fit; the canvas runs that animation.
    var canvasRevealID = 0
    /// Cropping lays a tilted screenshot flat. Changes with the canvas's move
    /// into and out of crop mode, so the two are one motion.
    var isCanvasFlat = false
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

    /// Longest-edge cap (in pixels) for the downscaled editing preview.
    private let previewImageMaxPixelSize: CGFloat = 2880
    @ObservationIgnored private var wallpaperCacheLease: BoundedCGImageCache.Lease?
    @ObservationIgnored private var smartRedactionTask: Task<Void, Never>?
    private var smartRedactionGeneration = UUID()
    /// The selection the inspector's values were last taken from.
    @ObservationIgnored private var syncedSelection: Set<AnnoShapeID> = []

    /// Every model with a screenshot loaded, so quitting can ask about edits
    /// that aren't saved. macOS doesn't ask a window before the app quits.
    private static let loadedModels = NSHashTable<AnnotationEditorModel>.weakObjects()

    static var modelsWithUnsavedChanges: [AnnotationEditorModel] {
        loadedModels.allObjects.filter(\.hasUnsavedChanges)
    }

    init() {
        // The macOS arrow is AppKit's, read on the main actor; fetched now so
        // a background export of a shown pointer can draw it.
        AnnoPointerArtwork.prepare()
        engine.onChange = { [weak self] in
            guard let self else { return }
            revision &+= 1
            refreshContentExtent()
            if selectedTool != engine.tool { selectedTool = engine.tool }
            if engine.selectedIds != syncedSelection { syncStyleFromSelection() }
        }
        engine.onTextStyleKey = { [weak self] key in
            guard let self else { return }
            switch key {
            case .bold: selectedTextIsBold.toggle()
            case .italic: selectedTextIsItalic.toggle()
            case .underline: selectedTextIsUnderline.toggle()
            }
        }
    }

    // MARK: - Engine surface

    var shapes: [AnnoShape] { engine.shapes }
    var bindings: [ArrowBinding] { engine.document.bindings }
    var selectionCount: Int { engine.selectedIds.count }
    var editingTextID: AnnoShapeID? { engine.editingTextId }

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

        Self.loadedModels.add(self)
        wallpaperCacheLease = AnnotationBackgroundRenderer.beginWallpaperUse()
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
        originalImageSize = ScreenshotImageLoader.imageSize(at: renderSourceURL) ?? .zero
        appliedCrop = renderSourceURL == candidateBaseURL
            ? document?.crop.flatMap { Self.usableCrop($0, of: originalImageSize) } : nil
        imageSize = appliedCrop?.size ?? originalImageSize
        previewImage = makePreviewImage(from: renderSourceURL, crop: appliedCrop)
        previewCGImage = previewImage?.cgImage(forProposedRect: nil, context: nil, hints: nil)

        engine.viewport = AnnoViewport(imageFrame: .zero, imageSize: imageSize)
        engine.replaceDocument(
            shapes: document?.shapes ?? [],
            bindings: document?.bindings ?? []
        )
        engine.tool = selectedTool

        crop = nil
        cropEntry = nil
        isCanvasFlat = false
        cropUndoStack = []
        cropRedoStack = []
        errorMessage = nil
        smartRedactionMessage = nil

        if previewImage == nil || imageSize == .zero {
            errorMessage = "Unable to load screenshot."
        }

        markSaved()
    }

    /// A saved crop on whole pixels, or nil when it isn't a part of the image.
    private static func usableCrop(_ crop: CGRect, of size: CGSize) -> CGRect? {
        let bounds = CGRect(origin: .zero, size: size)
        guard [crop.minX, crop.minY, crop.width, crop.height].allSatisfy(\.isFinite),
              case let visible = crop.standardized.intersection(bounds),
              visible.width >= 1, visible.height >= 1 else { return nil }
        let snapped = CropGeometry.snapped(visible, in: bounds)
        return snapped == bounds ? nil : snapped
    }

    /// Whether a picture of this size is edited at its full resolution.
    func fullPreviewFits(_ size: CGSize) -> Bool {
        !ScreendropPreferences.lowResolutionEditorPreview || max(size.width, size.height) <= previewImageMaxPixelSize
    }

    func makePreviewImage(from url: URL, crop: CGRect?) -> NSImage? {
        let maxPixelSize = fullPreviewFits(crop?.size ?? originalImageSize) ? nil : previewImageMaxPixelSize
        let image: NSImage? = if let crop {
            ScreenshotImageLoader.croppedImage(at: url, to: crop, maxPixelSize: maxPixelSize)
        } else if let maxPixelSize {
            ScreenshotImageLoader.downsampledImage(at: url, maxPixelSize: maxPixelSize)
        } else {
            ScreenshotImageLoader.fullResolutionImage(at: url)
        }
        if image != nil { isPreviewDownscaled = maxPixelSize != nil }
        return image
    }

    func releaseEditorResources() {
        cancelSmartRedaction()
        wallpaperCacheLease = nil
        Self.loadedModels.remove(self)
        // A closed SwiftUI scene can outlive its window. Release decoded
        // pixels and edit history now instead of waiting for model deinit.
        savedSnapshot = nil
        sourceURL = nil
        baseImageURL = nil
        previewImage = nil
        previewCGImage = nil
        imageSize = .zero
        isPreviewDownscaled = false
        crop = nil
        cropEntry = nil
        appliedCrop = nil
        originalImageSize = .zero
        cropUndoStack.removeAll()
        cropRedoStack.removeAll()
        engine.replaceDocument(shapes: [])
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
        // Saving on the way out leaves a crop that wasn't applied behind.
        cancelCrop()
        let committedSnapshot = currentSnapshot()

        let baseURL = self.baseImageURL ?? sourceURL
        let shapes = self.shapes
        let bindings = self.bindings
        let backgroundSettings = self.backgroundSettings
        let crop = self.appliedCrop
        let hasContent = !shapes.isEmpty || backgroundSettings.hasRenderableContent || crop != nil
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
                sourceCrop: crop,
                shapes: shapes,
                bindings: bindings,
                backgroundSettings: backgroundSettings
            )
            defer { try? FileManager.default.removeItem(at: annotatedURL) }
            let document = AnnotationDocument(
                shapes: shapes,
                bindings: bindings,
                background: backgroundSettings,
                crop: crop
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

        savedSnapshot = committedSnapshot
        return resultURL
    }

    // MARK: - Unsaved changes

    /// Everything a commit would persist.
    private struct EditSnapshot: Equatable {
        var crop: CGRect?
        var shapes: [AnnoShape]
        var bindings: [ArrowBinding]
        var background: StoredBackground
    }

    private var savedSnapshot: EditSnapshot?

    private func currentSnapshot() -> EditSnapshot {
        // While cropping, the shapes lie on the whole original instead.
        EditSnapshot(
            crop: appliedCrop,
            shapes: cropEntry?.snapshot.shapes ?? shapes,
            bindings: cropEntry?.snapshot.bindings ?? bindings,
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
        engine.applyStyleToSelection(from: .strokeWidth) { shape in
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

        engine.applyStyleToSelection(from: .redactionDensity) { shape in
            if case var .redaction(p) = shape.kind {
                p.density = Double(density)
                shape.kind = .redaction(p)
            }
        }
    }

    /// Pull the inspector's values from whatever is selected, so selecting a shape shows its style.
    func syncStyleFromSelection() {
        syncedSelection = engine.selectedIds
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
            engine.currentFontFamily = props.fontFamily
            engine.currentTextFontSize = props.fontSize
            engine.currentTextIsBold = props.isBold
            engine.currentTextIsItalic = props.isItalic
            engine.currentTextIsUnderline = props.isUnderline
            engine.currentTextAlign = props.align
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
        guard engine.interaction.isIdle, !isCropping, imageSize.width > 0, imageSize.height > 0 else { return false }
        let payload: AnnotationPastedImage.Payload
        do {
            guard let image = try AnnotationPastedImage.read(from: .general) else { return false }
            payload = image
        } catch {
            errorMessage = error.localizedDescription
            return true
        }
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
        engine.selectAll()
    }

    /// Runs an editing key. False when it had nothing to act on, for the key to go on.
    func perform(_ command: AnnotationEditCommand) -> Bool {
        guard !isCropping else { return false }
        let hasSelection = !engine.selectedIds.isEmpty
        switch command {
        case let .nudge(step):
            guard hasSelection else { return false }
            engine.nudgeSelected(dx: step.width, dy: step.height)
        case .escape:
            return engine.escape()
        case .editText:
            return engine.editSelectedText()
        case .duplicate:
            engine.duplicateSelected()
        case .copy:
            guard hasSelection else { return false }
            engine.copySelected()
        case .cut:
            guard hasSelection else { return false }
            engine.cutSelected()
        case .paste:
            guard engine.interaction.isIdle else { return false }
            guard AnnoEditor.canPaste() else { return pasteImage() }
            engine.paste()
        case let .order(change):
            engine.reorderSelected(change)
        }
        return true
    }

    func commitTextEditing() {
        engine.stopEditingText()
    }

    var canUndo: Bool {
        _ = revision
        return !isCropping && (engine.canUndo || !cropUndoStack.isEmpty)
    }

    var canRedo: Bool {
        _ = revision
        return !isCropping && (engine.canRedo || canRedoCrop)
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
        if canRedoCrop { redoCrop() }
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

    func cancelSmartRedaction() {
        smartRedactionGeneration = UUID()
        smartRedactionTask?.cancel()
        smartRedactionTask = nil
        isSmartRedacting = false
    }

    private func applySmartRedactionRegions(_ regions: [SmartRedactionRegion], tool: AnnotationTool) {
        // Recognition reads the whole original and reports normalized rects;
        // page space is the shown part's pixels.
        let shown = appliedCrop ?? CGRect(origin: .zero, size: originalImageSize)
        let renderable = regions.compactMap { region -> AnnoShape? in
            let rect = CGRect(
                x: region.bounds.minX * originalImageSize.width,
                y: region.bounds.minY * originalImageSize.height,
                width: region.bounds.width * originalImageSize.width,
                height: region.bounds.height * originalImageSize.height
            )
            .intersection(shown)
            .offsetBy(dx: -shown.minX, dy: -shown.minY)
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
