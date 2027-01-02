//
//  AnnotationScreenshotFrameGeometry.swift
//  Screendrop
//

import CoreGraphics

/// Shared preview/export geometry for the rounded screenshot and its optional
/// outer border, or the browser window it is shown in. Keeping both paths together prevents the border from drifting
/// away from the screenshot's per-corner alignment treatment.
nonisolated struct AnnotationScreenshotFrameGeometry {
    let imageRect: CGRect
    let cardRect: CGRect
    let imageCornerRadii: PerCornerRadii
    let cardCornerRadii: PerCornerRadii
    let borderWidth: CGFloat
    /// Whether anything is drawn around the screenshot: then the card, and not
    /// the screenshot, is what casts the shadow.
    let hasFrame: Bool

    init(
        imageRect: CGRect,
        cardRect: CGRect,
        settings: AnnotationBackgroundSettings
    ) {
        self.imageRect = imageRect
        self.cardRect = cardRect

        let horizontalInset = max(0, (cardRect.width - imageRect.width) / 2)
        let verticalInset = max(0, (cardRect.height - imageRect.height) / 2)
        let isBrowser = settings.border.shownBrowser != nil
        borderWidth = settings.border.isVisible && !isBrowser
            ? min(horizontalInset, verticalInset)
            : 0
        hasFrame = isBrowser || borderWidth > 0

        let baseImageRadius = settings.requiresCanvasLayout
            ? max(0, settings.cornerRadius) * min(imageRect.width, imageRect.height)
            : 0
        let multipliers = settings.effectiveCanvasAlignment.cornerRadiusMultipliers
        imageCornerRadii = PerCornerRadii(
            // Under a browser's bar the page starts square.
            topLeft: isBrowser ? 0 : baseImageRadius * multipliers.topLeft,
            topRight: isBrowser ? 0 : baseImageRadius * multipliers.topRight,
            bottomLeft: baseImageRadius * multipliers.bottomLeft,
            bottomRight: baseImageRadius * multipliers.bottomRight
        )

        // A rounded outer border stays concentric with the clipped screenshot:
        // add the ring width to rounded corners, while intentionally square
        // corners (including stuck canvas edges) remain square.
        let baseCardRadius = baseImageRadius > 0 ? baseImageRadius + borderWidth : 0
        cardCornerRadii = PerCornerRadii(
            topLeft: baseCardRadius * multipliers.topLeft,
            topRight: baseCardRadius * multipliers.topRight,
            bottomLeft: baseCardRadius * multipliers.bottomLeft,
            bottomRight: baseCardRadius * multipliers.bottomRight
        )
    }

    var imagePath: CGPath {
        PerCornerRadii.path(in: imageRect, radii: imageCornerRadii)
    }

    var cardPath: CGPath {
        PerCornerRadii.path(in: cardRect, radii: cardCornerRadii)
    }
}
