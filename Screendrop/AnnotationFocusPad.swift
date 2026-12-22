//
//  AnnotationFocusPad.swift
//  Screendrop
//
//  The progressive blur's focus picker: a small live preview of the
//  screenshot, blurred the way the export will be. Drag the puck to move
//  the sharp area, the edge handle to size it, and in Directional mode the
//  dial handle to turn it.
//

import AppKit
import SwiftUI

/// What the pad shows: the screenshot alone when the blur stays inside the
/// frame, or the whole scene when it bleeds across the background. Either
/// way the pad is the blur's own extent, so a point on it is the same point
/// in the export.
struct AnnotationFocusPadScene {
    let image: CGImage?
    let imageSize: CGSize
    let background: AnnotationBackgroundSettings

    var showsScene: Bool { background.progressiveBlur.edgeMode == .bleed }

    /// The blur's extent and the screenshot's place in it, in source pixels
    /// with a top-left origin.
    var layout: (extent: CGSize, imageRect: CGRect) {
        guard imageSize.width > 0, imageSize.height > 0 else {
            let placeholder = CGSize(width: 16, height: 10)
            return (placeholder, CGRect(origin: .zero, size: placeholder))
        }
        guard showsScene else { return (imageSize, CGRect(origin: .zero, size: imageSize)) }
        let layout = AnnotationBackgroundLayout.make(contentSize: imageSize, settings: background)
        guard layout.canvasSize.width > 0, layout.canvasSize.height > 0 else {
            return (imageSize, CGRect(origin: .zero, size: imageSize))
        }
        return (layout.canvasSize, layout.imageRect)
    }

    /// A small copy of the screenshot for the pad, made off the main actor.
    nonisolated static func thumbnail(of image: NSImage?) async -> CGImage? {
        guard let source = await MainActor.run(body: {
            image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }) else { return nil }
        nonisolated(unsafe) let unsafeSource = source
        return await Task.detached(priority: .utility) {
            let longest = CGFloat(max(unsafeSource.width, unsafeSource.height))
            let scale = min(1, 520 / max(longest, 1))
            guard scale < 1 else { return unsafeSource }
            let colorSpace = unsafeSource.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
            return try? AnnotationScenePreviewRenderer.downscaled(unsafeSource, scale: scale, colorSpace: colorSpace)
        }.value
    }
}

struct AnnotationFocusPad: View {
    @Binding var settings: AnnotationProgressiveBlurSettings
    let scene: AnnotationFocusPadScene
    let onInteractionBegan: () -> Void

    private enum DragTarget { case focus, size, angle }

    /// The guide lines the focus rests on while it is dragged.
    private struct Snap: Equatable {
        var x: CGFloat?
        var y: CGFloat?
    }

    @State private var dragTarget: DragTarget?
    @State private var snap = Snap()
    @State private var availableWidth: CGFloat = 0
    @FocusState private var isFocused: Bool

    private static let maxHeight: CGFloat = 190
    private static let snapDistance: CGFloat = 6
    private static let guides: [CGFloat] = [1.0 / 3, 0.5, 2.0 / 3]
    private static let angleDetents: [CGFloat] = [0, 45, 90, 135, 180]
    private static let space = "focusPad"
    private static let shape = RoundedRectangle(cornerRadius: Radius.field, style: .continuous)

