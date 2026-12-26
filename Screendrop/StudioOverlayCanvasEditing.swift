//
//  StudioOverlayCanvasEditing.swift
//  Screendrop
//
//  Text and pixelated regions on the Studio canvas. Text is drawn by the
//  same Core Text routine the exporter uses, through a Canvas; regions are
//  already filtered into the player's picture, so the canvas only adds
//  their editing chrome. While paused, a text can be picked and dragged
//  into place, and a region moved and resized by its handles.
//

import SwiftUI

/// The images and texts showing at a moment, drawn exactly as the export
/// draws them: images first, text on top.
struct StudioCanvasOverlayLayer: View {
    let images: [(overlay: RecordingImageOverlay, image: RecordingOverlayImage)]
    let texts: [RecordingTextOverlay]
    let sourceTime: TimeInterval
    let canvasSize: CGSize

    var body: some View {
        Canvas { context, size in
            context.withCGContext { cgContext in
                for (overlay, image) in images {
                    RecordingImageOverlayRenderer.draw(
                        overlay, image: image, atSourceTime: sourceTime, canvasSize: size, in: cgContext
                    )
                }
                for overlay in texts {
                    RecordingTextOverlayRenderer.draw(
                        overlay,
                        atSourceTime: sourceTime,
                        canvasSize: size,
                        in: cgContext
                    )
                }
            }
        }
        .frame(width: canvasSize.width, height: canvasSize.height)
        .allowsHitTesting(false)
    }
}

/// The overlay being dragged on the canvas, as it was when picked up.
private struct StudioOverlayDrag<Item: Identifiable> {
    let base: Item
    /// Its box on the canvas at that moment.
    var rect: CGRect = .zero
    let actionName: String
}

/// Hit targets over the showing images. A click picks one, a drag moves
/// it, and the selected one's corner handle scales it about its centre.
struct StudioImageEditingLayer: View {
    @Bindable var model: RecordingStudioModel
    let images: [RecordingImageOverlay]
    let canvasSize: CGSize

    @State private var drag: StudioOverlayDrag<RecordingImageOverlay>?
    @GestureState private var isPressed = false
    @State private var hoveredID: UUID?

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(images) { overlay in
                let rect = overlay.rect(canvasSize: canvasSize)
                let isSelected = model.selectedImageID == overlay.id
                Rectangle()
                    .fill(Color.white.opacity(0.001))
                    .overlay {
                        if isSelected || hoveredID == overlay.id {
                            Rectangle()
                                .strokeBorder(
                                    isSelected ? Palette.highlight : Color.white.opacity(0.7),
                                    lineWidth: isSelected ? 1.5 : 1
                                )
                                .shadow(color: .black.opacity(0.3), radius: 1)
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if isSelected {
                            StudioRegionHandle(isCorner: true, isHorizontal: false)
                                .offset(x: 11, y: 11)
                                .gesture(scaleGesture(for: overlay, rect: rect))
                        }
                    }
                    .frame(width: max(rect.width, 8), height: max(rect.height, 8))
                    .rotationEffect(.degrees(overlay.rotation))
                    .position(x: rect.midX, y: rect.midY)
                    .onHover { isHovering in
                        if isHovering {
                            hoveredID = overlay.id
                        } else if hoveredID == overlay.id {
                            hoveredID = nil
                        }
                    }
                    .onTapGesture { model.selectImage(id: overlay.id) }
                    .gesture(moveGesture(for: overlay))
            }
        }
        .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
        // A drag the system cancels never ends, so letting go is what closes
        // the edit.
        .onChange(of: isPressed) { _, pressed in
            if !pressed { finish() }
        }
        .onDisappear(perform: finish)
    }

    private func begin(_ overlay: RecordingImageOverlay, rect: CGRect, actionName: String) {
        guard drag?.base.id != overlay.id else { return }
        finish()
        drag = StudioOverlayDrag(base: overlay, rect: rect, actionName: actionName)
        model.selectImage(id: overlay.id)
        model.beginImageEdit()
    }

    private func finish() {
        guard let drag else { return }
        self.drag = nil
        model.endImageEdit(actionName: drag.actionName)
    }

    private func moveGesture(for overlay: RecordingImageOverlay) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .updating($isPressed) { _, pressed, _ in pressed = true }
            .onChanged { value in
                begin(overlay, rect: overlay.rect(canvasSize: canvasSize), actionName: "Move Image")
                guard let base = drag?.base, canvasSize.width > 0, canvasSize.height > 0 else { return }
                var moved = base
                moved.center = CGPoint(
                    x: base.center.x + value.translation.width / canvasSize.width,
                    y: base.center.y + value.translation.height / canvasSize.height
                )
                model.setImage(moved)
            }
            .onEnded { _ in finish() }
    }

    /// Scales by how far the handle travels along the line from the centre
    /// to the corner it started at, which holds however the image is turned.
    private func scaleGesture(for overlay: RecordingImageOverlay, rect: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .updating($isPressed) { _, pressed, _ in pressed = true }
            .onChanged { value in
                begin(overlay, rect: rect, actionName: "Resize Image")
                guard let drag else { return }
                // Measured on the box as it was picked up; the one on screen
                // has already been scaled by this drag.
                let angle = drag.base.rotation * .pi / 180
                let half = CGSize(width: drag.rect.width / 2, height: drag.rect.height / 2)
                let corner = CGPoint(
                    x: half.width * cos(angle) - half.height * sin(angle),
                    y: half.width * sin(angle) + half.height * cos(angle)
                )
                let length = max(hypot(corner.x, corner.y), 1)
                let along = (value.translation.width * corner.x + value.translation.height * corner.y) / length
                var scaled = drag.base
                scaled.width = drag.base.width * Double(max(0.05, (length + along) / length))
                model.setImage(scaled)
            }
            .onEnded { _ in finish() }
    }
}

