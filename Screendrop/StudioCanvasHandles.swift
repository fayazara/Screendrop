//
//  StudioCanvasHandles.swift
//  Screendrop
//
//  Working on the picture itself: the window's margin and corners, dragged
//  where they are, and the frame a zoom looks through.
//

import SwiftUI

extension RecordingStudioLayout {
    /// The preview's own layout at a canvas size, before any camera layout
    /// moves the window.
    @MainActor
    static func studioCanvas(for model: RecordingStudioModel, size: CGSize) -> RecordingStudioLayout {
        make(
            canvasSize: size,
            style: model.style,
            usesUniformPadding: model.exportAspect == .original,
            contentAspect: model.previewContentAspect,
            contentMode: model.previewContentMode,
            contentCropRect: model.videoCropRect
        )
    }
}

// MARK: - Frame

/// Two handles on the window while the Frame tool is in hand: one on its
/// right edge for the margin around it, one inside its corner for how round
/// it is.
struct StudioFrameHandles: View {
    @Bindable var model: RecordingStudioModel
    let canvasSize: CGSize

    private enum Handle { case margin, corner }

    /// What the drag began from. A gesture state, so a cancelled drag lets
    /// go of it by itself.
    @GestureState private var drag: (handle: Handle, value: CGFloat)?
    @State private var hovered: Handle?

    private static let marginRange: ClosedRange<CGFloat> = 0...0.18
    private static let cornerRange: ClosedRange<CGFloat> = 0...0.08
    /// The corner handle stays this far inside a square corner, so there is
    /// always something to pull.
    private static let cornerInset: CGFloat = 16

    var body: some View {
        let layout = RecordingStudioLayout.studioCanvas(for: model, size: canvasSize)
        let card = layout.cardRect
        let radius = layout.cardCornerRadius
        let side = max(min(canvasSize.width, canvasSize.height), 1)
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Palette.accent, lineWidth: 1.5)
                .frame(width: card.width, height: card.height)
                .offset(x: card.minX, y: card.minY)
                .allowsHitTesting(false)

            Capsule()
                .fill(Color.white)
                .overlay { Capsule().strokeBorder(Palette.accent, lineWidth: 2) }
                .frame(width: 9, height: isActive(.margin) ? 44 : 36)
                .frame(width: 24, height: 60)
                .contentShape(Rectangle())
                .onHover { hover(.margin, $0) }
                .pointerStyle(.frameResize(position: .trailing))
                .gesture(gesture(.margin, value: model.style.padding) { start, translation in
                    // Pulling the edge out narrows the margin.
                    model.style.padding = clamp(start - translation.width / side, to: Self.marginRange)
                })
                .overlay(alignment: .leading) {
                    if isActive(.margin) { readout("Margin", model.style.padding).offset(x: -96) }
                }
                .position(x: card.maxX, y: card.midY)
                .help("Drag to change the margin around the window")

            let inset = max(radius, Self.cornerInset)
            Circle()
                .fill(Color.white)
                .overlay { Circle().strokeBorder(Palette.accent, lineWidth: 2) }
                .frame(width: isActive(.corner) ? 14 : 12, height: isActive(.corner) ? 14 : 12)
                .frame(width: 28, height: 28)
                .contentShape(Circle())
                .onHover { hover(.corner, $0) }
                .gesture(gesture(.corner, value: model.style.cornerRadius) { start, translation in
                    // Along the corner's diagonal: inwards is rounder.
                    let pull = (translation.width + translation.height) / 2
                    model.style.cornerRadius = clamp(start + pull / side, to: Self.cornerRange)
                })
                .overlay(alignment: .leading) {
                    if isActive(.corner) { readout("Corners", model.style.cornerRadius).offset(x: 34) }
                }
                .position(x: card.minX + inset, y: card.minY + inset)
                .help("Drag to round the window's corners")
        }
        .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
        .transaction { $0.animation = nil }
    }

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
        change: @escaping (CGFloat, CGSize) -> Void
    ) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .updating($drag) { _, drag, _ in
                if drag == nil { drag = (handle, value) }
            }
            .onChanged { event in
                guard event.translation != .zero else { return }
                change(drag?.value ?? value, event.translation)
            }
    }

    private func clamp(_ value: CGFloat, to range: ClosedRange<CGFloat>) -> CGFloat {
        guard value.isFinite else { return range.lowerBound }
        return min(max(value, range.lowerBound), range.upperBound)
    }
}

