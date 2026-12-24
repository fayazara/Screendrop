//
//  AnnotationCanvas.swift
//  Screendrop
//

import AppKit
import SwiftUI

private enum AnnotationCanvasCursor: Equatable {
    case arrow
    case placement
    case openHand
    case closedHand
    case crosshair
    case resize(CropHandle)

    var nsCursor: NSCursor {
        switch self {
        case .arrow:
            .arrow
        case .placement:
            .annotationPlus
        case .openHand:
            .openHand
        case .closedHand:
            .closedHand
        case .crosshair:
            .crosshair
        case .resize(let handle):
            .frameResize(position: handle.frameResizePosition, directions: .all)
        }
    }
}

extension CropHandle {
    var frameResizePosition: NSCursor.FrameResizePosition {
        switch self {
        case .topLeft: .topLeft
        case .top: .top
        case .topRight: .topRight
        case .left: .left
        case .right: .right
        case .bottomLeft: .bottomLeft
        case .bottom: .bottom
        case .bottomRight: .bottomRight
        }
    }
}

struct AnnotationCanvas: View {
    @Bindable var model: AnnotationEditorModel
    let image: NSImage
    /// Height kept clear for the tools under the picture.
    var bottomReserve: CGFloat = AnnotationToolDock.canvasReserve
    /// Padding and corners can be dragged on the screenshot.
    var showsFrameHandles = false
    let onEditorInteraction: () -> Void

    @Environment(\.displayScale) private var displayScale
    @State private var hasActiveInteraction = false
    /// Resets however the gesture ends. A drag the system cancels never calls
    /// `onEnded`, and would leave the interaction open.
    @GestureState private var isPointerDown = false
    /// The active drag began in crop mode, so it ends there too.
    @State private var isCropGesture = false
    @State private var hoveredLocation: CGPoint?
    @State private var currentCursor: AnnotationCanvasCursor = .arrow
    @State private var clippedBlur = AnnotationProgressiveBlurPreview()
    @State private var settledScene: AnnotationSceneSettleResult?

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
            let effectiveCamera = model.isCropping || model.editingTextID != nil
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
            let sceneSettleKey = AnnotationSceneSettleKey(
                sourceID: ObjectIdentifier(image),
                // Compared on every update of the canvas; only worth it when used.
                shapes: usesSceneBlur ? model.shapes : [],
                bindings: usesSceneBlur ? model.bindings : [],
                settings: model.backgroundSettings,
                contentPixelWidth: previewPixelWidth,
                isEligible: usesSceneBlur
                    && !hasActiveInteraction
                    && !model.isTransformingExistingAnnotation
            )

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
                    sceneBlurSettings: usesSceneBlur
                        ? model.backgroundSettings.progressiveBlur
                        : nil,
                    settledSceneImage: settledScene.flatMap {
                        $0.key == sceneSettleKey ? $0.image : nil
                    }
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

