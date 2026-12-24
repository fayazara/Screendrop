//
//  AnnotationProgressiveBlurPreview.swift
//  Screendrop
//

import AppKit
import CoreGraphics
import os
import SwiftUI

struct AnnotationProgressiveBlurBlendMask: View {
    let settings: AnnotationProgressiveBlurSettings
    let level: Int
    let levelCount: Int

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let geometry = AnnotationProgressiveBlurGeometry(
                extent: CGRect(origin: .zero, size: size),
                settings: settings,
                coordinateOrigin: .topLeft
            )

            switch settings.mode {
            case .radial:
                radialMask(geometry: geometry, size: size)
            case .directional:
                directionalMask(geometry: geometry, size: size)
            }
        }
    }

    private func radialMask(
        geometry: AnnotationProgressiveBlurGeometry,
        size: CGSize
    ) -> some View {
        let transitionStart = geometry.radialFocusRadius
            + geometry.transitionWidth * levelStart
        let transitionEnd = geometry.radialFocusRadius
            + geometry.transitionWidth * levelEnd

        return RadialGradient(
            colors: [.clear, .white],
            center: UnitPoint(
                x: geometry.focus.x / max(size.width, 1),
                y: geometry.focus.y / max(size.height, 1)
            ),
            startRadius: transitionStart,
            endRadius: transitionEnd
        )
    }

    private func directionalMask(
        geometry: AnnotationProgressiveBlurGeometry,
        size: CGSize
    ) -> some View {
        let minimumDistance = geometry.directionalDistances.min() ?? -1
        let maximumDistance = geometry.directionalDistances.max() ?? 1
        let distanceRange = max(maximumDistance - minimumDistance, 1)
        let transitionStart = geometry.transitionWidth * levelStart
        let transitionEnd = geometry.transitionWidth * levelEnd

        func location(for distance: CGFloat) -> CGFloat {
            min(max((distance - minimumDistance) / distanceRange, 0), 1)
        }

        let start = CGPoint(
            x: geometry.focus.x + geometry.directionNormal.dx * minimumDistance,
            y: geometry.focus.y + geometry.directionNormal.dy * minimumDistance
        )
        let end = CGPoint(
            x: geometry.focus.x + geometry.directionNormal.dx * maximumDistance,
            y: geometry.focus.y + geometry.directionNormal.dy * maximumDistance
        )
        let stops = [
            Gradient.Stop(color: .white, location: 0),
            Gradient.Stop(
                color: .white,
                location: location(
                    for: -geometry.directionalFocusHalfWidth - transitionEnd
                )
            ),
            Gradient.Stop(
                color: .clear,
                location: location(
                    for: -geometry.directionalFocusHalfWidth - transitionStart
                )
            ),
            Gradient.Stop(
                color: .clear,
                location: location(
                    for: geometry.directionalFocusHalfWidth + transitionStart
                )
            ),
            Gradient.Stop(
                color: .white,
                location: location(
                    for: geometry.directionalFocusHalfWidth + transitionEnd
                )
            ),
            Gradient.Stop(color: .white, location: 1)
        ]

        return LinearGradient(
            gradient: Gradient(stops: stops),
            startPoint: UnitPoint(
                x: start.x / max(size.width, 1),
                y: start.y / max(size.height, 1)
            ),
            endPoint: UnitPoint(
                x: end.x / max(size.width, 1),
                y: end.y / max(size.height, 1)
            )
        )
    }

    private var levelStart: CGFloat {
        CGFloat(min(max(level, 0), max(levelCount - 1, 0))) / CGFloat(max(levelCount, 1))
    }

    private var levelEnd: CGFloat {
        CGFloat(min(max(level + 1, 1), max(levelCount, 1))) / CGFloat(max(levelCount, 1))
    }

}

