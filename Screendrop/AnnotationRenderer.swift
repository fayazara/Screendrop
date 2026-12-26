//
//  AnnotationRenderer.swift
//  Screendrop
//

import AppKit
import ImageIO
import UniformTypeIdentifiers

nonisolated enum AnnotationRenderer {
    /// Off-main variants: large exports (full-resolution compose + Core Image
    /// blur) are slow enough to beachball the UI, and the whole render graph
    /// is nonisolated, so hop to a background thread and await the result.
    ///
    /// `sourceCrop` is the part of the source, in its pixels, the shapes lie on.
    static func renderInBackground(
        sourceURL: URL,
        sourceCrop: CGRect? = nil,
        shapes: [AnnoShape],
        bindings: [ArrowBinding],
        backgroundSettings: AnnotationBackgroundSettings = AnnotationBackgroundSettings(),
        destinationURL: URL,
        contentType: UTType
    ) async throws {
        try await Task.detached(priority: .userInitiated) {
            try render(
                sourceURL: sourceURL,
                sourceCrop: sourceCrop,
                shapes: shapes,
                bindings: bindings,
                backgroundSettings: backgroundSettings,
                destinationURL: destinationURL,
                contentType: contentType
            )
        }.value
    }

    static func renderToTemporaryFileInBackground(
        sourceURL: URL,
        sourceCrop: CGRect? = nil,
        shapes: [AnnoShape],
        bindings: [ArrowBinding],
        backgroundSettings: AnnotationBackgroundSettings = AnnotationBackgroundSettings()
    ) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            try renderToTemporaryFile(
                sourceURL: sourceURL,
                sourceCrop: sourceCrop,
                shapes: shapes,
                bindings: bindings,
                backgroundSettings: backgroundSettings
            )
        }.value
    }

    nonisolated static func renderToTemporaryFile(
        sourceURL: URL,
        sourceCrop: CGRect? = nil,
        shapes: [AnnoShape],
        bindings: [ArrowBinding],
        backgroundSettings: AnnotationBackgroundSettings = AnnotationBackgroundSettings()
    ) throws -> URL {
        let destinationURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("Screendrop_Annotated_\(UUID().uuidString.prefix(6)).png")
        try render(
            sourceURL: sourceURL,
            sourceCrop: sourceCrop,
            shapes: shapes,
            bindings: bindings,
            backgroundSettings: backgroundSettings,
            destinationURL: destinationURL,
            contentType: .png
        )
        return destinationURL
    }

    nonisolated static func render(
        sourceURL: URL,
        sourceCrop: CGRect? = nil,
        shapes: [AnnoShape],
        bindings: [ArrowBinding],
        backgroundSettings: AnnotationBackgroundSettings = AnnotationBackgroundSettings(),
        destinationURL: URL,
        contentType: UTType
    ) throws {
        defer { clearRenderCaches() }

        try autoreleasepool {
            let renderedImage = try composedImage(
                sourceURL: sourceURL,
                sourceCrop: sourceCrop,
                shapes: shapes,
                bindings: bindings,
                backgroundSettings: backgroundSettings
            )

            // Keep the capture's DPI: the background grows the canvas, not its pixel density.
            var options = ImageResolutionMetadata.properties(of: sourceURL)
            if contentType != .png {
                options[kCGImageDestinationLossyCompressionQuality] = ScreendropPreferences.compressionQuality
            }

            // A failed save must not cost the file it was replacing.
            try FileReplacement.write(to: destinationURL) { staging in
                guard let destination = CGImageDestinationCreateWithURL(
                    staging as CFURL,
                    contentType.identifier as CFString,
                    1,
                    nil
                ) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                CGImageDestinationAddImage(destination, renderedImage, options as CFDictionary)
                guard CGImageDestinationFinalize(destination) else {
                    throw CocoaError(.fileWriteUnknown)
                }
            }
        }
    }

    /// What `render` would write, as an image and off the main actor.
    @concurrent nonisolated static func renderImageInBackground(
        sourceURL: URL,
        sourceCrop: CGRect? = nil,
        shapes: [AnnoShape],
        bindings: [ArrowBinding],
        backgroundSettings: AnnotationBackgroundSettings
    ) async throws -> CGImage {
        defer { clearRenderCaches() }

        return try autoreleasepool {
            try composedImage(
                sourceURL: sourceURL,
                sourceCrop: sourceCrop,
                shapes: shapes,
                bindings: bindings,
                backgroundSettings: backgroundSettings
            )
        }
    }

    nonisolated private static func clearRenderCaches() {
        AnnotationMockupEffectsRenderer.clearCaches()
        AnnoShapeDrawing.clearCaches()
    }

    nonisolated private static func composedImage(
        sourceURL: URL,
        sourceCrop: CGRect?,
        shapes: [AnnoShape],
        bindings: [ArrowBinding],
        backgroundSettings: AnnotationBackgroundSettings
    ) throws -> CGImage {
        let sourceImage = try loadSourceImage(sourceURL: sourceURL, crop: sourceCrop)
        // Keep the screenshot's own (typically Display P3) color space so
        // wide-gamut colors survive the export instead of being pulled
        // down to device RGB. Previews already render this way.
        let colorSpace = exportColorSpace(for: sourceImage)
        if backgroundSettings.hasRenderableContent {
            return try AnnotationBackgroundRenderer.compose(
                contentImage: sourceImage,
                settings: backgroundSettings,
                colorSpace: colorSpace,
                foregroundOverlay: { context, layout, imageRect, imageClipPath in
                    drawAnnotations(
                        shapes,
                        bindings: bindings,
                        in: imageRect,
                        pageSize: CGSize(width: sourceImage.width, height: sourceImage.height),
                        context: context,
                        colorSpace: colorSpace,
                        highlightClipPath: imageClipPath
                    )
                },
                canvasOverlay: { context, layout, _ in
                    AnnotationBackgroundRenderer.drawWatermark(
                        backgroundSettings.watermark,
                        in: CGRect(origin: .zero, size: layout.canvasSize),
                        context: context
                    )
                }
            )
        } else {
            return try renderAnnotatedImage(
                sourceImage, shapes: shapes, bindings: bindings, colorSpace: colorSpace
            )
        }
    }

    nonisolated private static func loadSourceImage(sourceURL: URL, crop: CGRect?) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(
            sourceURL as CFURL,
            [kCGImageSourceShouldCache: false] as CFDictionary
        ),
              let cgImage = CGImageSourceCreateImageAtIndex(
                source,
                0,
                [kCGImageSourceShouldCache: false] as CFDictionary
              ) else {
            throw CocoaError(.fileReadCorruptFile)
        }

        guard let crop else { return cgImage }
        guard let cropped = cgImage.cropping(to: crop) else { throw CocoaError(.fileReadCorruptFile) }
        return cropped
    }

    nonisolated static func exportColorSpace(for image: CGImage) -> CGColorSpace {
        // Fall back to device RGB unless the source space can actually back
        // the 8-bit premultiplied contexts the render pipeline creates -
        // otherwise an exotic embedded profile would fail the whole export.
        guard let colorSpace = image.colorSpace,
              colorSpace.model == .rgb,
              CGContext(
                data: nil,
                width: 1,
                height: 1,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) != nil else {
            return CGColorSpaceCreateDeviceRGB()
        }
        return colorSpace
    }

    nonisolated private static func renderAnnotatedImage(
        _ cgImage: CGImage,
        shapes: [AnnoShape],
        bindings: [ArrowBinding],
        colorSpace: CGColorSpace
    ) throws -> CGImage {
        let width = cgImage.width
        let height = cgImage.height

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

        let fullRect = CGRect(x: 0, y: 0, width: width, height: height)
        context.draw(cgImage, in: fullRect)
        drawAnnotations(
            shapes,
            bindings: bindings,
            in: fullRect,
            pageSize: fullRect.size,
            context: context,
            colorSpace: colorSpace,
            highlightClipPath: nil
        )

        guard let renderedImage = context.makeImage() else {
            throw CocoaError(.fileWriteUnknown)
        }

        return renderedImage
    }

    /// Draw the annotations over an already-composed context.
    ///
    /// `imageRect` is where the screenshot sits in the context; page space is the screenshot's own
    /// pixel space, so the transform between them is the only thing that differs from the canvas.
    nonisolated static func drawAnnotations(
        _ shapes: [AnnoShape],
        bindings: [ArrowBinding],
        in imageRect: CGRect,
        pageSize: CGSize,
        context: CGContext,
        colorSpace: CGColorSpace,
        highlightClipPath: CGPath?
    ) {
        guard !shapes.isEmpty else { return }

        let document = AnnoDocument()
        document.restore(AnnoDocument.Snapshot(shapes: shapes, bindings: bindings))
        drawAnnotations(
            document, in: imageRect, pageSize: pageSize,
            context: context, highlightClipPath: highlightClipPath
        )
    }

    nonisolated static func drawAnnotations(
        _ document: AnnoDocument,
        in imageRect: CGRect,
        pageSize: CGSize,
        context: CGContext,
        highlightClipPath: CGPath?
    ) {
        // Page space is the screenshot's own pixels; `imageRect` is where those pixels ended up in
        // this context, which is smaller than page space whenever the render is downscaled (the
        // editor's live scene does exactly that).
        guard pageSize.width > 0, pageSize.height > 0 else { return }
        let scale = imageRect.width / pageSize.width

        // Page space is y-down from the image's top-left; the bitmap is y-up. One reflecting
        // transform carries the whole engine across, rather than flipping the context globally and
        // having to un-flip every image and glyph run inside it.
        let transform = CGAffineTransform(
            a: scale, b: 0, c: 0, d: -scale,
            tx: imageRect.minX, ty: imageRect.maxY
        )

        let target = AnnoShapeDrawing.Target(
            transform: transform,
            pageSize: pageSize,
            samplesPerPageUnit: scale,
            // What has been composed so far, so a blur picks up the background behind a transparent
            // screenshot as well as the screenshot itself.
            sample: { pixels(under: $0, in: context) },
            samplableRect: context.convertToUserSpace(
                CGRect(x: 0, y: 0, width: context.width, height: context.height)
            ),
            spotlightClip: highlightClipPath,
            isFlippedContext: false
        )

        AnnoShapeDrawing.draw(document, in: context, target: target)
    }

    /// Copies just the pixels under `rect` (user space) out of a bitmap context. Snapshotting the
    /// whole canvas instead costs a full copy of it for every redaction.
    nonisolated private static func pixels(under rect: CGRect, in context: CGContext) -> CGImage? {
        let device = context.convertToDeviceSpace(rect).integral
            .intersection(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        guard device.width >= 1, device.height >= 1,
              let source = { context.flush(); return context.data }(),
              let colorSpace = context.colorSpace,
              let copy = CGContext(
                data: nil,
                width: Int(device.width),
                height: Int(device.height),
                bitsPerComponent: context.bitsPerComponent,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: context.bitmapInfo.rawValue
              ),
              let destination = copy.data else { return nil }
        let bytesPerPixel = context.bitsPerPixel / 8
        // Device space is y-up; the first row in memory is the top one.
        let firstRow = context.height - Int(device.maxY)
        for row in 0..<Int(device.height) {
            memcpy(
                destination + row * copy.bytesPerRow,
                source + (firstRow + row) * context.bytesPerRow + Int(device.minX) * bytesPerPixel,
                Int(device.width) * bytesPerPixel
            )
        }
        return copy.makeImage()
    }
}
