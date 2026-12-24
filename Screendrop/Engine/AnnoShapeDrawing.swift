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
///  1. Redactions, which transform screenshot pixels and so must sit under everything.
///  2. The spotlight: one dimming layer over the image with a hole punched per highlight shape.
///  3. Every other shape, in z-order.
nonisolated enum AnnoShapeDrawing {
    /// Everything a draw needs to know about where the page sits and what it is drawn over.
    struct Target {
        /// Page space -> context space.
        var transform: CGAffineTransform
        /// The image's extent in page units.
        var pageSize: CGSize
        /// Pixels in a sample per page unit. A redaction's strength is set in the screenshot's own
        /// pixels, so a downscaled preview has to blur by proportionally less to look the same.
        var samplesPerPageUnit: CGFloat = 1
        /// The pixels currently under a context-space rect, for redactions to process.
        ///
        /// A closure rather than an image because the two callers sample different things: the
        /// canvas hands back a crop of the screenshot, while the exporter snapshots the composed
        /// context so a blur picks up the background behind a transparent screenshot too.
        var sample: ((CGRect) -> CGImage?)?
        /// Where there is anything to sample, in context space. A redaction can hang over the edge
        /// of it; only the part inside is processed, and is laid back exactly where it came from.
        var samplableRect: CGRect = .infinite
        /// Clip applied to the spotlight layer, so it follows a rounded screenshot frame.
        var spotlightClip: CGPath?
        /// True for the canvas, whose `NSView` is flipped, false for the export bitmap. Core
        /// Graphics lays an image into the rect it is given the same way up either way, so the
        /// flipped case has to invert it back.
        var isFlippedContext = false
        var redactionPreviewCache: AnnoRedactionPreviewCache? = nil

        var pageRect: CGRect { CGRect(origin: .zero, size: pageSize) }
    }

    private static let ciContext = CIContext(options: [.cacheIntermediates: false])

    nonisolated static func clearCaches() { ciContext.clearCaches() }

    /// One step of the painting. Each only adds to what is under it, so a run of them can be
    /// drawn apart from the rest and laid on top.
    enum Step {
        case redaction(AnnoShape)
        /// All the highlights, which share one dimming layer.
        case spotlight([AnnoShape])
        case shape(AnnoShape)

        var shapes: [AnnoShape] {
            switch self {
            case let .redaction(shape), let .shape(shape): [shape]
            case let .spotlight(shapes): shapes
            }
        }
    }

    /// The document as it is painted, bottom to top.
    static func steps(_ document: AnnoDocument, skipping skipped: AnnoShapeID? = nil) -> [Step] {
        let shapes = document.shapes.filter { $0.id != skipped }
        let highlights = shapes.filter(\.isHighlight)
        return shapes.filter(\.isRedaction).map(Step.redaction)
            + (highlights.isEmpty ? [] : [.spotlight(highlights)])
            + shapes.filter { !$0.isRedaction && !$0.isHighlight }.map(Step.shape)
    }

    static func draw(_ document: AnnoDocument, in context: CGContext, target: Target) {
        draw(steps(document)[...], of: document, in: context, target: target)
    }

    static func draw(_ steps: ArraySlice<Step>, of document: AnnoDocument, in context: CGContext, target: Target) {
        for step in steps {
            switch step {
            case let .redaction(shape): drawRedaction(shape, document: document, in: context, target: target)
            case let .spotlight(shapes): drawSpotlight(shapes, in: context, target: target)
            case let .shape(shape): drawShape(shape, document: document, in: context, target: target)
            }
        }
    }

    // MARK: - One shape

    static func drawShape(
        _ shape: AnnoShape,
        document: AnnoDocument,
        in context: CGContext,
        target: Target
    ) {
        let elements = document.renderElements(shape.id)
        guard !elements.isEmpty else { return }

        context.saveGState()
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
            case .redaction, .spotlight:
                // Handled by their own passes, which need the screenshot underneath.
                break
            }
        }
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
        let contextBounds = localRect.applying(full).integral.intersection(target.samplableRect)
        guard contextBounds.width >= 1, contextBounds.height >= 1 else { return }

        // A blur keeps no detail, so there is no use for more pixels than it is drawn with.
        let drawnWidth = contextBounds.width * hypot(context.ctm.a, context.ctm.b)
        let render = { () -> CGImage? in
            guard let sampled = sample(contextBounds) else { return nil }
            return autoreleasepool {
                switch props.kind {
                case .blur: blurred(
                    sampled, density: props.density, scale: target.samplesPerPageUnit, drawnWidth: drawnWidth
                )
                case .pixelate: pixelated(sampled, density: props.density, scale: target.samplesPerPageUnit)
                }
            }
        }
        let processed: CGImage?
        if let cache = target.redactionPreviewCache {
            processed = cache.image(kind: props.kind.rawValue, density: props.density, bounds: contextBounds, render: render)
        } else {
            processed = render()
        }
        guard let processed else { return }

        context.saveGState()
        context.concatenate(full)
        context.clip(to: localRect)
        // Back to context space, where the sampled rect is axis-aligned.
        context.concatenate(full.inverted())
        context.interpolationQuality = props.kind == .pixelate ? .none : .high
        if target.isFlippedContext {
            context.translateBy(x: 0, y: contextBounds.midY)
            context.scaleBy(x: 1, y: -1)
            context.translateBy(x: 0, y: -contextBounds.midY)
        }
        context.draw(processed, in: contextBounds)
        context.restoreGState()
    }

    private static func blurred(
        _ image: CGImage, density: Double, scale: CGFloat, drawnWidth: CGFloat
    ) -> CGImage? {
        let input = CIImage(cgImage: image)
        let filter = CIFilter.gaussianBlur()
        filter.inputImage = input.clampedToExtent()
        filter.radius = Float(RedactionStrength.blurRadius(for: CGFloat(density)) * scale)
        guard let output = filter.outputImage?.cropped(to: input.extent) else { return nil }
        // Scaling down here costs next to nothing; Core Graphics takes longer over it than the
        // blur itself, for every step of a drag.
        let reduction = drawnWidth / input.extent.width
        guard reduction < 0.9 else { return ciContext.createCGImage(output, from: input.extent) }
        let width = (input.extent.width * reduction).rounded(.up)
        let height = (input.extent.height * reduction).rounded(.up)
        let small = output.clampedToExtent().transformed(by: CGAffineTransform(
            scaleX: width / input.extent.width, y: height / input.extent.height
        ))
        return ciContext.createCGImage(small, from: CGRect(x: 0, y: 0, width: width, height: height))
    }

    private static func pixelated(_ image: CGImage, density: Double, scale: CGFloat) -> CGImage? {
        let block = Swift.max(1, RedactionStrength.pixelBlockSize(for: CGFloat(density)) * scale)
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
