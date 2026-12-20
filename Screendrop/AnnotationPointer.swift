//
//  AnnotationPointer.swift
//  Screendrop
//
//  The mouse pointer a screenshot can show. Every capture records where the
//  pointer was and whether it was the arrow or the pointing hand; the editor
//  draws it there, as a shape, only once it is switched on.
//

import AppKit
import ImageIO
import os

/// Where the pointer stood when a screenshot was taken, in that screenshot's
/// pixels. Kept on the History row; the image itself stays clean.
nonisolated struct CapturedPointer: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case arrow
        case hand

        /// Pointers a later build adds read back as the arrow.
        init(from decoder: Decoder) throws {
            let rawValue = try decoder.singleValueContainer().decode(String.self)
            self = Kind(rawValue: rawValue) ?? .arrow
        }
    }

    /// The tip, in image pixels from the top-left corner.
    var x: Double
    var y: Double
    var kind: Kind
    /// Image pixels per screen point where the pointer was, so it is drawn
    /// at the size it had on screen.
    var scale: Double
    /// The image these coordinates belong to. A crop or another image size
    /// makes them meaningless.
    var imageWidth: Int
    var imageHeight: Int
}

/// The pointer as it stood the moment a picture was taken.
@MainActor
struct PointerSnapshot {
    /// The tip, in global Quartz points (top-left origin).
    let location: CGPoint
    let kind: CapturedPointer.Kind

    /// The pointer now. Taken as soon as `screencapture` returns, which is
    /// when the picture was taken (after the self-timer, if any).
    static func current() -> PointerSnapshot {
        let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
        let location = NSEvent.mouseLocation
        let cursor = NSCursor.currentSystem ?? .arrow
        return PointerSnapshot(
            location: CGPoint(x: location.x, y: primaryHeight - location.y),
            kind: PointerArtworkCapture.capture(cursor, id: "")?.isPointingHand == true ? .hand : .arrow
        )
    }
}

/// Each pointer style's image, box and tip. The vector styles come from
/// Studio's pointer shapes; the macOS arrow from AppKit, which only the main
/// actor may read, so it is fetched there once and kept for background
/// exports.
nonisolated enum AnnoPointerArtwork {
    struct Art {
        let image: CGImage
        /// The box, in cursor points.
        let size: CGSize
        /// The tip, in cursor points from the box's top-left.
        let hotSpot: CGPoint
    }

    private static let cache = OSAllocatedUnfairLock<[AnnoPointerStyle: Art]>(initialState: [:])

    static func art(for style: AnnoPointerStyle) -> Art {
        if let art = cache.withLock({ $0[style] }) { return art }
        let made: Art?
        if style == .macOS {
            made = Thread.isMainThread ? MainActor.assumeIsolated { systemArrow() } : nil
        } else {
            made = style.vectorShape.flatMap { $0.artwork }.flatMap(art(from:))
        }
        guard let made else {
            // Off the main thread before the arrow was ever fetched: the
            // closest vector stand-in, not cached, so the real one still
            // turns up later.
            return art(for: .pointer)
        }
        cache.withLock { $0[style] = made }
        return made
    }

    /// Fetches the macOS arrow while on the main actor, so a background
    /// export can draw it.
    @MainActor
    static func prepare() {
        _ = art(for: .macOS)
    }

    private static func art(from artwork: PointerArtwork) -> Art? {
        guard let source = CGImageSourceCreateWithData(artwork.imageData as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return Art(
            image: image,
            size: CGSize(width: artwork.referenceSize.width, height: artwork.referenceSize.height),
            hotSpot: CGPoint(x: artwork.anchorPoint.x, y: artwork.anchorPoint.y)
        )
    }

    /// The system arrow from its largest representation, so a pointer drawn
    /// many times its screen size stays sharp.
    @MainActor
    private static func systemArrow() -> Art? {
        let cursor = NSCursor.arrow
        let size = cursor.image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let largest = cursor.image.representations.map { CGFloat($0.pixelsWide) / size.width }.max() ?? 1
        var rect = CGRect(origin: .zero, size: CGSize(width: size.width * max(1, largest), height: size.height * max(1, largest)))
        guard let image = cursor.image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        return Art(image: image, size: size, hotSpot: cursor.hotSpot)
    }
}
