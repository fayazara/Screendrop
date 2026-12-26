//
//  NotchBarTrimmer.swift
//  Screendrop
//
//  On notched Macs, a fullscreen app with the menu bar hidden leaves a solid
//  black strip across the top of a fullscreen display capture (the menu-bar /
//  notch area the app doesn't draw into). This trims that strip off - but only
//  when it's actually empty black. If the menu bar is revealed (it shows menu
//  items) or the app draws content edge-to-edge behind the notch, the strip
//  contains non-black pixels and is preserved.
//
//  The strip height comes straight from `NSScreen.safeAreaInsets.top`, scaled to
//  the captured image's pixel height, so the crop is exact to the pixel.
//

import AppKit
import ImageIO
import UniformTypeIdentifiers

nonisolated enum NotchBarTrimmer {
    /// Luminance below which a channel is considered "black" (tolerates encoding
    /// noise around the genuinely-black menu-bar strip).
    private static let blackChannelThreshold: UInt8 = 14
    /// Maximum fraction of non-black pixels for the strip to count as empty.
    private static let maxNonBlackFraction = 0.002
    /// The captured black bar is a hair taller than the safe-area inset and
    /// would leave a 1-2px black line after an exact crop. These rows go too,
    /// once the strip itself is known to be black.
    private static let extraTrimPixels = 2

    /// How much of the display's height the strip beside the notch takes, or
    /// nil when there is nothing to trim: no notch, or the setting is off.
    @MainActor
    static func menuBarFraction(displayID: CGDirectDisplayID) -> CGFloat? {
        guard ScreendropPreferences.trimFullscreenMenuBar,
              let screen = ActiveDisplayResolver.screen(for: displayID),
              screen.safeAreaInsets.top > 0, screen.frame.height > 0 else { return nil }
        return screen.safeAreaInsets.top / screen.frame.height
    }

    /// Crops the empty strip off the PNG at `url`, keeping its properties
    /// (such as DPI). Leaves the file alone when the strip isn't black.
    @concurrent
    static func trimEmptyMenuBar(at url: URL, fraction: CGFloat) async {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return }
        // Going by the image's own height keeps this exact at any scale.
        let stripHeight = Int((CGFloat(image.height) * fraction).rounded())
        guard stripHeight > 0, stripHeight < image.height,
              isBlack(image, topRows: stripHeight) else { return }

        let trimHeight = min(stripHeight + extraTrimPixels, image.height - 1)
        let remainder = CGRect(x: 0, y: trimHeight, width: image.width, height: image.height - trimHeight)
        guard let trimmed = image.cropping(to: remainder) else { return }
        try? FileReplacement.write(to: url) { staging in
            guard let destination = CGImageDestinationCreateWithURL(
                staging as CFURL, UTType.png.identifier as CFString, 1, nil
            ) else { throw CocoaError(.fileWriteUnknown) }
            CGImageDestinationAddImage(destination, trimmed, CGImageSourceCopyPropertiesAtIndex(source, 0, nil))
            guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        }
    }

    private static func isBlack(_ image: CGImage, topRows: Int) -> Bool {
        guard let strip = image.cropping(to: CGRect(x: 0, y: 0, width: image.width, height: topRows)),
              let context = CGContext(
                data: nil,
                width: strip.width,
                height: strip.height,
                bitsPerComponent: 8,
                bytesPerRow: strip.width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return false }
        context.draw(strip, in: CGRect(x: 0, y: 0, width: strip.width, height: strip.height))
        guard let data = context.data else { return false }

        let pixelCount = strip.width * strip.height
        let pixels = UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: pixelCount * 4)
        let allowed = Int(Double(pixelCount) * maxNonBlackFraction)
        var nonBlack = 0
        for index in stride(from: 0, to: pixels.count, by: 4)
        where max(pixels[index], pixels[index + 1], pixels[index + 2]) > blackChannelThreshold {
            nonBlack += 1
            if nonBlack > allowed { return false }
        }
        return true
    }
}
