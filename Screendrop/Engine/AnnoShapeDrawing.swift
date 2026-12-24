import AppKit
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// Draws a document's shapes into a `CGContext`.
///
/// The canvas and the exporter both come through here, differing only in the transform they pass
/// and the resolution of the screenshot they hand over - which is what makes the preview a true
/// reduction of the export rather than a second implementation that happens to agree.
///
/// Three passes, in this order:
///  1. Redactions that affect only the screenshot.
///  2. The spotlight: one dimming layer over the image with a hole punched per highlight shape.
///  3. Other shapes in z-order, applying each remaining redaction after its last overlapping image.
enum AnnoShapeDrawing {
    /// Everything a draw needs to know about where the page sits and what it is drawn over.
    struct Target {
        /// Page space -> context space.
        var transform: CGAffineTransform
        /// The image's extent in page units.
        var pageSize: CGSize
        /// The pixels currently under a context-space rect, for redactions to process.
        ///
        /// A closure rather than an image because the two callers sample different things: the
        /// canvas hands back a crop of the screenshot, while the exporter snapshots the composed
        /// context so a blur picks up the background behind a transparent screenshot too.
        var sample: ((CGRect) -> CGImage?)?
        /// Clip applied to the spotlight layer, so it follows a rounded screenshot frame.
        var spotlightClip: CGPath?
        /// True for the canvas, whose `NSView` is flipped, false for the export bitmap. Core
        /// Graphics lays an image into the rect it is given the same way up either way, so the
        /// flipped case has to invert it back.
        var isFlippedContext = false
        var redactionPreviewCache: AnnoRedactionPreviewCache? = nil
        var previewSource: CGImage? = nil

        var pageRect: CGRect { CGRect(origin: .zero, size: pageSize) }
    }

    nonisolated(unsafe) private static let ciContext = CIContext(options: [.cacheIntermediates: false])

    nonisolated static func clearCaches() { ciContext.clearCaches() }

    static func draw(
        _ document: AnnoDocument,
        in context: CGContext,
        target: Target,
        skipping skipped: Set<AnnoShapeID> = []
    ) throws {
        let shapes = document.shapes.filter { !skipped.contains($0.id) }

        let layers = shapes.filter { !$0.isRedaction && !$0.isHighlight }
        var deferred: [Int: [AnnoShape]] = [:]
        for shape in shapes where shape.isRedaction {
            if let bounds = document.pageBounds(shape.id),
               let index = layers.lastIndex(where: {
                   $0.isImage && document.pageBounds($0.id)?.cgRect.intersects(bounds.cgRect) == true
               }) {
                deferred[index, default: []].append(shape)
            } else {
                drawRedaction(shape, document: document, in: context, target: target)
            }
        }

        drawSpotlight(shapes.filter { $0.isHighlight }, in: context, target: target)

        for (index, shape) in layers.enumerated() {
            try drawShape(shape, document: document, in: context, target: target)
            guard let masks = deferred[index] else { continue }
            var composite = target
            if target.isFlippedContext {
                // The screenshot cache knows nothing about moved or replaced image layers.
                composite.redactionPreviewCache = nil
                composite.sample = { rect in
                    previewComposite(in: rect, layers: layers[...index], document: document, target: target)
                }
            }
            for mask in masks {
                drawRedaction(mask, document: document, in: context, target: composite)
            }
        }
    }

