import SwiftUI

/// The video stays in its original clip. The ring lives outside that clip,
/// below the pointer and captions, even during a split-screen transition.
nonisolated struct StudioScreenBorder {
    let settings: AnnotationScreenshotBorderSettings
    let width: CGFloat
    let inner: CGPath
    let outer: CGPath
    let bounds: CGRect

    init?(settings: AnnotationScreenshotBorderSettings, rect: CGRect, radius: CGFloat) {
        guard settings.isVisible, settings.style != .browser, !rect.isEmpty else { return nil }
        self.settings = settings
        width = min(settings.thickness, 0.08) * min(rect.width, rect.height)
        bounds = rect.insetBy(dx: -width, dy: -width)
        inner = ContinuousCorners.path(rect, radius: radius)
        outer = ContinuousCorners.path(bounds, radius: radius > 0 ? radius + width : 0)
    }

    func draw(in context: CGContext, top: CGFloat, frost: CGImage? = nil, opacity: CGFloat = 1) {
        context.saveGState()
        defer { context.restoreGState() }
        context.addPath(outer)
        context.addPath(inner)
        context.clip(using: .evenOdd)
        if let frost {
            context.setAlpha(settings.opacity * opacity)
            context.draw(frost, in: CGRect(x: 0, y: 0, width: frost.width, height: frost.height))
        }
        context.setAlpha(1)
        let color = settings.frameColor
        context.setFillColor(color.nsColor.withAlphaComponent(settings.fillOpacity * color.alpha * opacity).cgColor)
        context.fill(bounds)
        if settings.style == .glass {
            AnnotationBackgroundRenderer.drawGlassEdges(
                width: width, card: outer, image: inner,
                opacity: settings.opacity * opacity, top: top, in: context
            )
        }
    }
}

struct StudioScreenBorderView: View {
    let settings: AnnotationScreenshotBorderSettings
    let layout: RecordingStudioLayout
    let background: AnnotationBackgroundStyle

    var body: some View {
        if let ring = StudioScreenBorder(settings: settings, rect: layout.cardRect, radius: layout.cardCornerRadius) {
            let frost = settings.frostRadius(for: layout.canvasSize, background: background)
            ZStack {
                if frost > 0 {
                    StudioBackgroundView(style: background)
                        .frame(width: layout.canvasSize.width, height: layout.canvasSize.height)
                        .blur(radius: frost)
                        .mask {
                            Path { path in
                                path.addPath(Path(ring.outer))
                                path.addPath(Path(ring.inner))
                            }
                            .fill(style: FillStyle(eoFill: true))
                        }
                        .opacity(settings.opacity)
                }
                Canvas { graphics, _ in
                    graphics.withCGContext { ring.draw(in: $0, top: ring.bounds.minY) }
                }
            }
            .frame(width: layout.canvasSize.width, height: layout.canvasSize.height)
            .allowsHitTesting(false)
        }
    }
}
