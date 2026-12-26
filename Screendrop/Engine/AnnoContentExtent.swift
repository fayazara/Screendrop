import CoreGraphics
import Foundation

/// The page area an edit covers: the screenshot, grown to take in every pasted image.
///
/// The canvas, the background layout and the export all size themselves from this, so a pasted
/// image dragged past the screenshot's edge enlarges the result instead of being cut off, and a
/// background's aspect ratio applies to everything that is shown.
nonisolated enum AnnoContentExtent {
    static func rect(imageSize: CGSize, shapes: [AnnoShape]) -> CGRect {
        var extent = CGRect(origin: .zero, size: imageSize)
        for shape in shapes {
            guard case let .image(props) = shape.kind else { continue }
            let box = Box.fromPoints(shape.pageTransform.applyToPoints(Box(0, 0, props.w, props.h).corners))
            extent = extent.union(CGRect(x: box.x, y: box.y, width: box.w, height: box.h))
        }
        // Whole pixels, so the screenshot keeps landing on the export's pixel grid.
        let minX = floor(extent.minX)
        let minY = floor(extent.minY)
        return CGRect(x: minX, y: minY, width: ceil(extent.maxX) - minX, height: ceil(extent.maxY) - minY)
    }

    /// Where the screenshot sits inside `contentFrame`, the extent drawn in some other space.
    static func screenshotFrame(in contentFrame: CGRect, extent: CGRect, imageSize: CGSize) -> CGRect {
        guard extent.width > 0, extent.height > 0 else { return contentFrame }
        let scale = contentFrame.width / extent.width
        return CGRect(
            x: contentFrame.minX - extent.minX * scale,
            y: contentFrame.minY - extent.minY * scale,
            width: imageSize.width * scale,
            height: imageSize.height * scale
        )
    }
}
