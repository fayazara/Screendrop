import CoreGraphics

extension AnnotationEditorModel {
    func backgroundLayout(for settings: AnnotationBackgroundSettings) -> AnnotationBackgroundLayout {
        AnnotationBackgroundLayout.make(contentSize: contentExtent.size, screenshotSize: imageSize, settings: settings)
    }

    func screenshotFrame(in frame: CGRect) -> CGRect {
        AnnoContentExtent.screenshotFrame(in: frame, extent: contentExtent, imageSize: imageSize)
    }

    func screenshotCard(in display: AnnotationBackgroundDisplayLayout) -> CGRect {
        let inset = display.imageFrame.minX - display.cardFrame.minX
        return screenshotFrame(in: display.imageFrame).insetBy(dx: -inset, dy: -inset)
    }

    var canvasPixelSize: CGSize {
        backgroundLayout(for: backgroundSettings).canvasSize
    }

    var zoomPercent: Int { canvasViewport.zoomPercent }
    var canZoomIn: Bool { canvasViewport.canZoomIn }
    var canZoomOut: Bool { canvasViewport.canZoomOut }

    func resetZoom() { canvasViewport = AnnotationCanvasViewport() }

    /// Where the image sits in the viewport right now, in viewport points.
    var displayedImageFrame: CGRect? {
        guard canvasViewport.layout != nil else { return nil }
        let display = backgroundLayout(for: backgroundSettings).scaled(to: canvasViewport.frame)
        return screenshotFrame(in: display.imageFrame)
    }

    /// Entering or leaving crop mode, or undoing a crop: shows the current
    /// image at `imageRect` under the layout the canvas now has, then asks the
    /// canvas to animate to the fit. A crop thereby grows out of the box it
    /// was cut from.
    func revealCanvas(imageAt imageRect: CGRect?) {
        let background = backgroundLayout(for: backgroundSettings)
        guard let imageRect, var layout = canvasViewport.layout,
              background.imageRect.width > 0 else {
            resetZoom()
            isCanvasFlat = isCropping
            return
        }
        // Only a layout for crop mode has overscroll.
        let margin = (isCropping ? Self.cropHandleMargin : 0) - (layout.overscroll > 0 ? Self.cropHandleMargin : 0)
        layout.canvasSize = background.canvasSize
        layout.fitInsets = CGSize(width: layout.fitInsets.width + margin, height: layout.fitInsets.height + margin)
        layout.overscroll = isCropping ? Self.cropHandleMargin : 0
        let screenshot = screenshotFrame(in: background.imageRect)
        guard screenshot.width > 0 else { return }
        let scale = imageRect.width / screenshot.width
        canvasViewport.show(CGRect(
            x: imageRect.minX - screenshot.minX * scale,
            y: imageRect.minY - screenshot.minY * scale,
            width: background.canvasSize.width * scale,
            height: background.canvasSize.height * scale
        ), in: layout)
        canvasRevealID &+= 1
    }

    func fitCanvas() { canvasViewport.fit() }
    func zoomIn() { canvasViewport.zoom(by: 1.25) }
    func zoomOut() { canvasViewport.zoom(by: 0.8) }

    func setZoomPercent(_ percent: Int) {
        guard let layout = canvasViewport.layout else { return }
        canvasViewport.zoom(to: CGFloat(percent) / (100 * layout.displayScale))
    }

    func zoomBy(_ factor: CGFloat, anchor: CGPoint) {
        canvasViewport.zoom(by: factor, anchor: anchor)
    }

    func panBy(dx: CGFloat, dy: CGFloat) {
        canvasViewport.pan(by: CGSize(width: dx, height: dy))
    }

    func beginCanvasPinch(at anchor: CGPoint, visibleViewport: AnnotationCanvasViewport) {
        // Use precisely the transform supplied to the image and annotation
        // renderer, including a layout update that has not yet been observed.
        var next = visibleViewport
        next.beginPinch(at: anchor)
        canvasViewport = next
    }

    func updateCanvasPinch(factor: CGFloat) { canvasViewport.magnify(to: factor) }
    func endCanvasPinch() {
        guard canvasViewport.isPinching else { return }
        canvasViewport.endPinch()
    }
}
