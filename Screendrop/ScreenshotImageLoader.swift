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

    private static var sourceOptions: CFDictionary {
        [kCGImageSourceShouldCache: false] as CFDictionary
    }
}