    var body: some View {
        let layout = scene.layout
        let size = padSize(for: layout.extent)

        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: size.height)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { availableWidth = $0 }
            .overlay {
                pad(size: size, layout: layout)
                    .frame(width: size.width, height: size.height)
            }
            .help("Drag to move the sharp area, and the handles to size or turn it. Hold ⌥ to move freely. Double-click to center.")
    }

    /// The extent's shape at the panel's width, no taller than `maxHeight`.
    private func padSize(for extent: CGSize) -> CGSize {
        let width = availableWidth > 0 ? availableWidth : 236
        let aspect = max(extent.width / max(extent.height, 1), 0.1)
        let height = min(width / aspect, Self.maxHeight)
        return CGSize(width: height * aspect, height: height)
    }

    private func pad(size: CGSize, layout: (extent: CGSize, imageRect: CGRect)) -> some View {
        let geometry = AnnotationProgressiveBlurGeometry(
            extent: CGRect(origin: .zero, size: size),
            settings: settings,
            coordinateOrigin: .topLeft
        )

        return ZStack(alignment: .topLeading) {
            preview(size: size, layout: layout)

            if dragTarget == .focus {
                guideLines(size: size)
            }

            focusOutline(geometry: geometry, size: size)

            if settings.mode == .directional {
                angleDial(geometry: geometry, size: size)
            }
            sizeHandle(geometry: geometry, size: size)

            puck
                .position(geometry.focus)
                .allowsHitTesting(false)
        }
        .frame(width: size.width, height: size.height)
        .coordinateSpace(name: Self.space)
        .clipShape(Self.shape)
        .overlay {
            Self.shape
                .strokeBorder(
                    isFocused ? Palette.highlight.opacity(0.7) : Color.primary.opacity(0.12),
                    lineWidth: isFocused ? 1.5 : 0.5
                )
                .allowsHitTesting(false)
        }
        .contentShape(Self.shape)
        .gesture(focusDrag(size: size))
        .simultaneousGesture(
            TapGesture(count: 2).onEnded {
                onInteractionBegan()
                withAnimation(.morphQuickIfAllowed) { settings.focusPosition = CGPoint(x: 0.5, y: 0.5) }
            }
        )
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow], phases: [.down, .repeat]) { press in
            nudge(press.key, by: press.modifiers.contains(.shift) ? 0.05 : 0.01)
            return .handled
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Blur focus position")
        .accessibilityValue(
            "X \(Int((settings.focusPosition.x * 100).rounded())), Y \(Int((settings.focusPosition.y * 100).rounded())), size \(Int((settings.focusSize * 100).rounded())) percent"
        )
    }

    // MARK: Preview

    /// The picture, with three blurred copies over it, each let through by
    /// one band of the blur's own mask: the same approximation the canvas
    /// draws live, at the pad's scale.
    private func preview(size: CGSize, layout: (extent: CGSize, imageRect: CGRect)) -> some View {
        let blurRadius = max(0.5, settings.strength * min(size.width, size.height) / 1000)
        return ZStack(alignment: .topLeading) {
            picture(size: size, layout: layout)
            ForEach(0..<3, id: \.self) { level in
                picture(size: size, layout: layout)
                    .compositingGroup()
                    .blur(radius: blurRadius * CGFloat(level + 1) / 3, opaque: true)
                    .mask {
                        AnnotationProgressiveBlurBlendMask(settings: settings, level: level, levelCount: 3)
                            .frame(width: size.width, height: size.height)
                    }
            }
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
    }

    private func picture(size: CGSize, layout: (extent: CGSize, imageRect: CGRect)) -> some View {
        let scale = size.width / max(layout.extent.width, 1)
        let rect = CGRect(
            x: layout.imageRect.minX * scale,
            y: layout.imageRect.minY * scale,
            width: layout.imageRect.width * scale,
            height: layout.imageRect.height * scale
        )
        let radius = scene.showsScene
            ? max(0, scene.background.cornerRadius) * min(rect.width, rect.height)
            : 0

        return ZStack(alignment: .topLeading) {
            if scene.showsScene {
                if scene.background.style != .none {
                    BackgroundSwatch(style: scene.background.style)
                } else {
                    Color.primary.opacity(0.06)
                }
            }

            Group {
                if let image = scene.image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.high)
                } else {
                    Rectangle().fill(Color.primary.opacity(0.08))
                }
            }
            .frame(width: rect.width, height: rect.height)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .shadow(
                color: .black.opacity(scene.showsScene ? 0.35 * scene.background.shadow : 0),
                radius: min(rect.width, rect.height) * 0.04 * scene.background.shadow,
                y: min(rect.width, rect.height) * 0.015 * scene.background.shadow
            )
            .offset(x: rect.minX, y: rect.minY)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    // MARK: Overlays

    /// Thirds and center, shown while the focus is dragged; the line it
    /// rests on brightens.
    private func guideLines(size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(Self.guides, id: \.self) { guide in
                Rectangle()
                    .fill(Color.white.opacity(snap.x == guide ? 0.9 : 0.35))
                    .frame(width: snap.x == guide ? 1 : 0.5, height: size.height)
                    .offset(x: size.width * guide)
                Rectangle()
                    .fill(Color.white.opacity(snap.y == guide ? 0.9 : 0.35))
                    .frame(width: size.width, height: snap.y == guide ? 1 : 0.5)
                    .offset(y: size.height * guide)
            }
        }
        .shadow(color: .black.opacity(0.25), radius: 0.5)
        .allowsHitTesting(false)
    }

    /// The edge of the sharp area: a ring, or the band's two edges, dashed
    /// white and dark in turn so it reads on light and dark pictures alike.
    @ViewBuilder
    private func focusOutline(geometry: AnnotationProgressiveBlurGeometry, size: CGSize) -> some View {
        Group {
            switch settings.mode {
            case .radial:
                Self.contrastDashes(Circle())
                    .frame(width: geometry.radialFocusRadius * 2, height: geometry.radialFocusRadius * 2)
                    .position(geometry.focus)
            case .directional:
                let length = hypot(size.width, size.height) * 2
                ForEach([-1.0, 1.0], id: \.self) { side in
                    Self.contrastDashes(Path { path in
                        path.move(to: CGPoint(x: 0, y: 0.5))
                        path.addLine(to: CGPoint(x: length, y: 0.5))
                    })
                    .frame(width: length, height: 1)
                    .offset(y: side * geometry.directionalFocusHalfWidth)
                    .rotationEffect(.degrees(Double(settings.directionDegrees)))
                    .position(geometry.focus)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private static func contrastDashes<S: Shape>(_ shape: S) -> some View {
        ZStack {
            shape.stroke(Color.black.opacity(0.35), style: StrokeStyle(lineWidth: 1.2, dash: [3, 3], dashPhase: 3))
            shape.stroke(Color.white.opacity(0.95), style: StrokeStyle(lineWidth: 1.2, dash: [3, 3]))
        }
    }

    private var puck: some View {
        Circle()
            .fill(Color.white)
            .frame(width: 18, height: 18)
            .overlay(Circle().fill(Palette.highlight).frame(width: 8, height: 8))
            .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
            .background {
                Circle()
                    .fill(Palette.highlight.opacity(0.25))
                    .frame(width: 32, height: 32)
                    .scaleEffect(dragTarget == .focus ? 1 : 0.5)
                    .opacity(dragTarget == .focus ? 1 : 0)
            }
            .animation(.hover, value: dragTarget)
    }

    /// Sits on the ring, or on one edge of the band, wherever it fits
    /// inside the pad; with nowhere to sit, the Focus slider still sizes it.
    @ViewBuilder
    private func sizeHandle(geometry: AnnotationProgressiveBlurGeometry, size: CGSize) -> some View {
        let candidates: [CGPoint] = switch settings.mode {
        case .radial:
            [0.0, 180, 90, 270, 45, 135, 225, 315].map { degrees in
                let angle = degrees * .pi / 180
                return CGPoint(
                    x: geometry.focus.x + cos(angle) * geometry.radialFocusRadius,
                    y: geometry.focus.y + sin(angle) * geometry.radialFocusRadius
                )
            }
        case .directional:
            [1.0, -1.0].map { side in
                CGPoint(
                    x: geometry.focus.x + geometry.directionNormal.dx * geometry.directionalFocusHalfWidth * side,
                    y: geometry.focus.y + geometry.directionNormal.dy * geometry.directionalFocusHalfWidth * side
                )
            }
        }
        if let point = candidates.first(where: { Self.fits($0, in: size, inset: 7) }) {
            handle(isActive: dragTarget == .size)
                .position(point)
                .gesture(sizeDrag(geometry: geometry))
                .accessibilityHidden(true)
        }
    }

    /// A ring around the puck with a handle along the band, shown in
    /// Directional mode; dragging it turns the band.
    @ViewBuilder
    private func angleDial(geometry: AnnotationProgressiveBlurGeometry, size: CGSize) -> some View {
        let radius = min(30, min(size.width, size.height) * 0.3)
        let angle = settings.directionDegrees * .pi / 180
        let candidates = [CGFloat(1), -1].map { side in
            CGPoint(
                x: geometry.focus.x + cos(angle) * radius * side,
                y: geometry.focus.y + sin(angle) * radius * side
            )
        }

        Circle()
            .stroke(Color.white.opacity(dragTarget == .angle ? 0.85 : 0.55), lineWidth: 1)
            .frame(width: radius * 2, height: radius * 2)
            .background(Circle().stroke(Color.black.opacity(0.18), lineWidth: 2.5))
            .position(geometry.focus)
            .allowsHitTesting(false)

        if let point = candidates.first(where: { Self.fits($0, in: size, inset: 7) }) {
            handle(isActive: dragTarget == .angle)
                .position(point)
                .gesture(angleDrag(geometry: geometry))
                .accessibilityHidden(true)

            if dragTarget == .angle {
                Text(InspectorValueFormat.degrees().displayString(for: settings.directionDegrees))
                    .font(.system(size: 9, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.black.opacity(0.5)))
                    .position(
                        x: min(max(geometry.focus.x, 22), size.width - 22),
                        y: geometry.focus.y + radius + 12 < size.height - 8
                            ? geometry.focus.y + radius + 12
                            : geometry.focus.y - radius - 12
                    )
                    .allowsHitTesting(false)
            }
        }
    }

    private func handle(isActive: Bool) -> some View {
        Circle()
            .fill(Color.white)
            .frame(width: isActive ? 12 : 10, height: isActive ? 12 : 10)
            .overlay(Circle().strokeBorder(Palette.highlight, lineWidth: 1.5))
            .shadow(color: .black.opacity(0.25), radius: 1.5, y: 0.5)
            .frame(width: 22, height: 22)
            .contentShape(Circle())
            .pointerStyle(.grabIdle)
            .animation(.hover, value: isActive)
    }

    private static func fits(_ point: CGPoint, in size: CGSize, inset: CGFloat) -> Bool {
        point.x >= inset && point.x <= size.width - inset
            && point.y >= inset && point.y <= size.height - inset
    }

    // MARK: Gestures

    private func focusDrag(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
            .onChanged { value in
                if dragTarget == nil {
                    dragTarget = .focus
                    onInteractionBegan()
                }
                var x = min(max(value.location.x / max(size.width, 1), 0), 1)
                var y = min(max(value.location.y / max(size.height, 1), 0), 1)
                var next = Snap()
                if !NSEvent.modifierFlags.contains(.option) {
                    if let guide = Self.guides.first(where: { abs(x - $0) * size.width < Self.snapDistance }) {
                        x = guide
                        next.x = guide
                    }
                    if let guide = Self.guides.first(where: { abs(y - $0) * size.height < Self.snapDistance }) {
                        y = guide
                        next.y = guide
                    }
                }
                if (next.x != nil && next.x != snap.x) || (next.y != nil && next.y != snap.y) {
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                }
                snap = next
                settings.focusPosition = CGPoint(x: x, y: y)
            }
            .onEnded { _ in
                dragTarget = nil
                snap = Snap()
            }
    }

    /// Inverts the geometry's size mapping, so the edge stays under the
    /// pointer.
    private func sizeDrag(geometry: AnnotationProgressiveBlurGeometry) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
            .onChanged { value in
                if dragTarget == nil {
                    dragTarget = .size
                    onInteractionBegan()
                }
                let dx = value.location.x - geometry.focus.x
                let dy = value.location.y - geometry.focus.y
                let size: CGFloat
                switch settings.mode {
                case .radial:
                    let minimum = geometry.shortestEdge * 0.04
                    let maximum = geometry.corners.map {
                        hypot($0.x - geometry.focus.x, $0.y - geometry.focus.y)
                    }.max() ?? minimum
                    size = (hypot(dx, dy) - minimum) / max(maximum - minimum, 1)
                case .directional:
                    let minimum = geometry.shortestEdge * 0.025
                    let maximum = geometry.directionalDistances.map(abs).max() ?? minimum
                    let distance = abs(dx * geometry.directionNormal.dx + dy * geometry.directionNormal.dy)
                    size = (distance - minimum) / max(maximum - minimum, 1)
                }
                settings.focusSize = min(max(size, 0), 1)
            }
            .onEnded { _ in dragTarget = nil }
    }

    /// The band has no front or back, so the angle folds into 0...180, and
    /// rests briefly on the eighth turns.
    private func angleDrag(geometry: AnnotationProgressiveBlurGeometry) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
            .onChanged { value in
                if dragTarget == nil {
                    dragTarget = .angle
                    onInteractionBegan()
                }
                let dx = value.location.x - geometry.focus.x
                let dy = value.location.y - geometry.focus.y
                guard hypot(dx, dy) > 4 else { return }
                var degrees = atan2(dy, dx) * 180 / .pi
                degrees = (degrees.truncatingRemainder(dividingBy: 180) + 180).truncatingRemainder(dividingBy: 180)
                if !NSEvent.modifierFlags.contains(.option),
                   let detent = Self.angleDetents.first(where: { abs(degrees - $0) < 4 }) {
                    if abs(settings.directionDegrees - detent) > 0.01 {
                        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                    }
                    degrees = detent == 180 ? 0 : detent
                }
                settings.directionDegrees = degrees.rounded()
            }
            .onEnded { _ in dragTarget = nil }
    }

    private func nudge(_ key: KeyEquivalent, by step: CGFloat) {
        onInteractionBegan()
        var position = settings.focusPosition
        switch key {
        case .leftArrow: position.x -= step
        case .rightArrow: position.x += step
        case .upArrow: position.y -= step
        case .downArrow: position.y += step
        default: return
        }
        settings.focusPosition = CGPoint(x: min(max(position.x, 0), 1), y: min(max(position.y, 0), 1))
    }
}