    /// The editor's transparent overlay can't snapshot the screenshot beneath it. Rebuild just
    /// the requested region in a y-up bitmap; export samples the live bitmap directly.
    private static func previewComposite(
        in rect: CGRect, layers: ArraySlice<AnnoShape>, document: AnnoDocument, target: Target
    ) -> CGImage? {
        guard let source = target.previewSource else { return nil }
        let frame = target.pageRect.applying(target.transform)
        guard frame.width > 0 else { return nil }
        let scale = CGFloat(source.width) / frame.width
        let width = ceil(rect.width * scale), height = ceil(rect.height * scale)
        guard let bitmap = CGContext(
            data: nil, width: Int(width), height: Int(height), bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        let viewToBitmap = CGAffineTransform(scaleX: width / rect.width, y: -height / rect.height)
            .translatedBy(x: -rect.minX, y: -rect.maxY)
        bitmap.draw(source, in: frame.applying(viewToBitmap))
        var local = target
        local.transform = target.transform.concatenating(viewToBitmap)
        local.isFlippedContext = false
        do {
            for layer in layers {
                try drawShape(layer, document: document, in: bitmap, target: local)
            }
        } catch {
            return nil
        }
        return bitmap.makeImage()
    }

    // MARK: - One shape

    static func drawShape(
        _ shape: AnnoShape,
        document: AnnoDocument,
        in context: CGContext,
        target: Target
    ) throws {
        let elements = document.renderElements(shape.id)
        guard !elements.isEmpty else { return }

        context.saveGState()
        defer { context.restoreGState() }
        context.concatenate(shape.pageTransform.cgAffineTransform.concatenating(target.transform))
        if shape.opacity < 1 { context.setAlpha(shape.opacity) }

        for element in elements {
            switch element.content {
            case let .path(path), let .glyphs(path):
                if let fill = element.fill {
                    context.addPath(path)
                    context.setFillColor(fill.cgColor)
                    context.fillPath(using: element.usesEvenOddFill ? .evenOdd : .winding)
                }
                if let stroke = element.stroke {
                    context.addPath(path)
                    context.setStrokeColor(stroke.cgColor)
                    context.setLineWidth(element.strokeWidth)
                    context.setLineCap(.round)
                    context.setLineJoin(.round)
                    if element.dashes.isEmpty {
                        context.setLineDash(phase: 0, lengths: [])
                    } else {
                        context.setLineDash(phase: element.dashPhase, lengths: element.dashes)
                    }
                    context.strokePath()
                    context.setLineDash(phase: 0, lengths: [])
                }
            case let .numbered(props):
                drawNumbered(props, in: context)
            case let .pointer(props):
                drawPointer(props, in: context)
            case let .image(props):
                try drawImage(props, in: context)
            case .redaction, .spotlight:
                // Handled by their own passes, which need the screenshot underneath.
                break
            }
        }
    }

    // MARK: - Pasted image

    private static func drawImage(_ props: ImageProps, in context: CGContext) throws {
        guard let image = AnnoImageCache.image(for: props) else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [
                NSLocalizedDescriptionKey: "A pasted image could not be decoded. Paste it again before exporting."
            ])
        }
        // Local space is y-down for the canvas and the export alike, while Core Graphics lays an
        // image out y-up, so flip it within its own rect.
        context.saveGState()
        context.interpolationQuality = .high
        context.translateBy(x: 0, y: props.h)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(x: 0, y: 0, width: props.w, height: props.h))
        context.restoreGState()
    }

    // MARK: - Numbered callout

    private static func drawNumbered(_ props: NumberedProps, in context: CGContext) {
        let rect = CGRect(x: 0, y: 0, width: props.diameter, height: props.diameter)
        let outlineWidth = Swift.max(1, props.diameter * 0.055)

        context.setFillColor(props.swatch.nsColor.cgColor)
        context.fillEllipse(in: rect)
        context.setStrokeColor(props.swatch.numberedCircleOutlineNSColor.cgColor)
        context.setLineWidth(outlineWidth)
        context.strokeEllipse(in: rect.insetBy(dx: outlineWidth / 2, dy: outlineWidth / 2))

        // The digits go through the same glyph-outline path text uses, so a rotated callout's
        // number rotates with it and needs no flipped graphics context.
        let text = String(props.value)
        var textProps = TextProps()
        textProps.text = text
        textProps.swatch = props.swatch
        textProps.fontSize = props.diameter * numberedFontScale(digits: text.count)
        textProps.fontFamily = .pro
        textProps.isBold = true
        textProps.align = .start

        let path = TextMeasure.glyphPath(textProps)
        let glyphBounds = path.boundingBoxOfPath
        var transform = CGAffineTransform(
            // Centre the visible outlines rather than their TextKit line box. The line box carries
            // asymmetric ascent/descent padding, which makes digits appear slightly low.
            translationX: props.diameter / 2 - glyphBounds.midX,
            y: props.diameter / 2 - glyphBounds.midY
        )
        guard let positioned = path.copy(using: &transform) else { return }
        context.addPath(positioned)
        context.setFillColor(props.swatch.numberedCircleTextNSColor.cgColor)
        context.fillPath(using: .winding)
    }

    private static func numberedFontScale(digits: Int) -> Double {
        if digits <= 2 { return 0.54 }
        if digits == 3 { return 0.44 }
        return 0.34
    }

    // MARK: - Pointer

    private static func drawPointer(_ props: PointerProps, in context: CGContext) {
        let art = AnnoPointerArtwork.art(for: props.style)
        let size = props.size
        guard size.width > 0, size.height > 0 else { return }
        // Local space runs y-down on the canvas and in the export alike, and Core Graphics lays an
        // image in bottom-up, so it is turned the right way up inside the box.
        context.saveGState()
        context.interpolationQuality = .high
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        context.draw(art.image, in: CGRect(origin: .zero, size: size))
        context.restoreGState()
    }

    // MARK: - Spotlight

    private static func drawSpotlight(_ shapes: [AnnoShape], in context: CGContext, target: Target) {
        guard !shapes.isEmpty else { return }

        context.saveGState()
        if let clip = target.spotlightClip {
            context.addPath(clip)
            context.clip()
        } else {
            context.clip(to: target.pageRect.applying(target.transform))
        }

        context.beginTransparencyLayer(auxiliaryInfo: nil)
        context.setBlendMode(.normal)
        context.setFillColor(
            NSColor.black.withAlphaComponent(AnnotationHighlightMetrics.overlayOpacity).cgColor
        )
        context.fill(target.pageRect.applying(target.transform))

        context.saveGState()
        context.setBlendMode(.clear)
        for shape in shapes {
            guard case let .highlight(props) = shape.kind else { continue }
            var transform = shape.pageTransform.cgAffineTransform.concatenating(target.transform)
            // Built with the transform baked in, so a rotated highlight punches a rotated hole.
            context.addPath(CGPath(
                rect: CGRect(x: 0, y: 0, width: props.w, height: props.h),
                transform: &transform
            ))
            context.fillPath()
        }
        context.restoreGState()

        context.endTransparencyLayer()
        context.restoreGState()
    }

    // MARK: - Redaction

    private static func drawRedaction(
        _ shape: AnnoShape,
        document: AnnoDocument,
        in context: CGContext,
        target: Target
    ) {
        guard case let .redaction(props) = shape.kind, let sample = target.sample else { return }

        // Sample the axis-aligned bounding box in context space, process it upright, then lay it
        // back down clipped to the shape's own rotated rect. A rotated blur then blurs the pixels
        // it actually covers rather than smearing along the screen axes.
        let localRect = CGRect(x: 0, y: 0, width: props.w, height: props.h)
        let full = shape.pageTransform.cgAffineTransform.concatenating(target.transform)
        let contextBounds = localRect.applying(full).integral
        guard contextBounds.width >= 1, contextBounds.height >= 1 else { return }

        let render = {
            guard let sampled = sample(contextBounds) else { return nil as CGImage? }
            return autoreleasepool {
                switch props.kind {
                case .blur: blurred(sampled, density: props.density)
                case .pixelate: pixelated(sampled, density: props.density)
                }
            }
        }
        let processed: CGImage?
        if let cache = target.redactionPreviewCache {
            processed = cache.image(kind: props.kind.rawValue, density: props.density, bounds: contextBounds, render: render)
        } else {
            processed = render()
        }
        context.saveGState()
        defer { context.restoreGState() }
        context.concatenate(full)
        context.clip(to: localRect)
        guard let processed else {
            // Never leave the original pixels visible if sampling or filtering failed.
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fill(localRect)
            return
        }
        // Back to context space, where the sampled rect is axis-aligned.
        context.concatenate(full.inverted())
        context.interpolationQuality = props.kind == .pixelate ? .none : .high
        if target.isFlippedContext {
            context.translateBy(x: 0, y: contextBounds.midY)
            context.scaleBy(x: 1, y: -1)
            context.translateBy(x: 0, y: -contextBounds.midY)
        }
        // Replace the original pixels even when filtering a partially transparent image.
        context.setBlendMode(.copy)
        context.draw(processed, in: contextBounds)
    }

    private static func blurred(_ image: CGImage, density: Double) -> CGImage? {
        let input = CIImage(cgImage: image)
        let filter = CIFilter.gaussianBlur()
        filter.inputImage = input.clampedToExtent()
        filter.radius = Float(RedactionImageProcessor.blurRadius(for: CGFloat(density)))
        guard let output = filter.outputImage else { return nil }
        return ciContext.createCGImage(output, from: input.extent)
    }

    private static func pixelated(_ image: CGImage, density: Double) -> CGImage? {
        let block = RedactionImageProcessor.pixelBlockSize(for: CGFloat(density))
        let lowWidth = Swift.max(1, Int(CGFloat(image.width) / block))
        let lowHeight = Swift.max(1, Int(CGFloat(image.height) / block))
        guard let low = CGContext(
            data: nil,
            width: lowWidth,
            height: lowHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        low.interpolationQuality = .medium
        low.draw(image, in: CGRect(x: 0, y: 0, width: lowWidth, height: lowHeight))
        return low.makeImage()
    }
}