// MARK: - Zoom

/// The picked zoom's viewfinder: the whole frame stays in view with
/// everything the zoom leaves out dimmed. Drag it to look elsewhere, or a
/// corner to go closer. One that follows the pointer shows where it would be
/// looking now, and dragging it fixes it to that place.
struct StudioZoomTargetOverlay: View {
    @Bindable var model: RecordingStudioModel
    let cue: ZoomCue
    let layout: RecordingStudioLayout
    let canvasSize: CGSize

    private struct Drag {
        var cue: ZoomCue
        var target: CGPoint
        var width: CGFloat
        /// The corner held, as signs from the middle; nil for the whole frame.
        var corner: CGSize?
    }

    @State private var drag: Drag?
    /// Falls back by itself when the system cancels the drag, which then
    /// closes the edit.
    @GestureState private var isPressed = false
    @State private var isHovering = false

    private static let corners: [CGSize] = [
        CGSize(width: -1, height: -1), CGSize(width: 1, height: -1),
        CGSize(width: -1, height: 1), CGSize(width: 1, height: 1),
    ]

    private var isFixed: Bool { cue.anchorMode == .pinnedAnchor }

    private var target: CGPoint {
        if isFixed { return cue.pinnedPoint }
        return model.pointerLocation(at: model.displayTime) ?? CGPoint(x: 0.5, y: 0.5)
    }

    var body: some View {
        let card = layout.cardRect
        let content = layout.contentFillSize
        let magnification = max(CGFloat(cue.zoom), 1)
        let size = CGSize(width: card.width / magnification, height: card.height / magnification)
        let center = CGPoint(
            x: card.midX + content.width * (target.x - 0.5),
            y: card.midY + content.height * (target.y - 0.5)
        )
        let rect = CGRect(
            x: min(max(center.x - size.width / 2, card.minX), card.maxX - size.width),
            y: min(max(center.y - size.height / 2, card.minY), card.maxY - size.height),
            width: size.width,
            height: size.height
        )
        let isActive = isHovering || drag != nil

        ZStack(alignment: .topLeading) {
            Path { path in
                path.addRoundedRect(
                    in: card,
                    cornerSize: CGSize(width: layout.cardCornerRadius, height: layout.cardCornerRadius),
                    style: .continuous
                )
                path.addRect(rect)
            }
            .fill(Color.black.opacity(0.42), style: FillStyle(eoFill: true))
            .allowsHitTesting(false)

            Rectangle()
                .strokeBorder(Color.white, lineWidth: isActive ? 2 : 1.5)
                // Keeps a white frame in sight over a white page.
                .overlay { Rectangle().inset(by: isActive ? 2 : 1.5).strokeBorder(Color.black.opacity(0.35), lineWidth: 1) }
                .background(Color.white.opacity(0.001))
                .overlay(alignment: .bottom) {
                    StudioCanvasBadge(text: label(magnification))
                        .fixedSize()
                        .padding(8)
                        .allowsHitTesting(false)
                }
                .frame(width: rect.width, height: rect.height)
                .contentShape(Rectangle())
                .onHover { isHovering = $0 }
                .pointerStyle(drag == nil ? .grabIdle : .grabActive)
                .onTapGesture {}
                .gesture(gesture(corner: nil, contentSize: content, width: rect.width, rect: rect))
                .help("Drag to aim this zoom")
                .offset(x: rect.minX, y: rect.minY)

            ForEach(Self.corners.indices, id: \.self) { index in
                let corner = Self.corners[index]
                StudioViewfinderCorner(corner: corner)
                    .stroke(Color.white, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                    .background {
                        StudioViewfinderCorner(corner: corner)
                            .stroke(
                                Color.black.opacity(0.4),
                                style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round)
                            )
                    }
                    .frame(width: 18, height: 18)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
                    .pointerStyle(.frameResize(position: Self.position(of: corner)))
                    .onTapGesture {}
                    .gesture(gesture(corner: corner, contentSize: content, width: rect.width, rect: rect))
                    .help("Drag to zoom closer or wider")
                    .position(
                        x: corner.width < 0 ? rect.minX + 9 : rect.maxX - 9,
                        y: corner.height < 0 ? rect.minY + 9 : rect.maxY - 9
                    )
            }
        }
        .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
        .onChange(of: isPressed) { _, pressed in
            if !pressed { finish() }
        }
        .onDisappear(perform: finish)
    }

