//
//  RecordingPointerArtworkCapture.swift
//  Screendrop
//
//  Converts AppKit-provided cursor images into the recording sidecar format.
//  The sidecar always keeps what macOS showed; PointerShape stand-ins are
//  swapped in only when the Studio draws it.
//

import AppKit
import Foundation

@MainActor
enum PointerArtworkCapture {
    static func defaultArtwork() -> PointerArtwork? {
        capture(NSCursor.arrow, id: "pointer-default")
    }

    /// The cursors that show whenever macOS shows them: the arrow and the
    /// pointing hand. Every other shape is held back until it's used (see
    /// `PointerTimeline.build`).
    static var steadyCursorImages: Set<Data> {
        Set([SystemPointer.arrow, SystemPointer.pointingHand].compactMap { $0 })
    }

    /// What a cursor looks like, cheap enough to compare many times a second.
    struct Fingerprint: Equatable, Sendable {
        private let size: CGSize
        private let hotSpot: CGPoint
        private let pixels: Data

        /// Nil when the picture can't be read without encoding it.
        init?(_ cursor: NSCursor) {
            let image = cursor.image
            guard let bitmap = image.representations.lazy.compactMap({ $0 as? NSBitmapImageRep }).first,
                  !bitmap.isPlanar, let bytes = bitmap.bitmapData, bitmap.bytesPerPlane > 0 else { return nil }
            size = image.size
            hotSpot = cursor.hotSpot
            pixels = Data(bytes: bytes, count: bitmap.bytesPerPlane)
        }
    }

    static func capture(_ cursor: NSCursor, id: String) -> PointerArtwork? {
        let image = cursor.image
        guard let tiffData = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiffData),
              let imageData = bitmap.representation(using: .png, properties: [:]),
              !imageData.isEmpty else {
            return nil
        }

        let imageSize = image.size
        let width = imageSize.width.isFinite && imageSize.width > 0
            ? imageSize.width
            : CGFloat(bitmap.pixelsWide)
        let height = imageSize.height.isFinite && imageSize.height > 0
            ? imageSize.height
            : CGFloat(bitmap.pixelsHigh)
        guard width > 0, height > 0 else { return nil }

        let hotSpot = cursor.hotSpot
        return PointerArtwork(
            artworkID: id,
            imageData: imageData,
            anchorPoint: PointerArtwork.Point(
                x: min(max(hotSpot.x.isFinite ? hotSpot.x : 0, 0), width),
                y: min(max(hotSpot.y.isFinite ? hotSpot.y : 0, 0), height)
            ),
            referenceSize: PointerArtwork.Size(
                width: width,
                height: height
            )
        )
    }
}

extension PointerArtwork {
    /// What the Studio draws for this captured cursor: a circle for every
    /// cursor, or the chosen arrow in place of the macOS arrow and the vector
    /// hand for any pointing hand. Only the arrow leans as it moves.
    /// `inverted` turns a vector arrow, and the hand beside it, black inside
    /// a white outline; the macOS arrow stays as macOS drew it.
    @MainActor
    func styled(_ style: RecordingCursorStyle, inverted: Bool) -> PointerArtwork {
        if let shape = style.shape, shape.isCircle {
            return shape.artwork ?? self
        }
        let inverts = inverted && style.shape != nil
        if imageData == SystemPointer.arrow {
            var arrow = style.shape?.artwork(inverted: inverts) ?? self
            arrow.leans = true
            return arrow
        }
        if imageData == SystemPointer.pointingHand || isBrowserHand {
            return PointerShape.hand.artwork(inverted: inverts) ?? self
        }
        return self
    }
}

extension PointerArtwork {
    /// Whether this is the macOS pointing hand, or a browser's own link hand.
    @MainActor
    var isPointingHand: Bool {
        imageData == SystemPointer.pointingHand || isBrowserHand
    }
}

@MainActor
private enum SystemPointer {
    static let arrow = PointerArtworkCapture.capture(NSCursor.arrow, id: "")?.imageData
    static let pointingHand = PointerArtworkCapture.capture(NSCursor.pointingHand, id: "")?.imageData
}

extension PointerArtwork {
    /// Browsers draw their own link hand, a pixel to the right of the macOS
    /// one. Its 32-point square and fingertip hot spot are distinct from
    /// every other system cursor (the open hand grabs at its center).
    nonisolated var isBrowserHand: Bool {
        referenceSize == PointerArtwork.Size(width: 32, height: 32)
            && anchorPoint == PointerArtwork.Point(x: 13, y: 8)
    }
}
