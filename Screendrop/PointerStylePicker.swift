//
//  PointerStylePicker.swift
//  Screendrop
//
//  The pointer picker Studio and the screenshot editor share.
//

import AppKit
import ImageIO
import SwiftUI

/// Every pointer in one track, like the other choices in the panel. Each
/// keeps its size relative to the others, so they compare like the result,
/// and sits centered by what it draws: the macOS arrow's image is mostly
/// empty padding.
struct PointerStylePicker<Style: Hashable>: View {
    let options: [Style]
    @Binding var selection: Style
    let title: (Style) -> String
    /// Anything else that changes the artwork, such as inverted colors, so
    /// each look is drawn once.
    var variant: AnyHashable = 0
    let artwork: (Style) -> PointerArtwork?

    init(
        options: [Style],
        selection: Binding<Style>,
        title: @escaping (Style) -> String,
        variant: AnyHashable = 0,
        artwork: @escaping (Style) -> PointerArtwork?
    ) {
        self.options = options
        self._selection = selection
        self.title = title
        self.variant = variant
        self.artwork = artwork
    }

    var body: some View {
        InspectorSegmented(
            options: options,
            isSelected: { $0 == selection },
            onTap: { selection = $0 },
            label: { style in
                preview(style)
                    .frame(width: PointerStylePreviews.tileSide, height: PointerStylePreviews.tileSide)
                    .help(title(style))
                    .accessibilityLabel(title(style))
            }
        )
    }

    private func preview(_ style: Style) -> some View {
        GeometryReader { proxy in
            if let preview = PointerStylePreviews.preview(
                for: [AnyHashable(style), variant],
                artwork: { artwork(style) }
            ) {
                let scale = proxy.size.width / 40
                let size = CGSize(width: preview.size.width * scale, height: preview.size.height * scale)
                Image(nsImage: preview.image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: size.width, height: size.height)
                    .offset(
                        x: proxy.size.width / 2 - preview.glyph.midX * size.width,
                        y: proxy.size.height / 2 - preview.glyph.midY * size.height
                    )
            }
        }
    }
}

/// The tiles' images, drawn once per look.
@MainActor
private enum PointerStylePreviews {
    struct Preview {
        var image: NSImage
        var size: CGSize
        /// The drawn part of the image, as fractions of its size.
        var glyph: CGRect
    }

    private static var previews: [[AnyHashable]: Preview] = [:]

    static func preview(for key: [AnyHashable], artwork: () -> PointerArtwork?) -> Preview? {
        if let preview = previews[key] { return preview }
        guard let artwork = artwork(), let image = NSImage(data: artwork.imageData) else { return nil }
        let size = CGSize(width: artwork.referenceSize.width, height: artwork.referenceSize.height)
        let preview = Preview(
            image: downsampled(artwork.imageData, toPoints: size) ?? image,
            size: size,
            glyph: opaqueBounds(of: image)
        )
        previews[key] = preview
        return preview
    }

    /// The tiles show each pointer at about a twentieth of its artwork's
    /// pixels. Shrunk that far on the fly the edges come out jagged and
    /// broken, so each is resampled once, smoothly, to its tile size.
    static let tileSide: CGFloat = 26

    private static func downsampled(_ data: Data, toPoints size: CGSize) -> NSImage? {
        let points = CGSize(width: size.width * tileSide / 40, height: size.height * tileSide / 40)
        let pixels = max(points.width, points.height) * 3
        guard pixels >= 1,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: Int(pixels.rounded(.up)),
                kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: points)
    }

    private static func opaqueBounds(of image: NSImage) -> CGRect {
        let full = CGRect(x: 0, y: 0, width: 1, height: 1)
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let context = CGContext(
                data: nil,
                width: cgImage.width,
                height: cgImage.height,
                bitsPerComponent: 8,
                bytesPerRow: cgImage.width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue
              ) else {
            return full
        }
        let width = cgImage.width
        let height = cgImage.height
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return full }

        // Rows run top-down in memory, matching the view's top-left origin.
        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in 0..<height {
            for x in 0..<width where pixels[y * width + x] > 64 {
                minX = min(minX, x)
                maxX = max(maxX, x)
                minY = min(minY, y)
                maxY = max(maxY, y)
            }
        }
        guard maxX >= minX, maxY >= minY else { return full }
        return CGRect(
            x: CGFloat(minX) / CGFloat(width),
            y: CGFloat(minY) / CGFloat(height),
            width: CGFloat(maxX - minX + 1) / CGFloat(width),
            height: CGFloat(maxY - minY + 1) / CGFloat(height)
        )
    }
}
