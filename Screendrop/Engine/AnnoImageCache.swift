import CoreGraphics
import Foundation
import ImageIO

/// Decoded pixels for pasted images, keyed by `ImageProps.assetID`.
///
/// Shapes carry only the encoded bytes, so neither the undo stack nor the sidecar ever holds a
/// bitmap. The canvas and the exporter both draw through here; under memory pressure `NSCache`
/// drops entries and the next draw decodes again.
nonisolated enum AnnoImageCache {
    nonisolated(unsafe) private static let cache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 256 * 1024 * 1024
        return cache
    }()

    static func image(for props: ImageProps) -> CGImage? {
        let key = props.assetID as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let source = CGImageSourceCreateWithData(props.data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(
                  source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
              ), CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { return nil }
        cache.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }
}
