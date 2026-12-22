//
//  StudioCameraLine.swift
//  Screendrop
//
//  The camera line: one line above the film that runs flat while the whole
//  screen shows and climbs where the video zooms in. A hill is a zoom. Pull
//  it up for a closer look, slide it to move it, drag a foot to change when
//  it starts or ends. A click on the flat puts a new one there.
//
//  The line is drawn from the zooms themselves rather than the planned
//  camera move, so it stays under the pointer while one is dragged; the
//  plan catches up when the drag rests.
//

import SwiftUI

enum StudioCameraLineMetrics {
    static let height: CGFloat = 48
    /// Where the line lies while the whole screen shows: along the film's
    /// top edge, so a zoom rises straight out of the footage it's over.
    static let baseline: CGFloat = height - 2
    /// The line at the deepest zoom.
    static let ceiling: CGFloat = 11
    /// What dragging a hill reaches, as the zoom slider does.
    static let zoomRange: ClosedRange<Double> = 1.1...3
    static let knobHeight: CGFloat = 17

    /// The line's height at a zoom level.
    static func y(forZoom zoom: Double) -> CGFloat {
        let clamped = min(max(zoom.isFinite ? zoom : 1, 1), zoomRange.upperBound)
        let share = pow((clamped - 1) / (zoomRange.upperBound - 1), curve)
        return baseline - CGFloat(share) * (baseline - ceiling)
    }

    /// The zoom level a height stands for: the way back from `y(forZoom:)`.
    static func zoom(forY y: CGFloat) -> Double {
        let share = min(max(Double((baseline - y) / (baseline - ceiling)), 0), 1)
        return 1 + pow(share, 1 / curve) * (zoomRange.upperBound - 1)
    }

    /// Most zooms are between 1.2× and 2×. Bending the scale gives those the
    /// larger share of the height, so an ordinary one is a hill, not a bump.
    private static let curve = 0.6
}

/// One stretch of the line, in the lane's points.
struct StudioCameraHill: Equatable {
    var minX: CGFloat
    var maxX: CGFloat
    var y: CGFloat
}

/// The line over a run of hills, as one stroke. Hills that touch are joined
/// at their levels: the camera moves from one to the next without going
/// back to the whole screen in between.
struct StudioCameraLinePath {
    let hills: [StudioCameraHill]
    let startX: CGFloat
    let endX: CGFloat
    /// How far the climb takes, at the timeline's scale.
    let ramp: CGFloat

    func line() -> Path {
        let base = StudioCameraLineMetrics.baseline
        var path = Path()
        path.move(to: CGPoint(x: startX, y: base))
        var level = base
        for (index, hill) in hills.enumerated() {
            let ramp = min(ramp, (hill.maxX - hill.minX) * 0.35)
            let joinsNext = index + 1 < hills.count && hills[index + 1].minX - hill.maxX < 1
            path.addLine(to: CGPoint(x: hill.minX, y: level))
            climb(&path, from: CGPoint(x: hill.minX, y: level), to: CGPoint(x: hill.minX + ramp, y: hill.y))
            level = hill.y
            if joinsNext {
                path.addLine(to: CGPoint(x: hill.maxX, y: level))
            } else {
                path.addLine(to: CGPoint(x: hill.maxX - ramp, y: level))
                climb(&path, from: CGPoint(x: hill.maxX - ramp, y: level), to: CGPoint(x: hill.maxX, y: base))
                level = base
            }
        }
        path.addLine(to: CGPoint(x: max(endX, hills.last?.maxX ?? endX), y: base))
        return path
    }

    /// The ground under the line.
    func area() -> Path {
        var path = line()
        path.closeSubpath()
        return path
    }

    private func climb(_ path: inout Path, from: CGPoint, to: CGPoint) {
        let mid = (from.x + to.x) / 2
        path.addCurve(to: to, control1: CGPoint(x: mid, y: from.y), control2: CGPoint(x: mid, y: to.y))
    }
}

struct StudioCameraLane: View {
    @Bindable var model: RecordingStudioModel
    let scale: StudioTimelineScale
    let visibleRange: ClosedRange<TimeInterval>