struct AnnotationProgressiveBlurPreviewKey: Hashable {
    let sourceID: ObjectIdentifier
    let isEnabled: Bool
    let edgeMode: AnnotationProgressiveBlurEdgeMode
    let mode: AnnotationProgressiveBlurMode
    let strength: CGFloat
    let falloff: CGFloat
    let focusSize: CGFloat
    let focusX: CGFloat
    let focusY: CGFloat
    let directionDegrees: CGFloat
    let contentPixelWidth: CGFloat

    init(
        image: NSImage,
        settings: AnnotationProgressiveBlurSettings,
        contentPixelWidth: CGFloat
    ) {
        sourceID = ObjectIdentifier(image)
        isEnabled = settings.isEnabled
        edgeMode = settings.edgeMode
        mode = settings.mode
        strength = settings.strength
        falloff = settings.falloff
        focusSize = settings.focusSize
        focusX = settings.focusPosition.x
        focusY = settings.focusPosition.y
        directionDegrees = settings.directionDegrees
        self.contentPixelWidth = contentPixelWidth
    }
}

actor AnnotationProgressiveBlurPreviewWorker {
    static let shared = AnnotationProgressiveBlurPreviewWorker()

    private let signposter = OSSignposter(
        subsystem: "com.fayazahmed.Screendrop",
        category: "SceneBlurPreview"
    )

    /// The last source brought down to the size it has on screen. Settings
    /// change far more often than the image or the zoom does.
    private var displaySized: (source: CGImage, width: Int, image: CGImage)?

    func releaseResources() {
        displaySized = nil
    }

    /// The image at the resolution it occupies on screen. The blur geometry
    /// is proportional, so the result looks the same as at full resolution
    /// while each render costs several times less on a large screenshot.
    private func displaySizedImage(
        _ source: CGImage,
        pixelWidth: CGFloat,
        colorSpace: CGColorSpace
    ) -> CGImage {
        let scale = min(1, pixelWidth / CGFloat(source.width))
        guard scale < 1 else { return source }
        let width = max(1, Int((CGFloat(source.width) * scale).rounded()))
        if let displaySized, displaySized.source === source, displaySized.width == width {
            return displaySized.image
        }
        guard let image = try? AnnotationScenePreviewRenderer.downscaled(
            source, scale: scale, colorSpace: colorSpace
        ) else { return source }
        displaySized = (source, width, image)
        return image
    }

    func render(
        source: CGImage,
        settings: AnnotationProgressiveBlurSettings,
        contentPixelWidth: CGFloat,
        colorSpace: CGColorSpace
    ) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        return try? AnnotationMockupEffectsRenderer.progressiveBlur(
            displaySizedImage(source, pixelWidth: contentPixelWidth, colorSpace: colorSpace),
            settings: settings,
            colorSpace: colorSpace
        )
    }

    func renderScene(
        source: CGImage,
        shapes: [AnnoShape],
        bindings: [ArrowBinding],
        settings: AnnotationBackgroundSettings,
        contentPixelWidth: CGFloat,
        colorSpace: CGColorSpace
    ) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let state = signposter.beginInterval("settleRender")
        defer { signposter.endInterval("settleRender", state) }
        return try? AnnotationScenePreviewRenderer.render(
            contentImage: displaySizedImage(source, pixelWidth: contentPixelWidth, colorSpace: colorSpace),
            pageSize: CGSize(width: source.width, height: source.height),
            shapes: shapes,
            bindings: bindings,
            settings: settings,
            colorSpace: colorSpace
        )
    }
}

/// Keeps the blurred screenshot of the clipped mode up to date while its
/// settings are dragged.
///
/// One render runs at a time and the next always takes the newest settings, so
/// the picture follows a drag as fast as the renderer allows. Restarting on
/// every change instead would show nothing new until the drag paused.
@MainActor
@Observable
final class AnnotationProgressiveBlurPreview {
    private struct Request {
        let source: CGImage
        let size: NSSize
        let sourceID: ObjectIdentifier
        let settings: AnnotationProgressiveBlurSettings
        let contentPixelWidth: CGFloat
    }

