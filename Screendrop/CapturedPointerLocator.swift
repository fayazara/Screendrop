//
//  CapturedPointerLocator.swift
//  Screendrop
//

import AppKit
import ImageIO

/// Places the pointer recorded at capture time into the screenshot's pixels.
/// `screencapture` reports no geometry, so the captured rect comes from the
/// capture path (the display, the drawn area, the picked window) and the
/// image is checked against it: a trimmed menu bar shortens the top, and a
/// window shadow pads every side.
enum CapturedPointerLocator {
    /// The pointer in the pixels of the PNG at `url`, which shows
    /// `capturedRect` (global Quartz points). Nil when the pointer was
    /// outside the picture.
    static func locate(
        _ snapshot: PointerSnapshot,
        capturedRect: CGRect,
        imageURL url: URL
    ) async -> CapturedPointer? {
        guard capturedRect.width > 0, capturedRect.height > 0,
              capturedRect.contains(snapshot.location),
              let imageSize = ScreenshotImageLoader.imageSize(at: url),
              imageSize.width > 0, imageSize.height > 0 else { return nil }

        let scale = backingScale(at: CGPoint(x: capturedRect.midX, y: capturedRect.midY))
        let expected = CGSize(width: capturedRect.width * scale, height: capturedRect.height * scale)
        // A couple of pixels either way is rounding to whole pixels.
        let tolerance: CGFloat = 2 * scale

        let origin: CGPoint
        if imageSize.width > expected.width + tolerance || imageSize.height > expected.height + tolerance {
            // A window with its shadow: find the window inside the padding.
            origin = await Task.detached(priority: .userInitiated) {
                opaqueOrigin(in: url, contentPixelSize: expected)
            }.value
        } else if abs(imageSize.width - expected.width) <= tolerance,
                  imageSize.height < expected.height - tolerance {
            // The fullscreen menu-bar trim took rows off the top.
            origin = CGPoint(x: 0, y: imageSize.height - expected.height)
        } else {
            origin = .zero
        }

        let x = origin.x + (snapshot.location.x - capturedRect.minX) * scale
        let y = origin.y + (snapshot.location.y - capturedRect.minY) * scale
        guard x.isFinite, y.isFinite,
              x >= 0, y >= 0, x < imageSize.width, y < imageSize.height else { return nil }
        return CapturedPointer(
            x: Double(x),
            y: Double(y),
            kind: snapshot.kind,
            scale: Double(scale),
            imageWidth: Int(imageSize.width),
            imageHeight: Int(imageSize.height)
        )
    }

    /// Where content of `contentPixelSize` starts inside a padded image: the
    /// first fully opaque pixel down the middle column and across the middle
    /// row, which is where a window begins inside its translucent shadow.
    /// Falls back to centring it.
    private nonisolated static func opaqueOrigin(in url: URL, contentPixelSize: CGSize) -> CGPoint {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return .zero }
        let width = image.width
        let height = image.height
        let extraX = CGFloat(width) - contentPixelSize.width
        let extraY = CGFloat(height) - contentPixelSize.height
        let centred = CGPoint(x: max(0, extraX / 2), y: max(0, extraY / 2))

        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue
        ) else { return centred }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return centred }
        func isOpaque(_ x: Int, _ y: Int) -> Bool { pixels[y * width + x] >= 250 }

        // Rows run top to bottom in memory.
        let middleX = width / 2
        guard let top = (0..<height).first(where: { isOpaque(middleX, $0) }),
              CGFloat(top) <= extraY else { return centred }
        let middleY = min(height - 1, top + Int(contentPixelSize.height / 2))
        guard let left = (0..<width).first(where: { isOpaque($0, middleY) }),
              CGFloat(left) <= extraX else { return centred }
        return CGPoint(x: left, y: top)
    }

    private static func backingScale(at quartzPoint: CGPoint) -> CGFloat {
        let screen = NSScreen.screens.first { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
            return CGDisplayBounds(number.uint32Value).contains(quartzPoint)
        }
        return max(1, screen?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2)
    }
}