    /// Whether the drag in progress is changing the depth or the place.
    /// Settled by its first few points and held to the release, so pulling
    /// a hill up never also nudges it along.
    private final class DragAxis {
        var isVertical: Bool?
    }

    @State private var dragAxis = DragAxis()

    var body: some View {
        let blocks = model.zoomTimelineBlocks
        StudioBlockLane(
            model: model,
            blocks: visibleBlocks(of: blocks),
            selectedID: model.selectedCueID,
            scale: scale,
            height: StudioCameraLineMetrics.height,
            overlap: .forbidden(spans: blocks.map {
                StudioLaneSpan(id: $0.id, editorStart: $0.editorStart, editorEnd: $0.editorEnd)
            }),
            empty: .create(tint: Palette.highlight, minimumLength: ZoomCue.minimumDuration) { range in
                model.addZoomCue(overEditorRange: range)
            },
            drawsFrame: false,
            onEmptyClick: { model.addZoomCue(at: $0) },
            actions: StudioBlockLaneActions(
                select: { model.selectZoomCue(id: $0.id) },
                begin: { _ in
                    dragAxis.isVertical = nil
                    model.beginZoomCueEdit()
                },
                edit: apply,
                end: { kind in
                    let isDepth = kind == .move && dragAxis.isVertical == true
                    model.endZoomCueEdit(
                        actionName: isDepth ? "Change Zoom Level" : kind == .move ? "Move Zoom" : "Resize Zoom"
                    )
                }
            ),
            decoration: { line(blocks: blocks) },
            content: { block, state in hill(for: block, state: state) },
            menu: { block in StudioZoomMenu(model: model, cue: block.item) },
            help: { block in
                block.item.isEnabled
                    ? "Drag up or down for how close, sideways to move. Drag an end to change when it starts or stops."
                    : "Turned off. Right-click to turn it back on."
            }
        )
        .opacity(model.zoomEnabled ? 1 : 0.4)
        .contextMenu {
            Button("Add Zoom at Playhead", systemImage: "plus.magnifyingglass") {
                model.addZoomCue(at: model.currentTime)
            }
            Button("Zoom on Every Click", systemImage: "cursorarrow.click") {
                model.resynthesizeZoomCues()
            }
            .disabled(model.recordedPressTimes.isEmpty)
        }
    }

    // MARK: Drawing

    /// Drawn over the visible stretch only: a zoomed-in hour is a lane a
    /// hundred thousand points wide.
    private func line(blocks: [RecordingZoomTimelineBlock]) -> some View {
        let lower = scale.x(for: visibleRange.lowerBound)
        let upper = scale.x(for: visibleRange.upperBound)
        let shown = blocks.filter { $0.cue.isEnabled && reaches($0) }
        let hills = shown.map { block -> StudioCameraHill in
            let frame = StudioBlockFrame(editorStart: block.editorStart, editorEnd: block.editorEnd, scale: scale)
            return StudioCameraHill(
                minX: frame.minX - lower,
                maxX: frame.maxX - lower,
                y: StudioCameraLineMetrics.y(forZoom: block.cue.zoom)
            )
        }
        let selected = shown.firstIndex { $0.id == model.selectedCueID }.map { hills[$0] }
        let path = StudioCameraLinePath(
            hills: hills,
            startX: 0,
            endX: upper - lower,
            ramp: max(6, 0.55 * scale.pointsPerSecond)
        )
        return Canvas { context, size in
            let accent = Palette.highlight
            let area = path.area()
            let line = path.line()
            context.fill(area, with: .color(accent.opacity(0.16)))
            if let selected {
                context.drawLayer { layer in
                    layer.clip(to: Path(CGRect(
                        x: selected.minX, y: 0, width: selected.maxX - selected.minX, height: size.height
                    )))
                    layer.fill(area, with: .color(accent.opacity(0.22)))
                }
            }
            context.stroke(
                line,
                with: .color(accent),
                style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
            )
        }
        .frame(width: max(1, upper - lower), height: StudioCameraLineMetrics.height)
        .offset(x: lower)
    }