    private var result: (sourceID: ObjectIdentifier, image: NSImage)?
    @ObservationIgnored private var pending: Request?
    @ObservationIgnored private var renderer: Task<Void, Never>?

    func image(for source: NSImage) -> NSImage? {
        result?.sourceID == ObjectIdentifier(source) ? result?.image : nil
    }

    func update(
        source: NSImage,
        pixels: CGImage?,
        settings: AnnotationProgressiveBlurSettings,
        contentPixelWidth: CGFloat
    ) {
        guard settings.isActive, settings.edgeMode == .clipped, let pixels else {
            stop()
            return
        }
        pending = Request(
            source: pixels,
            size: source.size,
            sourceID: ObjectIdentifier(source),
            settings: settings,
            contentPixelWidth: contentPixelWidth
        )
        guard renderer == nil else { return }
        renderer = Task { [weak self] in
            while !Task.isCancelled, let request = self?.takePending() {
                let output = await AnnotationProgressiveBlurPreviewWorker.shared.render(
                    source: request.source,
                    settings: request.settings,
                    contentPixelWidth: request.contentPixelWidth,
                    colorSpace: request.source.colorSpace ?? CGColorSpaceCreateDeviceRGB()
                )
                guard !Task.isCancelled, let self else { return }
                self.result = output.map { (request.sourceID, NSImage(cgImage: $0, size: request.size)) }
            }
        }
    }

    /// The next request, or `nil` once there is none and the loop is over.
    private func takePending() -> Request? {
        defer { pending = nil }
        if pending == nil { renderer = nil }
        return pending
    }

    func stop() {
        renderer?.cancel()
        renderer = nil
        pending = nil
        if result != nil { result = nil }
    }
}

/// Identity of one settled scene render. The canvas shows a settled frame only
/// while the key it was rendered for still matches the live editing state, so
/// any change hides the frame instantly instead of showing stale output.
struct AnnotationSceneSettleKey: Equatable {
    let sourceID: ObjectIdentifier
    let shapes: [AnnoShape]
    let bindings: [ArrowBinding]
    let settings: AnnotationBackgroundSettings
    let contentPixelWidth: CGFloat
    let isEligible: Bool
}

struct AnnotationSceneSettleResult {
    let key: AnnotationSceneSettleKey
    let image: NSImage
}

/// Renders the exact export composition at display resolution for the settled
/// scene preview. The background layout and blur geometry are proportional to
/// their extent, so this matches the full-resolution export apart from scale.
nonisolated enum AnnotationScenePreviewRenderer {
    static func render(
        contentImage: CGImage,
        /// The full-size screenshot's, which the shapes are placed in.
        pageSize: CGSize,
        shapes: [AnnoShape],
        bindings: [ArrowBinding],
        settings: AnnotationBackgroundSettings,
        colorSpace: CGColorSpace
    ) throws -> CGImage {
        try AnnotationBackgroundRenderer.compose(
            contentImage: contentImage,
            settings: settings,
            colorSpace: colorSpace,
            foregroundOverlay: { context, _, imageRect, imageClipPath in
                AnnotationRenderer.drawAnnotations(
                    shapes,
                    bindings: bindings,
                    in: imageRect,
                    pageSize: pageSize,
                    context: context,
                    colorSpace: colorSpace,
                    highlightClipPath: imageClipPath
                )
            }
        )
    }

    static func downscaled(
        _ source: CGImage,
        scale: CGFloat,
        colorSpace: CGColorSpace
    ) throws -> CGImage {
        let width = max(1, Int((CGFloat(source.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(source.height) * scale).rounded()))
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw CocoaError(.fileWriteUnknown)
        }

        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else {
            throw CocoaError(.fileWriteUnknown)
        }
        return image
    }
}
