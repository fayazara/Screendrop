//
//  AnnotationCanvas.swift
//  Screendrop
//

import AppKit
import SwiftUI

struct AnnotationCanvas: View {
    @Bindable var model: AnnotationEditorModel
    let image: NSImage
    /// Height kept clear for the tools under the picture.
    var bottomReserve: CGFloat = AnnotationToolDock.canvasReserve
    /// Padding and corners can be dragged on the screenshot.
    var showsFrameHandles = false
    let onEditorInteraction: () -> Void

    @Environment(\.displayScale) private var displayScale
    /// The pointer is over the canvas with no button down.
    @State private var isPointerIdle = false
    @State private var clippedBlur = AnnotationProgressiveBlurPreview()
    @State private var liveScene = AnnotationLiveScene()

    var body: some View {
        GeometryReader { proxy in
            let backgroundLayout = AnnotationBackgroundLayout.make(
                contentSize: model.imageSize,
                settings: model.backgroundSettings
            )
            let viewport = configuredViewport(in: proxy.size)
            let canvasFrame = viewport.frame
            let displayLayout = backgroundLayout.scaled(to: canvasFrame)
            let imageFrame = displayLayout.imageFrame
            let boundaryFrame = model.backgroundSettings.usesCanvasLayout ? displayLayout.canvasFrame : imageFrame
            let allowedBounds = model.annotationBounds(for: imageFrame, boundaryFrame: boundaryFrame)
            let screenshotGeometry = AnnotationScreenshotFrameGeometry(
                imageRect: imageFrame,
                cardRect: displayLayout.cardFrame,
                settings: model.backgroundSettings
            )
            let clipCorners = swiftUICornerRadii(screenshotGeometry.imageCornerRadii)
            let effectiveCamera = model.isCanvasFlat || model.editingTextID != nil
                ? AnnotationCameraSettings()
                : model.backgroundSettings.camera
            let projection = AnnotationCameraGeometry.projection(
                sourceRect: CGRect(origin: .zero, size: proxy.size),
                imageRect: imageFrame,
                canvasSize: displayLayout.canvasFrame.size,
                settings: effectiveCamera
            )
            let previewPixelWidth = previewContentPixelWidth(
                imageFrame: imageFrame,
                canvasFrame: displayLayout.canvasFrame,
                viewportSize: proxy.size,
                projection: projection
            )
            let blurPreviewKey = AnnotationProgressiveBlurPreviewKey(
                image: image,
                settings: model.backgroundSettings.progressiveBlur,
                contentPixelWidth: previewPixelWidth
            )
            let usesSceneBlur = model.backgroundSettings.progressiveBlur.isActive
                && model.backgroundSettings.progressiveBlur.edgeMode == .bleed
                && !model.isCropping
                && model.editingTextID == nil
            let displayedImage = model.backgroundSettings.progressiveBlur.isActive
                && model.backgroundSettings.progressiveBlur.edgeMode == .clipped
                && !model.isCropping
                ? clippedBlur.image(for: image) ?? image
                : image
            let liveSceneRequest = usesSceneBlur ? liveSceneRequest(contentPixelWidth: previewPixelWidth) : nil

            ZStack(alignment: .topLeading) {
                sceneStage(
                    viewportSize: proxy.size,
                    canvasFrame: displayLayout.canvasFrame,
                    backgroundStyle: model.displayedBackgroundStyle,
                    showsBackground: model.backgroundSettings.isEnabled,
                    screenshotGeometry: screenshotGeometry,
                    allowedBounds: allowedBounds,
                    clipCorners: clipCorners,
                    displayedImage: displayedImage,
                    projection: projection,
                    clipsForegroundToCanvas: effectiveCamera.hasEffect || usesSceneBlur,
                    usesSceneBlur: usesSceneBlur
                )

                if model.backgroundSettings.watermark.isVisible {
                    AnnotationWatermarkOverlay(
                        settings: model.backgroundSettings.watermark,
                        fontScale: displayLayout.scale
                    )
                    .frame(width: boundaryFrame.width, height: boundaryFrame.height)
                    .position(x: boundaryFrame.midX, y: boundaryFrame.midY)
                    .allowsHitTesting(false)
                }

                canvasInput(
                    viewport: viewport,
                    imageFrame: imageFrame,
                    boundaryFrame: boundaryFrame,
                    projection: effectiveCamera.hasEffect ? projection : nil,
                    visibleCanvasFrame: displayLayout.canvasFrame
                )
                .frame(width: proxy.size.width, height: proxy.size.height)

                // Not on a tilted screenshot, whose edges aren't where the
                // layout has them.
                if showsFrameHandles, model.backgroundSettings.isEnabled, !effectiveCamera.hasEffect,
                   !model.isCropping, model.selectedTool == .select, model.selectionCount == 0 {
                    AnnotationFrameHandles(
                        model: model,
                        viewport: viewport,
                        geometry: screenshotGeometry,
                        isPointerOverCanvas: isPointerIdle,
                        onEditorInteraction: onEditorInteraction
                    )
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            // Image, background, AppKit annotations, crop and watermark share
            // this viewport. Fit padding belongs to the camera, not the view.
            .clipped()
            .coordinateSpace(.named(AnnotationCanvasCoordinateSpace.name))
            // The window's own animations around a crop, such as its panel
            // leaving, must not take hold of a picture placed to stay still.
            .transaction(value: model.canvasRevealID) { $0.animation = nil }
            .onChange(of: viewport.layout, initial: true) { _, layout in
                if let layout { model.canvasViewport.configure(layout) }
            }
            // The model has placed the image where it already shows; this
            // update rendered that, so the fit animates from it. It starts
            // once that is on screen: an animation is timed from the event
            // behind it, and would skip ahead by however long the crop took.
            .onChange(of: model.canvasRevealID) { _, revealID in
                Task {
                    guard model.canvasRevealID == revealID else { return }
                    withAnimation(.canvasMoveIfAllowed) {
                        model.fitCanvas()
                        model.isCanvasFlat = model.isCropping
                    }
                }
            }
            // Auto-scroll for a crop drag held near the viewport's edge.
            .task(id: model.crop?.isDragging) {
                guard model.crop?.isDragging == true else { return }
                let clock = ContinuousClock()
                var last = clock.now
                while !Task.isCancelled, model.crop?.isDragging == true {
                    try? await Task.sleep(for: .milliseconds(16))
                    let now = clock.now
                    let elapsed = (now - last) / .seconds(1)
                    last = now
                    model.autoscrollCropDrag(elapsed: min(elapsed, 0.05))
                }
            }
            .onDisappear {
                model.endCanvasPinch()
                clippedBlur.stop()
                liveScene.stop()
                Task { await AnnotationProgressiveBlurPreviewWorker.shared.releaseResources() }
            }
            .onChange(of: blurPreviewKey, initial: true) {
                clippedBlur.update(
                    source: image,
                    pixels: model.previewCGImage,
                    settings: model.backgroundSettings.progressiveBlur,
                    contentPixelWidth: previewPixelWidth
                )
            }
            .onChange(of: liveSceneRequest, initial: true) { _, request in
                liveScene.update(request)
            }
        }
    }

    private func configuredViewport(in size: CGSize) -> AnnotationCanvasViewport {
        var viewport = model.canvasViewport
        let cropMargin = model.isCropping ? AnnotationEditorModel.cropHandleMargin : 0
        viewport.configure(.init(
            canvasSize: model.canvasPixelSize,
            viewportSize: size,
            displayScale: displayScale,
            fitInsets: CGSize(width: 34 + cropMargin, height: 28 + cropMargin),
            bottomReserve: bottomReserve,
            overscroll: cropMargin
        ))
        return viewport
    }

    private func sceneStage(
        viewportSize: CGSize,
        canvasFrame: CGRect,
        backgroundStyle: AnnotationBackgroundStyle,
        showsBackground: Bool,
        screenshotGeometry: AnnotationScreenshotFrameGeometry,
        allowedBounds: CGRect,
        clipCorners: RectangleCornerRadii,
        displayedImage: NSImage,
        projection: AnnotationCameraProjection,
        clipsForegroundToCanvas: Bool,
        usesSceneBlur: Bool
    ) -> some View {
        // The sharp scene stands in until the first blurred frame is ready.
        let showsLiveScene = usesSceneBlur && liveScene.isShowing

        return ZStack(alignment: .topLeading) {
            // Keeps its place in the tree whether or not the scene is
            // blurred, so turning the blur on doesn't rebuild the canvas.
            sceneContent(
                viewportSize: viewportSize,
                canvasFrame: canvasFrame,
                backgroundStyle: backgroundStyle,
                showsBackground: showsBackground,
                screenshotGeometry: screenshotGeometry,
                allowedBounds: allowedBounds,
                clipCorners: clipCorners,
                displayedImage: displayedImage,
                projection: projection,
                clipsForegroundToCanvas: clipsForegroundToCanvas,
                annotationRole: !usesSceneBlur ? .everything : showsLiveScene ? .standby : .shapes
            )
            // A see-through background must not show the sharp scene behind it.
            .opacity(showsLiveScene ? 0 : 1)

            if usesSceneBlur {
                AnnotationLiveSceneView(scene: liveScene)
                    .frame(width: canvasFrame.width, height: canvasFrame.height)
                    .position(x: canvasFrame.midX, y: canvasFrame.midY)
                    .allowsHitTesting(false)

                // Handles and frames stay sharp over the blurred scene.
                annotationLayer(role: .chrome, geometry: screenshotGeometry, clipCorners: clipCorners)
                    .frame(width: viewportSize.width, height: viewportSize.height)
                    .projectionEffect(projection.swiftUITransform)
            }
        }
    }

    private func sceneContent(
        viewportSize: CGSize,
        canvasFrame: CGRect,
        backgroundStyle: AnnotationBackgroundStyle,
        showsBackground: Bool,
        screenshotGeometry: AnnotationScreenshotFrameGeometry,
        allowedBounds: CGRect,
        clipCorners: RectangleCornerRadii,
        displayedImage: NSImage,
        projection: AnnotationCameraProjection,
        clipsForegroundToCanvas: Bool,
        annotationRole: AnnoCanvasLayer.Role
    ) -> some View {
        ZStack(alignment: .topLeading) {
            if showsBackground {
                AnnotationBackgroundStageFill(style: backgroundStyle)
                    .frame(width: canvasFrame.width, height: canvasFrame.height)
                    .position(x: canvasFrame.midX, y: canvasFrame.midY)
            }

            let border = model.backgroundSettings.border
            let frost = border.frostRadius(for: screenshotGeometry.imageRect.size, background: backgroundStyle)
            if showsBackground, frost > 0 {
                // Project only the mask. The wallpaper stays fixed when the card moves.
                AnnotationBackgroundStageFill(style: backgroundStyle)
                    .frame(width: canvasFrame.width, height: canvasFrame.height)
                    .blur(radius: frost)
                    .clipped()
                    .position(x: canvasFrame.midX, y: canvasFrame.midY)
                    .frame(width: viewportSize.width, height: viewportSize.height)
                    .mask {
                        UnevenRoundedRectangle(
                            cornerRadii: swiftUICornerRadii(screenshotGeometry.cardCornerRadii),
                            style: .continuous
                        )
                        .frame(width: screenshotGeometry.cardRect.width, height: screenshotGeometry.cardRect.height)
                        .position(x: screenshotGeometry.cardRect.midX, y: screenshotGeometry.cardRect.midY)
                        .projectionEffect(projection.swiftUITransform)
                    }
                    .opacity(border.opacity)
            }

            transformedCameraForeground(
                viewportSize: viewportSize,
                screenshotGeometry: screenshotGeometry,
                allowedBounds: allowedBounds,
                clipCorners: clipCorners,
                displayedImage: displayedImage,
                projection: projection,
                canvasFrame: canvasFrame,
                clipsToCanvas: clipsForegroundToCanvas,
                annotationRole: annotationRole
            )
        }
        .frame(width: viewportSize.width, height: viewportSize.height, alignment: .topLeading)
    }

    private func transformedCameraForeground(
        viewportSize: CGSize,
        screenshotGeometry: AnnotationScreenshotFrameGeometry,
        allowedBounds: CGRect,
        clipCorners: RectangleCornerRadii,
        displayedImage: NSImage,
        projection: AnnotationCameraProjection,
        canvasFrame: CGRect,
        clipsToCanvas: Bool,
        annotationRole: AnnoCanvasLayer.Role
    ) -> some View {
        cameraForeground(
            viewportSize: viewportSize,
            screenshotGeometry: screenshotGeometry,
            allowedBounds: allowedBounds,
            clipCorners: clipCorners,
            displayedImage: displayedImage,
            annotationRole: annotationRole
        )
        .projectionEffect(projection.swiftUITransform)
        .mask {
            if clipsToCanvas {
                Rectangle()
                    .frame(width: canvasFrame.width, height: canvasFrame.height)
                    .position(x: canvasFrame.midX, y: canvasFrame.midY)
            } else {
                Rectangle()
            }
        }
    }

    private func cameraForeground(
        viewportSize: CGSize,
        screenshotGeometry: AnnotationScreenshotFrameGeometry,
        allowedBounds: CGRect,
        clipCorners: RectangleCornerRadii,
        displayedImage: NSImage,
        annotationRole: AnnoCanvasLayer.Role
    ) -> some View {
        let imageFrame = screenshotGeometry.imageRect

        return ZStack(alignment: .topLeading) {
            screenshotFrameBacking(
                geometry: screenshotGeometry,
                imageCornerRadii: clipCorners
            )

            screenshot(
                displayedImage,
                imageFrame: imageFrame,
                clipCorners: clipCorners
            )

            // One engine-drawn layer for every annotation: redactions under the spotlight,
            // then the spotlight, then the vector shapes and the selection chrome. Replaces the
            // per-item SwiftUI views, which each owned their own geometry and could not agree
            // with the exporter.
            annotationLayer(role: annotationRole, geometry: screenshotGeometry, clipCorners: clipCorners)
            .frame(width: viewportSize.width, height: viewportSize.height)

            if annotationRole.isBase, let crop = model.crop {
                // The picture hasn't moved yet when the box appears, so it
                // rides the move from its first frame. Nothing fades.
                CropOverlay(
                    session: crop,
                    imageFrame: imageFrame,
                    visibleRect: CGRect(
                        x: 0, y: 0,
                        width: viewportSize.width,
                        height: max(0, viewportSize.height - bottomReserve)
                    )
                )
                .transition(.identity)
            }
        }
        .frame(width: viewportSize.width, height: viewportSize.height, alignment: .topLeading)
    }

    private func annotationLayer(
        role: AnnoCanvasLayer.Role,
        geometry: AnnotationScreenshotFrameGeometry,
        clipCorners: RectangleCornerRadii
    ) -> some View {
        AnimatedAnnoCanvasLayer(
            editor: model.engine,
            role: role,
            sourceImage: model.previewCGImage,
            imageFrame: geometry.imageRect,
            imageSize: model.imageSize,
            clipCorners: clipCorners,
            revision: model.revision
        )
    }

    private func screenshot(
        _ displayedImage: NSImage,
        imageFrame: CGRect,
        clipCorners: RectangleCornerRadii
    ) -> some View {
        Image(nsImage: displayedImage)
            .resizable()
            .frame(width: imageFrame.width, height: imageFrame.height)
            .clipShape(UnevenRoundedRectangle(cornerRadii: clipCorners, style: .continuous))
            .position(x: imageFrame.midX, y: imageFrame.midY)
    }

    /// Pixel width for preview renders (blurred scene and clipped blur):
    /// exactly the pixels the image occupies on screen, including any
    /// enlargement from the camera projection, so rendered previews are
    /// indistinguishable from the live view. A generous budget only guards
    /// pathological canvas sizes.
    private func previewContentPixelWidth(
        imageFrame: CGRect,
        canvasFrame: CGRect,
        viewportSize: CGSize,
        projection: AnnotationCameraProjection
    ) -> CGFloat {
        // The projection maps the viewport rect onto a quad; the ratio of the
        // quad's edges to the viewport approximates how much the camera
        // magnifies the content on screen.
        let quad = projection.quad
        let topWidth = hypot(
            quad.topRight.x - quad.topLeft.x,
            quad.topRight.y - quad.topLeft.y
        )
        let bottomWidth = hypot(
            quad.bottomRight.x - quad.bottomLeft.x,
            quad.bottomRight.y - quad.bottomLeft.y
        )
        let leftHeight = hypot(
            quad.bottomLeft.x - quad.topLeft.x,
            quad.bottomLeft.y - quad.topLeft.y
        )
        let rightHeight = hypot(
            quad.bottomRight.x - quad.topRight.x,
            quad.bottomRight.y - quad.topRight.y
        )
        let magnification = min(3, max(
            1,
            max(topWidth, bottomWidth) / max(viewportSize.width, 1),
            max(leftHeight, rightHeight) / max(viewportSize.height, 1)
        ))

        let renderScale = displayScale * magnification
        let canvasPixelArea = canvasFrame.width * canvasFrame.height * renderScale * renderScale
        let budget: CGFloat = 12_000_000
        let budgetScale = min(1, (budget / max(canvasPixelArea, 1)).squareRoot())
        return max(1, (imageFrame.width * renderScale * budgetScale).rounded())
    }

    private func liveSceneRequest(contentPixelWidth: CGFloat) -> AnnotationLiveSceneRequest? {
        guard let source = model.previewCGImage else { return nil }
        var settings = model.backgroundSettings
        // A background tried on by hovering over it.
        if settings.isEnabled { settings.style = model.displayedBackgroundStyle }
        return AnnotationLiveSceneRequest(
            source: source,
            shapes: model.shapes,
            bindings: model.bindings,
            settings: settings,
            contentPixelWidth: contentPixelWidth
        )
    }

    @ViewBuilder
    private func screenshotFrameBacking(
        geometry: AnnotationScreenshotFrameGeometry,
        imageCornerRadii: RectangleCornerRadii
    ) -> some View {
        let settings = model.backgroundSettings
        let castsShadow = settings.isEnabled || settings.camera.hasEffect

        if let browser = settings.border.shownBrowser {
            let cardCornerRadii = swiftUICornerRadii(geometry.cardCornerRadii)
            ZStack {
                AnnotationCardShadowBackdrop(
                    cornerRadii: cardCornerRadii,
                    size: geometry.cardRect.size,
                    strength: castsShadow ? settings.shadow : 0,
                    style: settings.shadowStyle
                )
                BrowserFrameView(
                    settings: browser,
                    content: geometry.imageRect.size,
                    top: geometry.cardRect.height - geometry.imageRect.height,
                    cornerRadii: cardCornerRadii
                )
                .equatable()
            }
            .frame(width: geometry.cardRect.width, height: geometry.cardRect.height)
            .position(x: geometry.cardRect.midX, y: geometry.cardRect.midY)
        } else if settings.border.isVisible, geometry.borderWidth > 0 {
            let cardCornerRadii = swiftUICornerRadii(geometry.cardCornerRadii)
            ZStack {
                AnnotationCardShadowBackdrop(
                    cornerRadii: cardCornerRadii,
                    size: geometry.cardRect.size,
                    strength: castsShadow ? settings.shadow : 0,
                    style: settings.shadowStyle
                )
                let border = settings.border
                let card = UnevenRoundedRectangle(cornerRadii: cardCornerRadii, style: .continuous)
                card.fill(border.frameColor.color.opacity(border.fillOpacity))
                if border.style == .glass {
                    let inner = UnevenRoundedRectangle(cornerRadii: imageCornerRadii, style: .continuous)
                    Canvas { graphics, size in
                        let bounds = CGRect(origin: .zero, size: size)
                        let inset = geometry.borderWidth
                        graphics.withCGContext { context in
                            AnnotationBackgroundRenderer.drawGlassEdges(
                                width: geometry.borderWidth, card: card.path(in: bounds).cgPath,
                                image: inner.path(in: bounds.insetBy(dx: inset, dy: inset)).cgPath,
                                opacity: border.opacity, top: 0, in: context
                            )
                        }
                    }
                    .allowsHitTesting(false)
                }
            }
            .frame(width: geometry.cardRect.width, height: geometry.cardRect.height)
            .position(x: geometry.cardRect.midX, y: geometry.cardRect.midY)
        } else if castsShadow {
            AnnotationCardShadowBackdrop(
                cornerRadii: imageCornerRadii,
                size: geometry.imageRect.size,
                strength: settings.shadow,
                style: settings.shadowStyle
            )
            .position(x: geometry.imageRect.midX, y: geometry.imageRect.midY)
        }
    }

    private func swiftUICornerRadii(_ radii: PerCornerRadii) -> RectangleCornerRadii {
        RectangleCornerRadii(
            topLeading: radii.topLeft,
            bottomLeading: radii.bottomLeft,
            bottomTrailing: radii.bottomRight,
            topTrailing: radii.topRight
        )
    }

    /// The pointer, the keys and the caret, over everything drawn.
    private func canvasInput(
        viewport: AnnotationCanvasViewport,
        imageFrame: CGRect,
        boundaryFrame: CGRect,
        projection: AnnotationCameraProjection?,
        visibleCanvasFrame: CGRect
    ) -> some View {
        var input = AnnoCanvasInput(
            editor: model.engine,
            canvasFrame: viewport.frame,
            imageFrame: imageFrame,
            imageSize: model.imageSize,
            boundaryFrame: boundaryFrame
        )
        if let projection {
            input.unproject = { projection.unproject($0) }
            input.activeRect = visibleCanvasFrame
        }
        input.crop = model.isCropping ? cropInput : nil
        input.revision = model.revision
        input.onPress = onEditorInteraction
        input.onRelease = { model.syncStyleFromSelection() }
        input.onIdleHover = { isPointerIdle = $0 }
        input.onPan = { model.panBy(dx: $0, dy: $1) }
        input.onZoom = { model.zoomBy($0, anchor: $1) }
        input.onBeginPinch = { model.beginCanvasPinch(at: $0, visibleViewport: viewport) }
        input.onPinch = { model.updateCanvasPinch(factor: $0) }
        input.onEndPinch = { model.endCanvasPinch() }
        return input
    }

    /// Crop mode has no camera effect, so its points are the viewport's as they are.
    private var cropInput: AnnoCanvasInput.Crop {
        AnnoCanvasInput.Crop(
            begin: { model.beginCropDrag(at: $0) },
            move: { model.updateCropDrag(to: $0) },
            end: { model.crop?.endDrag() },
            cursor: { point in
                guard let crop = model.crop, let frame = model.displayedImageFrame else { return .arrow }
                return crop.cursor(at: point, in: frame)
            }
        )
    }
}

/// The annotation layer is AppKit, so SwiftUI cannot interpolate it. As an
/// animatable view it receives every in-between frame of a canvas animation
/// and draws the annotations with the image instead of at its destination.
private struct AnimatedAnnoCanvasLayer: View, Animatable {
    let editor: AnnoEditor
    let role: AnnoCanvasLayer.Role
    let sourceImage: CGImage?
    var imageFrame: CGRect
    let imageSize: CGSize
    let clipCorners: RectangleCornerRadii
    let revision: Int

    var animatableData: CGRect.AnimatableData {
        get { imageFrame.animatableData }
        set { imageFrame.animatableData = newValue }
    }

    var body: some View {
        AnnoCanvasLayer(
            editor: editor,
            role: role,
            sourceImage: sourceImage,
            imageFrame: imageFrame,
            imageSize: imageSize,
            // The dimming follows the screenshot's rounded corners, as it does in the export.
            spotlightClip: UnevenRoundedRectangle(cornerRadii: clipCorners, style: .continuous)
                .path(in: imageFrame).cgPath,
            revision: revision
        )
    }
}