/// Hit targets over the showing texts. A click picks one; a drag picks it
/// and moves it, as one undo step.
struct StudioTextEditingLayer: View {
    @Bindable var model: RecordingStudioModel
    let texts: [RecordingTextOverlay]
    let canvasSize: CGSize

    @State private var drag: StudioOverlayDrag<RecordingTextOverlay>?
    @GestureState private var isPressed = false
    @State private var hoveredID: UUID?

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(texts) { overlay in
                let rect = RecordingTextOverlayRenderer.layout(overlay, canvasSize: canvasSize).rect
                let isSelected = model.selectedTextID == overlay.id
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color.white.opacity(0.001))
                    .overlay {
                        if isSelected || hoveredID == overlay.id {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(
                                    isSelected ? Palette.highlight : Color.white.opacity(0.7),
                                    lineWidth: isSelected ? 1.5 : 1
                                )
                                .shadow(color: .black.opacity(0.3), radius: 1)
                        }
                    }
                    .frame(width: max(rect.width, 8), height: max(rect.height, 8))
                    .position(x: rect.midX, y: rect.midY)
                    .onHover { isHovering in
                        if isHovering {
                            hoveredID = overlay.id
                        } else if hoveredID == overlay.id {
                            hoveredID = nil
                        }
                    }
                    .onTapGesture { model.selectText(id: overlay.id) }
                    .gesture(moveGesture(for: overlay))
                    .help("Drag to move. Edit the text in the inspector.")
            }
        }
        .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
        // A drag the system cancels never ends, so letting go is what closes
        // the edit.
        .onChange(of: isPressed) { _, pressed in
            if !pressed { finish() }
        }
        .onDisappear(perform: finish)
    }

    private func finish() {
        guard let drag else { return }
        self.drag = nil
        model.endTextEdit(actionName: drag.actionName)
    }

    private func moveGesture(for overlay: RecordingTextOverlay) -> some Gesture {
        // Global coordinates: the target moves under the pointer, so local
        // translations would chase their own updates.
        DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .updating($isPressed) { _, pressed, _ in pressed = true }
            .onChanged { value in
                if drag?.base.id != overlay.id {
                    finish()
                    drag = StudioOverlayDrag(base: overlay, actionName: "Move Text")
                    model.selectText(id: overlay.id)
                    model.beginTextEdit()
                }
                guard let base = drag?.base, canvasSize.width > 0, canvasSize.height > 0 else { return }
                var moved = base
                moved.center = CGPoint(
                    x: base.center.x + value.translation.width / canvasSize.width,
                    y: base.center.y + value.translation.height / canvasSize.height
                )
                model.setText(moved)
            }
            .onEnded { _ in finish() }
    }
}

/// Editing chrome for the showing pixelated regions. `pictureRect` is where
/// the whole recorded picture draws on the canvas right now, zoom included,
/// which is what a region's normalized rect is measured against.
///
/// Regions are effects, not pictures, so a smaller one answers a click over
/// a larger one: a region inside another can always be picked. The
/// selected region's handles sit over every region.
struct StudioRedactionEditingLayer: View {
    @Bindable var model: RecordingStudioModel
    let redactions: [RecordingRedaction]
    let pictureRect: CGRect
    let canvasSize: CGSize

