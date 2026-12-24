//
//  AnnotationBackgroundRenderer.swift
//  Screendrop
//

import AppKit
import CoreGraphics
import ImageIO
import SwiftUI

nonisolated enum AnnotationBackgroundRenderer {
    private static let wallpaperCache = BoundedCGImageCache(byteLimit: 64 * 1024 * 1024, countLimit: 4)

    static func beginWallpaperUse() -> BoundedCGImageCache.Lease { wallpaperCache.beginUse() }

    typealias ForegroundOverlay = (
        _ context: CGContext,
        _ layout: AnnotationBackgroundLayout,
        _ imageRect: CGRect,
        _ imageClipPath: CGPath
    ) throws -> Void
    typealias CanvasOverlay = (_ context: CGContext, _ layout: AnnotationBackgroundLayout, _ imageRect: CGRect) -> Void

    static func compose(
        annotatedImage: CGImage,
        settings: AnnotationBackgroundSettings,
        colorSpace: CGColorSpace
    ) throws -> CGImage {
        try compose(
            contentImage: annotatedImage,
            settings: settings,
            colorSpace: colorSpace
        )
    }

    /// `contentExtent` is the area the layout frames, in `contentImage`'s pixels: the image itself
    /// by default, or a larger rect that takes in pasted images. The screenshot's frame (corners,
    /// shadow, border) stays on the image; overlays receive the image's rect.
    static func compose(
        contentImage: CGImage,
        settings: AnnotationBackgroundSettings,
        colorSpace: CGColorSpace,
        contentExtent: CGRect? = nil,
        foregroundOverlay: ForegroundOverlay? = nil,
        canvasOverlay: CanvasOverlay? = nil
    ) throws -> CGImage {
        let screenshotSize = CGSize(width: contentImage.width, height: contentImage.height)
        let extent = contentExtent ?? CGRect(origin: .zero, size: screenshotSize)
        let contentSize = extent.size
        let layout = AnnotationBackgroundLayout.make(contentSize: contentSize, screenshotSize: screenshotSize, settings: settings)
        let width = max(1, Int(ceil(layout.canvasSize.width)))
        let height = max(1, Int(ceil(layout.canvasSize.height)))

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

        let canvasRect = CGRect(x: 0, y: 0, width: width, height: height)
        context.interpolationQuality = .high
        drawBackground(settings.style, in: canvasRect, context: context)

        let borderWidth = settings.border.pixelThickness(for: screenshotSize)
        let imageRect = pixelAlignedImageRect(
            flipped(layout.imageRect, canvasHeight: CGFloat(height)),
            contentSize: contentSize,
            canvasSize: canvasRect.size,
            minimumInset: borderWidth
        )
        // `imageRect` is the whole content (y-up); the screenshot sits inside it.
        let screenshotRect = CGRect(
            x: imageRect.minX - extent.minX,
            y: imageRect.maxY + extent.minY - screenshotSize.height,
            width: screenshotSize.width,
            height: screenshotSize.height
        )
        let frameGeometry = AnnotationScreenshotFrameGeometry(
            imageRect: screenshotRect,
            cardRect: screenshotRect.insetBy(dx: -borderWidth, dy: -borderWidth),
            settings: settings
        )
        let projection = settings.camera.hasEffect ? AnnotationCameraGeometry.projection(
            sourceRect: canvasRect,
            imageRect: flipped(screenshotRect, canvasHeight: canvasRect.height),
            canvasSize: canvasRect.size,
            settings: settings.camera
        ) : nil
        let frost = settings.border.frostRadius(for: screenshotSize, background: settings.style)
        if frost > 0, let background = context.makeImage(),
           let blurred = AnnotationMockupEffectsRenderer.frostedBackground(
               background, radius: frost, colorSpace: colorSpace
           ) {
            context.saveGState()
            context.addPath(frostPath(frameGeometry, canvas: canvasRect, projection: projection))
            context.clip()
            context.setAlpha(settings.border.opacity)
            context.draw(blurred, in: canvasRect)
            context.restoreGState()
        }
        let clipPath = frameGeometry.imagePath
        let usesSceneBlur = settings.progressiveBlur.isActive
            && settings.progressiveBlur.edgeMode == .bleed
        let displayedImage = if settings.progressiveBlur.edgeMode == .clipped {
            try AnnotationMockupEffectsRenderer.progressiveBlur(
                contentImage,
                settings: settings.progressiveBlur,
                colorSpace: colorSpace
            )
        } else {
            contentImage
        }

        if let projection {
            // Perspective can bring pixels outside the original canvas back
            // into view. Keep the shadow's full falloff in the source bitmap;
            // clipping it here exposes a hard, transformed canvas edge.
            let casterRect = settings.border.isVisible && frameGeometry.borderWidth > 0
                ? frameGeometry.cardRect
                : frameGeometry.imageRect
            var foregroundBounds = canvasRect
            if let shadow = settings.shadowStyle.layer(
                strength: settings.shadow,
                referenceEdge: min(casterRect.width, casterRect.height)
            ) {
                let falloff = ceil(shadow.radius * 3) + 2
                let shadowBounds = casterRect
                    .offsetBy(dx: 0, dy: -shadow.yOffset)
                    .insetBy(dx: -falloff, dy: -falloff)
                foregroundBounds = foregroundBounds.union(shadowBounds).integral
            }
            guard let foregroundContext = CGContext(
                data: nil,
                width: Int(foregroundBounds.width),
                height: Int(foregroundBounds.height),
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                throw CocoaError(.fileWriteUnknown)
            }
            foregroundContext.translateBy(
                x: -foregroundBounds.minX,
                y: -foregroundBounds.minY
            )

            drawScreenshotFrameBacking(
                settings,
                geometry: frameGeometry,
                castsShadow: true,
                context: foregroundContext
            )
            drawImage(displayedImage, in: screenshotRect, clippedTo: clipPath, context: foregroundContext)
            try foregroundOverlay?(foregroundContext, layout, screenshotRect, clipPath)

            guard let foregroundImage = foregroundContext.makeImage() else {
                throw CocoaError(.fileWriteUnknown)
            }

            try AnnotationMockupEffectsRenderer.drawProjectedForeground(
                foregroundImage,
                sourceRect: flipped(foregroundBounds, canvasHeight: CGFloat(height)),
                projection: projection,
                canvasSize: canvasRect.size,
                colorSpace: colorSpace,
                into: context
            )
        } else {
            drawScreenshotFrameBacking(
                settings,
                geometry: frameGeometry,
                castsShadow: settings.isEnabled,
                context: context
            )
            drawImage(displayedImage, in: screenshotRect, clippedTo: clipPath, context: context)
            try foregroundOverlay?(context, layout, screenshotRect, clipPath)
        }

        if usesSceneBlur {
            guard let sceneImage = context.makeImage() else {
                throw CocoaError(.fileWriteUnknown)
            }
            context.clear(canvasRect)
            try AnnotationMockupEffectsRenderer.drawProgressivelyBlurredScene(
                sceneImage,
                canvasSize: canvasRect.size,
                colorSpace: colorSpace,
                progressiveBlurSettings: settings.progressiveBlur,
                into: context
            )
        }

        canvasOverlay?(context, layout, imageRect)

        guard let renderedImage = context.makeImage() else {
            throw CocoaError(.fileWriteUnknown)
        }
        return renderedImage
    }

    private static func drawImage(
        _ image: CGImage,
        in rect: CGRect,
        clippedTo path: CGPath,
        context: CGContext
    ) {
        context.saveGState()
        context.interpolationQuality = .none
        context.addPath(path)
        context.clip()
        context.draw(image, in: rect)
        context.restoreGState()
    }

    // Map the glass footprint into background space, leaving the wallpaper
    // stationary even when the foreground is tilted or panned.
    private static func frostPath(
        _ geometry: AnnotationScreenshotFrameGeometry, canvas: CGRect, projection: AnnotationCameraProjection?
    ) -> CGPath {
        guard let projection else { return geometry.cardPath }
        func project(_ point: CGPoint) -> CGPoint {
            let p = projection.project(CGPoint(x: point.x, y: canvas.height - point.y))
            return CGPoint(x: p.x, y: canvas.height - p.y)
        }
        let path = CGMutablePath()
        Path(geometry.cardPath).forEach { element in
            switch element {
            case .move(let p): path.move(to: project(p))
            case .line(let p): path.addLine(to: project(p))
            case .quadCurve(let p, let c): path.addQuadCurve(to: project(p), control: project(c))
            case .curve(let p, let a, let b):
                path.addCurve(to: project(p), control1: project(a), control2: project(b))
            case .closeSubpath: path.closeSubpath()
            }
        }
        return path
    }

    private static func drawScreenshotFrameBacking(
        _ settings: AnnotationBackgroundSettings,
        geometry: AnnotationScreenshotFrameGeometry,
        castsShadow: Bool,
        context: CGContext
    ) {
        if settings.border.isVisible, geometry.borderWidth > 0 {
            let border = settings.border
            let opacity = border.fillOpacity * min(max(border.frameColor.alpha, 0), 1)

            if castsShadow {
                drawShadow(
                    path: geometry.cardPath,
                    strength: settings.shadow,
                    style: settings.shadowStyle,
                    context: context
                )
            }
            context.saveGState()
            context.setFillColor(
                border.frameColor.nsColor.withAlphaComponent(opacity).cgColor
            )
            context.addPath(geometry.cardPath)
            context.fillPath()
            if border.style == .glass {
                drawGlassEdges(
                    width: geometry.borderWidth, card: geometry.cardPath, image: geometry.imagePath,
                    opacity: border.opacity, top: geometry.cardRect.maxY, in: context
                )
            }
            context.restoreGState()
        } else if castsShadow {
            drawShadow(
                path: geometry.imagePath,
                strength: settings.shadow,
                style: settings.shadowStyle,
                context: context
            )
        }
    }

    // Preview and export supply their own rounded paths and vertical axis.
    // The inner bezel stays dark as the tint fades. Only the outer lip
    // picks up the wallpaper, with a narrow reflection along its bevel.
    static func drawGlassEdges(
        width: CGFloat, card: CGPath, image: CGPath,
        opacity: CGFloat, top: CGFloat, in context: CGContext
    ) {
        context.saveGState()
        defer { context.restoreGState() }
        context.addPath(card)
        context.clip()

        let size = image.boundingBoxOfPath.size
        let edge = min(width * 0.075, min(size.width, size.height) * 0.003)
        let strength = min(max(opacity, 0), 1)
        let bezel = 1 - pow(1 - strength, 7)
        func stroke(_ path: CGPath, _ lineWidth: CGFloat, _ white: CGFloat, _ alpha: CGFloat) {
            context.setStrokeColor(gray: white, alpha: alpha)
            context.setLineWidth(lineWidth)
            context.addPath(path)
            context.strokePath()
        }

        // Overlapping strokes feather the transition over a fraction of the
        // frame width without blurring the screenshot or allocating a mask.
        stroke(image, width * 1.26, 0, 0.10 * bezel)
        stroke(image, width * 1.12, 0, 0.24 * bezel)
        stroke(image, width * 1.04, 0, 0.50 * bezel)
        stroke(image, width * 0.97, 0.035, 0.91 * bezel)
        stroke(image, edge * 3, 1, 0.018 * bezel)
        stroke(image, edge * 1.6, 1, 0.085 * bezel)

        // Dark keyline outside the reflection keeps it visible on pale fills.
        stroke(card, edge * 4, 0, 0.09 * bezel)
        stroke(card, edge, 0, 0.60 * bezel)
        context.addPath(card.copy(strokingWithWidth: edge * 3, lineCap: .butt, lineJoin: .miter, miterLimit: 4))
        context.addPath(card.copy(strokingWithWidth: edge, lineCap: .butt, lineJoin: .miter, miterLimit: 4))
        context.clip(using: .evenOdd)
        let colors = [0.42, 0.28, 0.12].map { CGColor(gray: 1, alpha: $0 * bezel) }
        if let light = CGGradient(colorsSpace: CGColorSpaceCreateDeviceGray(), colors: colors as CFArray, locations: nil) {
            let bounds = card.boundingBoxOfPath
            context.drawLinearGradient(
                light, start: CGPoint(x: bounds.minX, y: top),
                end: CGPoint(x: bounds.maxX, y: 2 * bounds.midY - top), options: []
            )
        }
    }

    static func drawWatermark(
        _ settings: AnnotationWatermarkSettings,
        in rect: CGRect,
        context: CGContext
    ) {
        let text = settings.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard settings.isVisible,
              !text.isEmpty,
              rect.width > 1,
              rect.height > 1 else {
            return
        }

        let rows = max(2, Int(round(settings.density)))
        let spacingY = rect.height / CGFloat(rows)
        let spacingX = max(1, spacingY * 2.2)
        let diagonal = hypot(rect.width, rect.height)
        let columnCount = max(2, Int(ceil(diagonal / spacingX)))
        let rowCount = max(2, Int(ceil(diagonal / spacingY)))
        let originX = rect.midX - CGFloat(columnCount) * spacingX / 2
        let originY = rect.midY - CGFloat(rowCount) * spacingY / 2

        let font = AnnotationWatermarkTypography.nsFont(size: settings.fontSize)
        let color = settings.color.nsColor.withAlphaComponent(min(0.75, max(0, settings.opacity)))
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color
        ]
        let attributedText = NSAttributedString(string: text, attributes: attributes)
        let measuredSize = attributedText.size()
        guard measuredSize.width > 0, measuredSize.height > 0 else { return }

        context.saveGState()
        context.clip(to: rect)
        context.translateBy(x: rect.midX, y: rect.midY)
        context.rotate(by: -settings.rotationDegrees * .pi / 180)
        context.translateBy(x: -rect.midX, y: -rect.midY)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        for row in 0...rowCount {
            for column in 0...columnCount {
                let center = CGPoint(
                    x: originX + CGFloat(column) * spacingX,
                    y: originY + CGFloat(row) * spacingY
                )
                attributedText.draw(
                    with: CGRect(
                        x: center.x - measuredSize.width / 2,
                        y: center.y - measuredSize.height / 2,
                        width: measuredSize.width,
                        height: measuredSize.height
                    ),
                    options: [.usesLineFragmentOrigin, .usesFontLeading]
                )
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        context.restoreGState()
    }

    private static func drawBackground(
        _ style: AnnotationBackgroundStyle,
        in rect: CGRect,
        context: CGContext
    ) {
        switch style {
        case .none:
            context.clear(rect)

        case .solid(let color):
            context.setFillColor(color.nsColor.cgColor)
            context.fill(rect)

        case .gradient(let gradient):
            let nsColors = gradient.colors.map(\.nsColor)
            let cgColors = nsColors.map(\.cgColor) as CFArray
            guard let cgGradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: cgColors,
                locations: nil
            ) else {
                context.setFillColor(nsColors.first?.cgColor ?? NSColor.black.cgColor)
                context.fill(rect)
                return
            }

            context.drawLinearGradient(
                cgGradient,
                start: cgPoint(for: gradient.startPoint, in: rect),
                end: cgPoint(for: gradient.endPoint, in: rect),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )

        case .customWallpaper(let wallpaper):
            drawCustomWallpaper(
                wallpaper,
                in: rect,
                context: context
            )
        }
    }

    private static func drawCustomWallpaper(
        _ wallpaper: AnnotationCustomWallpaper,
        in rect: CGRect,
        context: CGContext
    ) {
        guard let image = loadCGImageForAspectFill(at: wallpaper.url, fillSize: rect.size) else {
            drawMissingWallpaperFallback(in: rect, context: context)
            return
        }

        context.interpolationQuality = .high
        context.draw(image, in: aspectFillRect(
            imageSize: CGSize(width: image.width, height: image.height),
            fillRect: rect
        ))
    }

    private static func loadCGImageForAspectFill(at url: URL, fillSize: CGSize) -> CGImage? {
        // An export can outlive its editor; keep its current decode usable
        // until this call completes, even when the last window has closed.
        let lease = wallpaperCache.beginUse()
        defer { withExtendedLifetime(lease) {} }
        let generation = wallpaperCache.generation
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [
            kCGImageSourceShouldCache: false
        ] as CFDictionary) else {
            return nil
        }

        guard let sourceSize = imageSize(from: source),
              sourceSize.width > 0,
              sourceSize.height > 0,
              fillSize.width > 0,
              fillSize.height > 0 else {
            return CGImageSourceCreateImageAtIndex(source, 0, [
                kCGImageSourceShouldCache: false
            ] as CFDictionary)
        }

        let drawScale = max(fillSize.width / sourceSize.width, fillSize.height / sourceSize.height)
        let requiredMaxPixelSize = max(sourceSize.width, sourceSize.height) * drawScale
        // Bucket the decode size so settled previews and exports of similar
        // sizes share one cache entry instead of decoding near-duplicates.
        let bucketedMaxPixelSize = (requiredMaxPixelSize / 512).rounded(.up) * 512
        let cacheKey = AnnotationWallpaperPreviewCache.cacheID(
            for: url,
            maxPixelSize: bucketedMaxPixelSize
        )
        if let cached = wallpaperCache.image(for: cacheKey) {
            return cached
        }

        let options: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, Int(bucketedMaxPixelSize))
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }

        wallpaperCache.insert(image, for: cacheKey, generation: generation)
        return image
    }

    private static func imageSize(from source: CGImageSource) -> CGSize? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
              let height = properties[kCGImagePropertyPixelHeight] as? CGFloat else {
            return nil
        }

        return CGSize(width: width, height: height)
    }

    private static func aspectFillRect(imageSize: CGSize, fillRect: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, fillRect.width > 0, fillRect.height > 0 else {
            return fillRect
        }

        let scale = max(fillRect.width / imageSize.width, fillRect.height / imageSize.height)
        let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return CGRect(
            x: fillRect.midX - size.width / 2,
            y: fillRect.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
    }

    private static func drawMissingWallpaperFallback(in rect: CGRect, context: CGContext) {
        context.setFillColor(NSColor.black.cgColor)
        context.fill(rect)
        context.setStrokeColor(NSColor.white.withAlphaComponent(0.16).cgColor)
        context.setLineWidth(2)
        context.stroke(rect.insetBy(dx: 8, dy: 8))
    }

    /// Paints the shadow without laying any ink: the caster is parked just
    /// outside the clip and the shadow offset carries its spill back under the
    /// card, so no solid black ever reaches the bitmap. The card interior is
    /// then clipped away with its exact path. A clipped black caster left a
    /// dark antialiased fringe around rounded borders; clipping only the soft
    /// shadow leaves nothing darker than the shadow itself.
    private static func drawShadow(
        path: CGPath,
        strength: CGFloat,
        style: AnnotationShadowStyle,
        context: CGContext
    ) {
        let rect = path.boundingBoxOfPath
        guard let layer = style.layer(
            strength: strength,
            referenceEdge: min(rect.width, rect.height)
        ) else {
            return
        }

        context.saveGState()

        let clipBounds = context.boundingBoxOfClipPath
        let exterior = CGMutablePath()
        exterior.addRect(clipBounds)
        exterior.addPath(path)
        context.addPath(exterior)
        context.clip(using: .evenOdd)

        // Shadow offsets live in device space while paths follow the CTM. The
        // export contexts only ever translate, so both use the same units.
        let casterShift = ceil(rect.maxX - clipBounds.minX) + 1
        var parked = CGAffineTransform(translationX: -casterShift, y: 0)
        guard let caster = path.copy(using: &parked) else {
            context.restoreGState()
            return
        }

        context.setShadow(
            offset: CGSize(width: casterShift, height: -layer.yOffset),
            blur: layer.coreGraphicsBlur,
            color: NSColor.black.withAlphaComponent(layer.alpha).cgColor
        )
        context.setFillColor(NSColor.black.cgColor)
        context.addPath(caster)
        context.fillPath()

        context.restoreGState()
    }

    private static func flipped(_ rect: CGRect, canvasHeight: CGFloat) -> CGRect {
        CGRect(
            x: rect.minX,
            y: canvasHeight - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }

    private static func pixelAlignedImageRect(
        _ rect: CGRect,
        contentSize: CGSize,
        canvasSize: CGSize,
        minimumInset: CGFloat
    ) -> CGRect {
        let width = min(contentSize.width, canvasSize.width)
        let height = min(contentSize.height, canvasSize.height)
        let inset = max(0, minimumInset)
        let minX = min(inset, max(0, canvasSize.width - width))
        let minY = min(inset, max(0, canvasSize.height - height))
        let maxX = max(minX, canvasSize.width - width - inset)
        let maxY = max(minY, canvasSize.height - height - inset)
        let x = min(max(minX, rect.minX.rounded()), maxX)
        let y = min(max(minY, rect.minY.rounded()), maxY)

        return CGRect(x: x, y: y, width: width, height: height)
    }

    private static func cgPoint(for unitPoint: UnitPoint, in rect: CGRect) -> CGPoint {
        CGPoint(
            x: rect.minX + unitPoint.x * rect.width,
            y: rect.minY + (1 - unitPoint.y) * rect.height
        )
    }
}
