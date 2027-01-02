//
//  AnnotationFrameHandles.swift
//  Screendrop
//
//  Padding and corners, dragged on the screenshot itself: a grip on its edge
//  and a dot inside its corner. They show while the pointer is over the
//  canvas, so the picture is clear the rest of the time.
//

import SwiftUI

struct AnnotationFrameHandles: View {
    @Bindable var model: AnnotationEditorModel
    let viewport: AnnotationCanvasViewport
    let geometry: AnnotationScreenshotFrameGeometry
    let isPointerOverCanvas: Bool
    let onEditorInteraction: () -> Void

    private enum Handle { case padding, corner }

    private struct Drag {
        let handle: Handle
        let value: CGFloat
        /// Where the dragged edge was.
        let edge: CGFloat
    }

    /// A gesture state, so a cancelled drag lets go of it by itself.
    @GestureState private var drag: Drag?
    @State private var hovered: Handle?

    // The card's own sliders stop at the same places.
    private static let paddingRange: ClosedRange<CGFloat> = 0...0.45
    private static let cornerRange: ClosedRange<CGFloat> = 0...0.12
    /// The dot stays this far inside a square corner, so there is always
    /// something to pull.
    private static let cornerInset: CGFloat = 16

    private var card: CGRect { geometry.cardRect }
    private var image: CGRect { geometry.imageRect }
    /// What the corners belong to: the browser's window, when there is one.
    private var corners: CGRect { geometry.hasFrame && geometry.borderWidth == 0 ? card : image }