    @State private var drag: StudioOverlayDrag<RecordingRedaction>?
    @GestureState private var isPressed = false
    @State private var hoveredID: UUID?

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(hitOrder) { redaction in
                let rect = canvasRect(for: redaction.rect)
                let isSelected = model.selectedRedactionID == redaction.id
                Rectangle()
                    .fill(Color.white.opacity(0.001))
                    .overlay {
                        if isSelected || hoveredID == redaction.id {
                            Rectangle()
                                .strokeBorder(
                                    isSelected ? Color.white.opacity(0.95) : Color.white.opacity(0.6),
                                    style: StrokeStyle(lineWidth: isSelected ? 1.5 : 1, dash: isSelected ? [] : [4, 3])
                                )
                                .shadow(color: .black.opacity(0.3), radius: 1)
                        }
                    }
                    .frame(width: max(rect.width, 4), height: max(rect.height, 4))
                    .position(x: rect.midX, y: rect.midY)
                    .onHover { isHovering in
                        if isHovering {
                            hoveredID = redaction.id
                        } else if hoveredID == redaction.id {
                            hoveredID = nil
                        }
                    }
                    .onTapGesture { model.selectRedaction(id: redaction.id) }
                    .gesture(dragGesture(for: redaction, handle: nil))
            }

            if let selected = redactions.first(where: { $0.id == model.selectedRedactionID }) {
                let rect = canvasRect(for: selected.rect)
                ForEach(CropHandle.allCases, id: \.self) { handle in
                    StudioRegionHandle(isCorner: handle.isCorner, isHorizontal: handle == .top || handle == .bottom)
                        .position(
                            x: rect.minX + rect.width * handle.unitPoint.x,
                            y: rect.minY + rect.height * handle.unitPoint.y
                        )
                        .gesture(dragGesture(for: selected, handle: handle))
                }
            }
        }
        .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
        // A drag the system cancels never ends, so letting go is what closes
        // the edit.
        .onChange(of: isPressed) { _, pressed in
            if !pressed { finish() }
        }
        .onDisappear(perform: finish)
    }

    /// Largest first, so the smallest region under the pointer is on top.
    private var hitOrder: [RecordingRedaction] {
        redactions.enumerated()
            .sorted { lhs, rhs in
                let left = lhs.element.rect.width * lhs.element.rect.height
                let right = rhs.element.rect.width * rhs.element.rect.height
                return left != right ? left > right : lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    private func canvasRect(for rect: CGRect) -> CGRect {
        CGRect(
            x: pictureRect.minX + rect.minX * pictureRect.width,
            y: pictureRect.minY + rect.minY * pictureRect.height,
            width: rect.width * pictureRect.width,
            height: rect.height * pictureRect.height
        )
    }

    private func finish() {
        guard let drag else { return }
        self.drag = nil
        model.endRedactionEdit(actionName: drag.actionName)
    }

    /// Moves the region with no handle; otherwise drags the handle's edges,
    /// leaving the opposite ones where they were.
    private func dragGesture(for redaction: RecordingRedaction, handle: CropHandle?) -> some Gesture {
        DragGesture(minimumDistance: handle == nil ? 2 : 0, coordinateSpace: .global)
            .updating($isPressed) { _, pressed, _ in pressed = true }
            .onChanged { value in
                if drag?.base.id != redaction.id {
                    finish()
                    drag = StudioOverlayDrag(
                        base: redaction,
                        actionName: handle == nil ? "Move Pixelate" : "Resize Pixelate"
                    )
                    model.selectRedaction(id: redaction.id)
                    model.beginRedactionEdit()
                }
                guard let drag, pictureRect.width > 0, pictureRect.height > 0 else { return }
                let dx = value.translation.width / pictureRect.width
                let dy = value.translation.height / pictureRect.height
                let base = drag.base.rect
                var edited = drag.base
                if let handle {
                    var minX = base.minX, maxX = base.maxX, minY = base.minY, maxY = base.maxY
                    let side = RecordingRedaction.minimumSide
                    if handle.unitPoint.x == 0 { minX = min(max(0, base.minX + dx), maxX - side) }
                    if handle.unitPoint.x == 1 { maxX = max(min(1, base.maxX + dx), minX + side) }
                    if handle.unitPoint.y == 0 { minY = min(max(0, base.minY + dy), maxY - side) }
                    if handle.unitPoint.y == 1 { maxY = max(min(1, base.maxY + dy), minY + side) }
                    edited.rect = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
                } else {
                    edited.rect = base.offsetBy(dx: dx, dy: dy)
                }
                model.setRedaction(edited)
            }
            .onEnded { _ in finish() }
    }
}

/// A region's resize handle: a square at the corners, a bar on the edges,
/// like the crop tool's but sized for smaller boxes.
private struct StudioRegionHandle: View {
    let isCorner: Bool
    let isHorizontal: Bool

    var body: some View {
        ZStack {
            Color.white.opacity(0.001)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(Color.white)
                .frame(
                    width: isCorner ? 9 : (isHorizontal ? 18 : 5),
                    height: isCorner ? 9 : (isHorizontal ? 5 : 18)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .strokeBorder(Color.black.opacity(0.18), lineWidth: 0.5)
                }
                .shadow(color: .black.opacity(0.35), radius: 1.5, y: 0.5)
        }
    }
}