    /// A hill's own marks: how close it goes, on its crest, and a foot at
    /// each end while it's picked or pointed at.
    private func hill(for block: StudioLaneBlock<ZoomCue>, state: StudioBlockState) -> some View {
        let cue = block.item
        let inset = StudioBlockMetrics.inset
        let crest = StudioCameraLineMetrics.y(forZoom: cue.zoom) - inset
        let base = StudioCameraLineMetrics.baseline - inset
        let half = StudioCameraLineMetrics.knobHeight / 2
        let knobY = min(max(crest, half), base - half + 2)
        return ZStack(alignment: .topLeading) {
            Color.clear

            if !cue.isEnabled {
                // Kept, not used: a dashed outline where the hill would be.
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(
                        Color.primary.opacity(0.3),
                        style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                    )
                    .frame(width: state.width, height: max(8, base - crest))
                    .offset(y: crest)
            }

            StudioCameraKnob(cue: cue, state: state)
                .position(x: state.width / 2, y: knobY)

            if state.isSelected || state.isHovered {
                foot(isSelected: state.isSelected)
                    .position(x: 0, y: base)
                foot(isSelected: state.isSelected)
                    .position(x: state.width, y: base)
            }
        }
        .frame(width: state.width, height: state.height, alignment: .topLeading)
    }

    private func foot(isSelected: Bool) -> some View {
        Circle()
            .fill(Color.white)
            .overlay { Circle().strokeBorder(Palette.highlight, lineWidth: 2) }
            .frame(width: isSelected ? 11 : 9, height: isSelected ? 11 : 9)
    }

    // MARK: Editing

    private func apply(_ edit: StudioBlockEdit<ZoomCue>) {
        let base = edit.base
        var cue = base.item
        switch edit.kind {
        case .move:
            let isVertical = dragAxis.isVertical
                ?? (abs(edit.verticalTranslation) > abs(edit.horizontalTranslation))
            dragAxis.isVertical = isVertical
            if isVertical {
                let range = StudioCameraLineMetrics.zoomRange
                let zoom = StudioCameraLineMetrics.zoom(
                    forY: StudioCameraLineMetrics.y(forZoom: base.item.zoom) + edit.verticalTranslation
                )
                // In tenths, as the level is written.
                cue.zoom = min(max((zoom * 10).rounded() / 10, range.lowerBound), range.upperBound)
                model.updateZoomCue(cue)
                return
            }
            let range = studioMovedSourceRange(
                model: model,
                editorStart: base.editorStart + edit.delta,
                editorLength: base.editorLength
            )
            cue.start = range.start
            cue.end = range.end
            model.moveZoomCue(cue)
        case .trimLeading:
            let source = model.sourceTime(atEditorTime: base.editorStart + edit.delta)
            cue.start = min(max(0, source), base.item.end - ZoomCue.minimumDuration)
            model.updateZoomCue(cue)
        case .trimTrailing:
            let source = model.sourceTime(atEditorTime: base.editorEnd + edit.delta)
            cue.end = max(base.item.start + ZoomCue.minimumDuration, min(model.sourceDuration, source))
            model.updateZoomCue(cue)
        }
    }

    private func reaches(_ block: RecordingZoomTimelineBlock) -> Bool {
        block.editorEnd >= visibleRange.lowerBound && block.editorStart <= visibleRange.upperBound
    }

    private func visibleBlocks(of blocks: [RecordingZoomTimelineBlock]) -> [StudioLaneBlock<ZoomCue>] {
        blocks
            .filter(reaches)
            .map { StudioLaneBlock(item: $0.cue, editorStart: $0.editorStart, editorEnd: $0.editorEnd) }
    }
}

/// The level written on a hill's crest, which is also what to grab. A hill
/// too short for the number carries a dot.
struct StudioCameraKnob: View {
    let cue: ZoomCue
    let state: StudioBlockState