    private func label(_ magnification: CGFloat) -> String {
        let level = InspectorValueFormat.magnification(fractionDigits: 1).displayString(for: magnification)
        return isFixed ? level : "\(level) · follows the pointer"
    }

    private static func position(of corner: CGSize) -> FrameResizePosition {
        switch (corner.width < 0, corner.height < 0) {
        case (true, true): .topLeading
        case (false, true): .topTrailing
        case (true, false): .bottomLeading
        case (false, false): .bottomTrailing
        }
    }

    private func gesture(corner: CGSize?, contentSize: CGSize, width: CGFloat, rect: CGRect) -> some Gesture {
        // Global coordinates: the frame moves under the pointer, so local
        // translations would chase their own updates.
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .updating($isPressed) { _, pressed, _ in pressed = true }
            .onChanged { value in
                guard contentSize.width > 0, contentSize.height > 0 else { return }
                if drag == nil {
                    // From where the frame is drawn, which the picture's
                    // edges may hold short of the point it's aimed at.
                    let card = layout.cardRect
                    drag = Drag(
                        cue: cue,
                        target: CGPoint(
                            x: 0.5 + (rect.midX - card.midX) / contentSize.width,
                            y: 0.5 + (rect.midY - card.midY) / contentSize.height
                        ),
                        width: width,
                        corner: corner
                    )
                    model.beginZoomCueEdit()
                }
                guard let drag else { return }
                var updated = cue
                if let corner = drag.corner {
                    // The frame grows from its middle, so the corner stays
                    // under the pointer; the longer of the two ways counts.
                    let aspect = rect.height > 0 ? rect.width / rect.height : 1
                    let across = value.translation.width * corner.width
                    let down = value.translation.height * corner.height * aspect
                    let next = max(drag.width + 2 * (abs(across) > abs(down) ? across : down), 1)
                    let range = StudioCameraLineMetrics.zoomRange
                    let zoom = Double(layout.cardRect.width / next)
                    updated.zoom = min(max((zoom * 20).rounded() / 20, range.lowerBound), range.upperBound)
                } else {
                    updated.anchorMode = .pinnedAnchor
                    updated.pinnedPoint = CGPoint(
                        x: min(max(drag.target.x + value.translation.width / contentSize.width, 0), 1),
                        y: min(max(drag.target.y + value.translation.height / contentSize.height, 0), 1)
                    )
                }
                model.updateZoomCue(updated)
            }
    }

    private func finish() {
        guard let drag else { return }
        self.drag = nil
        model.endZoomCueEdit(actionName: drag.corner == nil ? "Aim Zoom" : "Change Zoom Level")
    }
}

/// One corner bracket of the viewfinder.
private struct StudioViewfinderCorner: Shape {
    let corner: CGSize

    func path(in rect: CGRect) -> Path {
        let x = corner.width < 0 ? rect.minX : rect.maxX
        let y = corner.height < 0 ? rect.minY : rect.maxY
        var path = Path()
        path.move(to: CGPoint(x: x, y: corner.height < 0 ? rect.maxY : rect.minY))
        path.addLine(to: CGPoint(x: x, y: y))
        path.addLine(to: CGPoint(x: corner.width < 0 ? rect.maxX : rect.minX, y: y))
        return path
    }
}