    /// The side the grip is on. An edge held against the canvas has no
    /// padding to change.
    private var isTrailing: Bool {
        !model.backgroundSettings.effectiveCanvasAlignment.sticksToTrailing
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if hovered != nil || drag != nil {
                AnnotationFrameOutline(path: geometry.cardPath)
                    .stroke(Palette.accent, lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
            paddingGrip
            cornerDot
        }
        .opacity(isPointerOverCanvas || drag != nil ? 1 : 0)
        .animation(.easeOut(duration: 0.15), value: isPointerOverCanvas || drag != nil)
    }

    // MARK: Padding

    private var paddingGrip: some View {
        Capsule()
            .fill(Color.white)
            .overlay { Capsule().strokeBorder(Palette.accent, lineWidth: 2) }
            .frame(width: 9, height: isActive(.padding) ? 44 : 36)
            .frame(width: 24, height: 60)
            .contentShape(Rectangle())
            .onHover { hover(.padding, $0) }
            .pointerStyle(.frameResize(position: isTrailing ? .trailing : .leading))
            .gesture(gesture(.padding, value: model.backgroundSettings.padding) { drag, translation in
                model.backgroundSettings.padding = padding(for: drag, moved: translation.width)
            })
            .help("Drag to change the padding")
            .overlay {
                if isActive(.padding) {
                    readout("Padding", model.backgroundSettings.padding)
                        .offset(x: isTrailing ? -68 : 68)
                }
            }
            .position(x: gripEdge(of: card), y: card.midY)
    }

    private func gripEdge(of card: CGRect) -> CGFloat {
        isTrailing ? card.maxX : card.minX
    }

    /// The padding that puts the edge under the pointer. More padding makes
    /// a bigger canvas, which is then fitted smaller, so the edge doesn't
    /// move in proportion: this searches for it.
    private func padding(for drag: Drag, moved: CGFloat) -> CGFloat {
        let range = Self.paddingRange
        let outward: CGFloat = isTrailing ? 1 : -1
        let widest = edge(at: range.lowerBound), narrowest = edge(at: range.upperBound)
        guard (widest - narrowest) * outward > 1 else {
            // Zoomed in by hand the screenshot holds still, and it is the
            // canvas around it that grows.
            let side = max(min(image.width, image.height), 1)
            return clamp(drag.value - moved * outward / side, to: range)
        }
        let target = drag.edge + moved
        var low = range.lowerBound, high = range.upperBound
        for _ in 0..<20 {
            let middle = (low + high) / 2
            if (edge(at: middle) - target) * outward > 0 { low = middle } else { high = middle }
        }
        return clamp((low + high) / 2, to: range)
    }

    /// Where the grip's edge would be drawn with this much padding.
    private func edge(at padding: CGFloat) -> CGFloat {
        guard var next = viewport.layout else { return 0 }
        var settings = model.backgroundSettings
        settings.padding = padding
        let layout = AnnotationBackgroundLayout.make(contentSize: model.imageSize, settings: settings)
        next.canvasSize = layout.canvasSize
        var viewport = viewport
        viewport.configure(next)
        return gripEdge(of: layout.scaled(to: viewport.frame).cardFrame)
    }

    // MARK: Corners

    /// The first corner that can be rounded, as signs from the middle.
    private var corner: (x: CGFloat, y: CGFloat) {
        let can = model.backgroundSettings.effectiveCanvasAlignment.cornerRadiusMultipliers
        if can.topLeft > 0 { return (-1, -1) }
        if can.topRight > 0 { return (1, -1) }
        if can.bottomLeft > 0 { return (-1, 1) }
        return (1, 1)
    }

    private var cornerDot: some View {
        let corner = corner
        let side = max(min(image.width, image.height), 1)
        let inset = max(model.backgroundSettings.cornerRadius * side, Self.cornerInset)
        return Circle()
            .fill(Color.white)
            .overlay { Circle().strokeBorder(Palette.accent, lineWidth: 2) }
            .frame(width: isActive(.corner) ? 14 : 12, height: isActive(.corner) ? 14 : 12)
            .frame(width: 28, height: 28)
            .contentShape(Circle())
            .onHover { hover(.corner, $0) }
            .gesture(gesture(.corner, value: model.backgroundSettings.cornerRadius) { drag, translation in
                // Along the corner's diagonal: inwards is rounder.
                let pull = -(translation.width * corner.x + translation.height * corner.y) / 2
                model.backgroundSettings.cornerRadius = clamp(drag.value + pull / side, to: Self.cornerRange)
            })
            .help("Drag to round the corners")
            .overlay {
                if isActive(.corner) {
                    readout("Corners", model.backgroundSettings.cornerRadius)
                        .offset(x: -corner.x * 66)
                }
            }
            .position(
                x: corner.x < 0 ? corners.minX + inset : corners.maxX - inset,
                y: corner.y < 0 ? corners.minY + inset : corners.maxY - inset
            )
    }

    // MARK: Pieces

    private func isActive(_ handle: Handle) -> Bool {
        drag.map { $0.handle == handle } ?? (hovered == handle)
    }

    private func hover(_ handle: Handle, _ isOver: Bool) {
        if isOver { hovered = handle } else if hovered == handle { hovered = nil }
    }

    private func readout(_ title: String, _ value: CGFloat) -> some View {
        StudioCanvasBadge(text: "\(title) \(InspectorValueFormat.percent().displayString(for: value))")
            .fixedSize()
            .allowsHitTesting(false)
    }

    /// Global coordinates: the handles move under the pointer, so local
    /// translations would chase their own updates.
    private func gesture(
        _ handle: Handle,
        value: CGFloat,
        change: @escaping (Drag, CGSize) -> Void
    ) -> some Gesture {
        let start = Drag(handle: handle, value: value, edge: gripEdge(of: card))
        return DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .updating($drag) { _, drag, _ in
                if drag == nil {
                    drag = start
                    onEditorInteraction()
                }
            }
            .onChanged { event in
                guard event.translation != .zero else { return }
                change(drag ?? start, event.translation)
            }
    }

    private func clamp(_ value: CGFloat, to range: ClosedRange<CGFloat>) -> CGFloat {
        guard value.isFinite else { return range.lowerBound }
        return min(max(value, range.lowerBound), range.upperBound)
    }
}

/// The screenshot's outline, already in the canvas's own coordinates.
private struct AnnotationFrameOutline: Shape {
    let path: CGPath

    func path(in rect: CGRect) -> Path { Path(path) }
}
