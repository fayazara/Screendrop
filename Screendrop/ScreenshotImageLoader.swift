//
//  ScreenshotImageLoader.swift
//  Screendrop
//
//  Created by Codex on 26/04/26.
//

import AppKit
import ImageIO

nonisolated enum ScreenshotImageLoader {
    static func imageSize(at url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, sourceOptions) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
              let height = properties[kCGImagePropertyPixelHeight] as? CGFloat else {
            return nil
        }
        
        return CGSize(width: width, height: height)
    }
    
    static func downsampledImage(at url: URL, maxPixelSize: CGFloat) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else {
            return nil
        }
        
        let options: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, Int(maxPixelSize.rounded(.up)))
        ]
        
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        
        return NSImage(cgImage: cgImage, size: CGSize(width: cgImage.width, height: cgImage.height))
    }

    /// `downsampledImage` off the caller's actor. Making even a small thumbnail
    /// decodes the whole screenshot first.
    @concurrent
    static func thumbnail(at url: URL, maxPixelSize: CGFloat) async -> NSImage? {
        downsampledImage(at: url, maxPixelSize: maxPixelSize)
    }

    /// Decodes the image at its native pixel resolution. Used when the
    /// low-resolution editing preview preference is disabled.
    static func fullResolutionImage(at url: URL) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, sourceOptions) else {
            return nil
        }

        return NSImage(cgImage: cgImage, size: CGSize(width: cgImage.width, height: cgImage.height))
    }

    /// A part of the image, in its pixels, in memory of its own: a plain crop
    /// would keep the whole original decoded behind it.
    static func croppedImage(at url: URL, to crop: CGRect, maxPixelSize: CGFloat? = nil) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions),
              let part = CGImageSourceCreateImageAtIndex(source, 0, sourceOptions)?.cropping(to: crop) else {
            return nil
        }
        let scale = min(1, (maxPixelSize ?? .infinity) / CGFloat(max(part.width, part.height)))
        let width = max(1, Int((CGFloat(part.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(part.height) * scale).rounded()))
        let space = CropEdgeMap.space(for: part) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        context.interpolationQuality = scale < 1 ? .high : .none
        context.draw(part, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage().map { NSImage(cgImage: $0, size: CGSize(width: width, height: height)) }
    }

    private static var sourceOptions: CFDictionary {
        [kCGImageSourceShouldCache: false] as CFDictionary
    }
}