                // Not on a tilted screenshot, whose edges aren't where the
                // layout has them.
                if showsFrameHandles, model.backgroundSettings.isEnabled, !effectiveCamera.hasEffect,
                   !model.isCropping, model.selectedTool == .select, model.selectionCount == 0 {
                    AnnotationFrameHandles(
                        model: model,
                        viewport: viewport,
                        geometry: screenshotGeometry,
                        isPointerOverCanvas: hoveredLocation != nil && !hasActiveInteraction,
                        onEditorInteraction: onEditorInteraction
                    )
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            // Image, background, AppKit annotations, crop and watermark share
            // this viewport. Fit padding belongs to the camera, not the view.
            .clipped()
            .coordinateSpace(.named(AnnotationCanvasCoordinateSpace.name))
            .contentShape(Rectangle())
            .background(
                AnnotationCanvasInputHandler(
                    onPan: { dx, dy in model.panBy(dx: dx, dy: dy) },
                    onZoom: { factor, anchor in model.zoomBy(factor, anchor: anchor) },
                    onBeginPinch: { anchor in
                        model.beginCanvasPinch(at: anchor, visibleViewport: viewport)
                    },
                    onPinch: model.updateCanvasPinch,
                    onEndPinch: model.endCanvasPinch
                )
            )
            .gesture(interactionGesture(
                imageFrame: imageFrame,
                boundaryFrame: boundaryFrame,
                projection: projection,
                visibleCanvasFrame: effectiveCamera.hasEffect ? displayLayout.canvasFrame : nil
            ))
            .onChange(of: isPointerDown) { _, isDown in
                if !isDown { finishCancelledInteraction(imageFrame: imageFrame, boundaryFrame: boundaryFrame) }
            }
            .onChange(of: viewport.layout, initial: true) { _, layout in
                if let layout { model.canvasViewport.configure(layout) }
            }
            // The model has placed the image where it already shows; this
            // update rendered that, so the fit animates from it.
            .onChange(of: model.canvasRevealID) { _, _ in
                withAnimation(.canvasMoveIfAllowed) { model.fitCanvas() }
            }
            // Auto-scroll for a crop drag held near the viewport's edge.
            .task(id: model.isCropDragging) {
                guard model.isCropDragging else { return }
                let clock = ContinuousClock()
                var last = clock.now
                while !Task.isCancelled, model.isCropDragging {
                    try? await Task.sleep(for: .milliseconds(16))
                    let now = clock.now
                    let elapsed = (now - last) / .seconds(1)
                    last = now
                    model.autoscrollCropDrag(elapsed: min(elapsed, 0.05))
                }
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    if effectiveCamera.hasEffect && !displayLayout.canvasFrame.contains(location) {
                        hoveredLocation = nil
                        setCursor(.arrow)
                        return
                    }
                    let mappedLocation = projection.unproject(location)
                    hoveredLocation = mappedLocation
                    updateCursor(at: mappedLocation, imageFrame: imageFrame, boundaryFrame: boundaryFrame)
                case .ended:
                    hoveredLocation = nil
                    setCursor(.arrow)
                }
            }
            .onChange(of: model.selectedTool) { _, _ in
                refreshCursor(imageFrame: imageFrame, boundaryFrame: boundaryFrame)
            }
            .onChange(of: model.revision) { _, _ in
                refreshCursor(imageFrame: imageFrame, boundaryFrame: boundaryFrame)
            }
            .onChange(of: model.selectionCount) { _, _ in
                refreshCursor(imageFrame: imageFrame, boundaryFrame: boundaryFrame)
            }
            .onDisappear {
                model.endCanvasPinch()
                setCursor(.arrow)
                clippedBlur.stop()
                settledScene = nil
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
            .task(id: sceneSettleKey) {
                await updateSceneSettlePreview(key: sceneSettleKey)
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
        sceneBlurSettings: AnnotationProgressiveBlurSettings?,
        settledSceneImage: NSImage? = nil
    ) -> some View {
        ZStack(alignment: .topLeading) {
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
                annotationRole: sceneBlurSettings == nil ? .everything : .shapes
            )

            if let sceneBlurSettings {
                let blurRadius = max(
                    0.5,
                    sceneBlurSettings.strength * min(canvasFrame.width, canvasFrame.height) / 1000
                )
                ForEach(0..<3, id: \.self) { level in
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
                        clipsForegroundToCanvas: true,
                        annotationRole: .shapesCopy
                    )
                    .compositingGroup()
                    .blur(radius: blurRadius * CGFloat(level + 1) / 3)
                    .mask {
                        progressiveBlurBlendMask(
                            settings: sceneBlurSettings,
                            canvasFrame: canvasFrame,
                            level: level,
                            levelCount: 3
                        )
                    }
                    .allowsHitTesting(false)
                }

                // Export-exact frame rendered off-main once editing settles.
                // The gradient-band approximation above stays live underneath
                // so interaction never waits on a Core Image render.
                if let settledSceneImage {
                    Image(nsImage: settledSceneImage)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: canvasFrame.width, height: canvasFrame.height)
                        .position(x: canvasFrame.midX, y: canvasFrame.midY)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }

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

    private func progressiveBlurBlendMask(
        settings: AnnotationProgressiveBlurSettings,
        canvasFrame: CGRect,
        level: Int,
        levelCount: Int
    ) -> some View {
        AnnotationProgressiveBlurBlendMask(
            settings: settings,
            level: level,
            levelCount: levelCount
        )
        .frame(width: canvasFrame.width, height: canvasFrame.height)
        .position(x: canvasFrame.midX, y: canvasFrame.midY)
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
            // Hit testing is declined everywhere except the text caret, so the drag gesture that
            // drives the engine still receives everything else.
            .frame(width: viewportSize.width, height: viewportSize.height)

            if annotationRole.hostsCaret {
                // Always mounted, so the box rides the image's move into and out
                // of crop mode instead of appearing at its destination.
                AnnotationCropOverlay(
                    model: model,
                    imageFrame: imageFrame,
                    visibleRect: CGRect(
                        x: 0, y: 0,
                        width: viewportSize.width,
                        height: max(0, viewportSize.height - bottomReserve)
                    )
                )
                .animation(.canvasMoveIfAllowed) { $0.opacity(model.isCropping ? 1 : 0) }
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

    /// Pixel width for preview renders (settled scene and clipped blur):
    /// exactly the pixels the image occupies on screen, including any
    /// enlargement from the camera projection, so rendered previews are
    /// indistinguishable from the live view. A generous budget only guards
    /// pathological canvas sizes; renders are debounced, never per frame.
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

    @MainActor
    private func updateSceneSettlePreview(key: AnnotationSceneSettleKey) async {
        guard key.isEligible else {
            settledScene = nil
            return
        }

        // Let slider and focus-pad streams go quiet before paying for an
        // export-exact render; every keystroke restarts this task.
        do {
            try await Task.sleep(for: .milliseconds(200))
        } catch {
            return
        }
        guard !Task.isCancelled, let source = model.previewCGImage else { return }

        let colorSpace = source.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let output = await AnnotationProgressiveBlurPreviewWorker.shared.renderScene(
            source: source,
            shapes: key.shapes,
            bindings: key.bindings,
            settings: key.settings,
            contentPixelWidth: key.contentPixelWidth,
            colorSpace: colorSpace
        ), !Task.isCancelled else {
            return
        }

        withAnimation(.fade) {
            settledScene = AnnotationSceneSettleResult(
                key: key,
                image: NSImage(
                    cgImage: output,
                    size: NSSize(
                        width: CGFloat(output.width) / displayScale,
                        height: CGFloat(output.height) / displayScale
                    )
                )
            )
        }
    }

    @ViewBuilder
    private func screenshotFrameBacking(
        geometry: AnnotationScreenshotFrameGeometry,
        imageCornerRadii: RectangleCornerRadii
    ) -> some View {
        let settings = model.backgroundSettings
        let castsShadow = settings.isEnabled || settings.camera.hasEffect

        if settings.border.isVisible, geometry.borderWidth > 0 {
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

    private func interactionGesture(
        imageFrame: CGRect,
        boundaryFrame: CGRect,
        projection: AnnotationCameraProjection,
        visibleCanvasFrame: CGRect?
    ) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .updating($isPointerDown) { _, isDown, _ in isDown = true }
            .onChanged { value in
                // Crop mode has no camera effect, so viewport points are used as is.
                if isCropGesture || (!hasActiveInteraction && model.isCropping) {
                    if !hasActiveInteraction {
                        hasActiveInteraction = true
                        isCropGesture = true
                        onEditorInteraction()
                        model.beginCropDrag(at: value.startLocation)
                    }
                    model.updateCropDrag(to: value.location)
                    updateCursor(at: value.location, imageFrame: imageFrame, boundaryFrame: boundaryFrame)
                    return
                }
                guard hasActiveInteraction || visibleCanvasFrame?.contains(value.startLocation) != false else {
                    return
                }
                let startLocation = projection.unproject(value.startLocation)
                let location = projection.unproject(value.location)
                if !hasActiveInteraction {
                    hasActiveInteraction = true
                    onEditorInteraction()
                    model.beginInteraction(at: startLocation, imageFrame: imageFrame, boundaryFrame: boundaryFrame)
                }

                model.updateInteraction(to: location, imageFrame: imageFrame, boundaryFrame: boundaryFrame)
                updateCursor(at: location, imageFrame: imageFrame, boundaryFrame: boundaryFrame)
            }
            .onEnded { value in
                guard hasActiveInteraction else { return }
                if isCropGesture {
                    model.endCropDrag()
                    isCropGesture = false
                    hasActiveInteraction = false
                    updateCursor(at: value.location, imageFrame: imageFrame, boundaryFrame: boundaryFrame)
                    return
                }
                let location = projection.unproject(value.location)
                model.endInteraction(at: location, imageFrame: imageFrame, boundaryFrame: boundaryFrame)
                hasActiveInteraction = false
                updateCursor(at: location, imageFrame: imageFrame, boundaryFrame: boundaryFrame)
            }
    }

    /// Ends an interaction whose drag was cancelled, where it got to. After an
    /// ordinary release `onEnded` has already done so and nothing is left.
    private func finishCancelledInteraction(imageFrame: CGRect, boundaryFrame: CGRect) {
        guard hasActiveInteraction else { return }
        if isCropGesture {
            model.endCropDrag()
        } else {
            model.endInterruptedInteraction(imageFrame: imageFrame, boundaryFrame: boundaryFrame)
        }
        isCropGesture = false
        hasActiveInteraction = false
        refreshCursor(imageFrame: imageFrame, boundaryFrame: boundaryFrame)
    }

    private func refreshCursor(imageFrame: CGRect, boundaryFrame: CGRect) {
        guard let hoveredLocation else { return }
        updateCursor(at: hoveredLocation, imageFrame: imageFrame, boundaryFrame: boundaryFrame)
    }

    private func updateCursor(at location: CGPoint, imageFrame: CGRect, boundaryFrame: CGRect) {
        if model.isCropping {
            setCursor(cropCursor(at: location))
            return
        }
        guard model.containsInteractionPoint(location, imageFrame: imageFrame, boundaryFrame: boundaryFrame) else {
            setCursor(.arrow)
            return
        }

        if hasActiveInteraction {
            setCursor(model.isTransformingExistingAnnotation ? .closedHand : .placement)
        } else if model.hoveredAnnotation(at: location, imageFrame: imageFrame, boundaryFrame: boundaryFrame) != nil {
            setCursor(.openHand)
        } else if model.selectedTool == .select {
            setCursor(.arrow)
        } else {
            setCursor(.placement)
        }
    }

    /// The drag's own cursor while dragging, so a fast pointer can't flicker
    /// it through other zones; otherwise whatever a press would grab.
    private func cropCursor(at location: CGPoint) -> AnnotationCanvasCursor {
        switch model.cropDrag?.target ?? model.cropTarget(at: location) {
        case .handle(let handle): .resize(handle)
        case .move: model.isCropDragging ? .closedHand : .openHand
        case .newSelection: .crosshair
        }
    }

    private func setCursor(_ cursor: AnnotationCanvasCursor) {
        guard currentCursor != cursor else { return }
        currentCursor = cursor
        cursor.nsCursor.set()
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
