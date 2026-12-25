import CoreGraphics

/// How strong a redaction is, in the screenshot's own pixels, for a density of 0...1.
nonisolated enum RedactionStrength {
    static func pixelBlockSize(for density: CGFloat) -> CGFloat {
        4 + min(max(density, 0), 1) * 36
    }

    static func blurRadius(for density: CGFloat) -> CGFloat {
        2 + min(max(density, 0), 1) * 28
    }
}