    var body: some View {
        if state.width >= 40 {
            HStack(spacing: 3) {
                // Following the pointer is what a zoom does; only one that
                // looks elsewhere says so.
                if cue.isEnabled, cue.anchorMode == .pinnedAnchor, state.width >= 58 {
                    Image(systemName: "scope")
                        .font(.system(size: 8.5, weight: .bold))
                }
                Text(
                    cue.isEnabled
                        ? InspectorValueFormat.magnification(fractionDigits: 1).displayString(for: cue.zoom)
                        : "Off"
                )
                .font(.system(size: 10, weight: .bold).monospacedDigit())
            }
            .foregroundStyle(cue.isEnabled ? Color.white : Palette.secondaryLabel)
            .fixedSize()
            .padding(.horizontal, 7)
            .frame(height: StudioCameraLineMetrics.knobHeight)
            .background {
                Capsule().fill(cue.isEnabled ? AnyShapeStyle(Palette.highlight) : AnyShapeStyle(StudioKnobGround()))
            }
            .overlay {
                if state.isSelected {
                    Capsule().strokeBorder(Color.white, lineWidth: 1.5)
                }
            }
        } else {
            Circle()
                .fill(cue.isEnabled ? Palette.highlight : Color.secondary)
                .overlay { Circle().strokeBorder(Color.white, lineWidth: 1.5) }
                .frame(width: 10, height: 10)
        }
    }
}

/// Opaque, so the dashes of a turned-off zoom don't run through its label.
private struct StudioKnobGround: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> Color {
        environment.colorScheme == .dark ? Color(white: 0.28) : Color(white: 0.88)
    }
}

/// What a zoom's context menu offers.
struct StudioZoomMenu: View {
    let model: RecordingStudioModel
    let cue: ZoomCue

    private static let levels: [Double] = [1.25, 1.5, 2, 2.5, 3]

    var body: some View {
        Menu("Zoom Level") {
            ForEach(Self.levels, id: \.self) { level in
                Toggle(
                    String(format: "%g×", level),
                    isOn: Binding(
                        get: { abs(cue.zoom - level) < 0.01 },
                        set: { _ in edit("Change Zoom Level") { $0.zoom = level } }
                    )
                )
            }
        }

        Menu("Looks At") {
            ForEach(ZoomAnchorMode.allCases, id: \.self) { mode in
                Toggle(
                    mode.focusTitle,
                    isOn: Binding(
                        get: { cue.anchorMode == mode },
                        set: { _ in edit("Change Camera Focus") { model.focus(&$0, on: mode) } }
                    )
                )
            }
        }

        if model.placedZoomCueCount > 1 {
            Button("Apply to All Zooms", systemImage: "square.on.square") {
                model.applyZoomSettingsToAll(from: cue)
            }
        }

        Divider()

        Button(
            cue.isEnabled ? "Turn Off This Zoom" : "Turn On This Zoom",
            systemImage: cue.isEnabled ? "eye.slash" : "eye"
        ) {
            edit(cue.isEnabled ? "Turn Off Zoom" : "Turn On Zoom") { $0.isEnabled.toggle() }
        }

        Button("Remove Zoom", systemImage: "trash", role: .destructive) {
            model.removeZoomCue(id: cue.id)
        }
    }

    private func edit(_ action: String, _ change: (inout ZoomCue) -> Void) {
        var updated = cue
        change(&updated)
        model.beginZoomCueEdit()
        model.updateZoomCue(updated)
        model.endZoomCueEdit(actionName: action)
    }
}

extension ZoomAnchorMode {
    var focusTitle: String {
        switch self {
        case .pointerAnchor: "Pointer"
        case .smartAnchor: "Smart"
        case .pinnedAnchor: "Fixed"
        }
    }
}

extension RecordingStudioModel {
    /// Changes what a zoom looks at. One set to a fixed point starts from
    /// where the pointer is.
    func focus(_ cue: inout ZoomCue, on mode: ZoomAnchorMode) {
        cue.anchorMode = mode
        if mode == .pinnedAnchor, let pointer = pointerLocation(at: currentTime) {
            cue.pinnedPoint = pointer
        }
    }
}
