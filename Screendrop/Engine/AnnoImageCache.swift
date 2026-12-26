import CoreGraphics
import Foundation
import ImageIO

/// Decoded pixels for pasted images, keyed by `ImageProps.assetID`.
///
/// Shapes carry only the encoded bytes, so neither the undo stack nor the sidecar ever holds a
/// bitmap. The canvas and the exporter both draw through here; under memory pressure `NSCache`
/// drops entries and the next draw decodes again.
nonisolated enum AnnoImageCache {
    // Bound each allocation before ImageIO or Core Graphics sees it. The cache limit only
    // applies after decoding. Allow a 32 MP paste and a 64 MP composite, including padding.
    static func allowsBitmap(width: CGFloat, height: CGFloat, pixels: Int = 64_000_000) -> Bool {
        width > 0 && height > 0 && width <= 16_384 && height <= 16_384
            && ceil(width) * ceil(height) <= CGFloat(pixels)
    }

    static func allowsSource(width: Int, height: Int) -> Bool {
        allowsBitmap(width: CGFloat(width), height: CGFloat(height), pixels: 32_000_000)
    }

    static func checkCanvas(_ size: CGSize) throws {
        guard allowsBitmap(width: size.width, height: size.height) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [
                NSLocalizedDescriptionKey: "Canvas too large. Keep it under 64 megapixels and 16,384 pixels per side."
            ])
        }
    }

    nonisolated(unsafe) private static let cache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 256 * 1024 * 1024
        return cache
    }()

    static func releaseMemory() { cache.removeAllObjects() }

    static func image(for props: ImageProps) -> CGImage? {
        let key = props.assetID as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let source = CGImageSourceCreateWithData(props.data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              allowsSource(width: width, height: height),
              let image = CGImageSourceCreateImageAtIndex(
                  source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
              ), CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { return nil }
        cache.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }
}
