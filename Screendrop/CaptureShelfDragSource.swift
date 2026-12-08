//
//  CaptureShelfDragSource.swift
//  Screendrop
//
//  Drags cards off the shelf as files. The drag is AppKit's, not SwiftUI's,
//  so it shows one picture: the grabbed card on top with up to two of the
//  others fanned just behind it, lifted from exactly where the card sits.
//  The rest of the files ride along without a picture of their own, so
//  nothing spreads out across the screen. In the shelf, the other cards
//  spring into the grabbed one at the same moment (CaptureShelf.beginDrag),
//  so the stack reads as having gathered up.
//

import AppKit
import SwiftUI

@MainActor
final class CaptureShelfDragSource: NSObject, NSDraggingSource {
    static let shared = CaptureShelfDragSource()

    private override init() {}

    /// Starts a drag picked up by `anchor`. `grabPoint` is where the pointer
    /// went down, in the card's own points (top-left origin). Call it from a
    /// drag gesture's change, while `NSApp.currentEvent` is the mouse drag.
    func begin(anchor: ShelfItem.ID, grabPoint: CGPoint) {
        let shelf = CaptureShelf.shared
        guard !shelf.isDragging,
              let view = CaptureShelfPresenter.shared.hostingView,
              let event = NSApp.currentEvent,
              event.type == .leftMouseDragged || event.type == .leftMouseDown,
              event.window === view.window else { return }

        let ids = shelf.dragIDs(startingAt: anchor)
        let cards = ids.compactMap(shelf.item(id:))
        guard let anchorCard = shelf.item(id: anchor), !cards.isEmpty else { return }

        // The card's frame in the view, from the pointer and where on the
        // card it grabbed.
        let pointer = view.convert(event.locationInWindow, from: nil)
        let size = CaptureShelfMetrics.cardSize
        let cardOrigin = CGPoint(
            x: pointer.x - grabPoint.x,
            y: view.isFlipped ? pointer.y - grabPoint.y : pointer.y - (size.height - grabPoint.y)
        )
        let margin = CaptureShelfDragStack.margin
        let stackFrame = CGRect(origin: cardOrigin, size: size).insetBy(dx: -margin, dy: -margin)

        // Grabbed card first, then the nearest others behind it.
        let behind = cards.filter { $0.id != anchor }.prefix(2).map(\.thumbnail)
        let picture = CaptureShelfDragStack.render(
            [anchorCard.thumbnail] + behind,
            scale: view.window?.backingScaleFactor ?? 2
        )

        let draggingItems = cards.map { card -> NSDraggingItem in
            let item = NSDraggingItem(pasteboardWriter: card.url as NSURL)
            if card.id == anchor {
                item.setDraggingFrame(stackFrame, contents: picture)
            } else {
                // Carried, not shown: the stack already pictures it.
                item.setDraggingFrame(
                    CGRect(x: stackFrame.midX, y: stackFrame.midY, width: 1, height: 1),
                    contents: NSImage(size: NSSize(width: 1, height: 1))
                )
            }
            return item
        }

        shelf.beginDrag(anchor: anchor, ids: ids)
        let session = view.beginDraggingSession(with: draggingItems, event: event, source: self)
        session.draggingFormation = .none
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        CaptureShelf.shared.endDrag(dropped: !operation.isEmpty)
    }
}

/// The drag picture: cards stacked with a slight fan, each with its own soft
/// shadow, on a transparent canvas with room for the shadows and the tilt.
struct CaptureShelfDragStack: View {
    let thumbnails: [NSImage]

    /// Room around the top card for the fan and the shadows. The top card
    /// sits exactly this far in, over where it was on the shelf.
    static let margin: CGFloat = 24

    private static let tilts: [Double] = [0, -4, 3.5]
    private static let offsets: [CGSize] = [.zero, CGSize(width: -3, height: 4), CGSize(width: 4, height: 7)]

    static func render(_ thumbnails: [NSImage], scale: CGFloat) -> NSImage {
        let renderer = ImageRenderer(content: CaptureShelfDragStack(thumbnails: thumbnails))
        renderer.scale = scale
        renderer.isOpaque = false
        return renderer.nsImage ?? thumbnails.first ?? NSImage()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: CaptureShelfMetrics.cardRadius, style: .continuous)
        ZStack {
            // Back to front, so the grabbed card draws last.
            ForEach(Array(thumbnails.enumerated()).reversed(), id: \.offset) { index, image in
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: CaptureShelfMetrics.cardSize.width, height: CaptureShelfMetrics.cardSize.height)
                    .clipShape(shape)
                    .overlay { shape.strokeBorder(.white.opacity(0.18), lineWidth: 1) }
                    .compositingGroup()
                    .shadow(color: .black.opacity(index == 0 ? 0.28 : 0.16), radius: index == 0 ? 10 : 6, y: index == 0 ? 6 : 3)
                    .rotationEffect(.degrees(Self.tilts[min(index, Self.tilts.count - 1)]))
                    .offset(Self.offsets[min(index, Self.offsets.count - 1)])
            }
        }
        .frame(width: CaptureShelfMetrics.cardSize.width, height: CaptureShelfMetrics.cardSize.height)
        .padding(Self.margin)
    }
}
