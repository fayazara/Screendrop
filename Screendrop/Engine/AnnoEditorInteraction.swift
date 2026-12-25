import Foundation

/// The pointer state machine: what a press starts, how a drag updates it, and what a release
/// commits. The drags themselves are in `AnnoEditorTransform.swift` (move, resize, turn),
/// `AnnoEditorArrows.swift` and `AnnoEditorText.swift`.
///
/// After tldraw's select tool: a press only points at something; the drag starts once the pointer
/// has moved `dragDistance`, from where the press was.
extension AnnoEditor {
    /// How far the pointer moves before a press is a drag, in view points.
    static let dragDistance = 3.0

    // MARK: - Down

    func pointerDown(_ pointer: PointerInfo) {
        // A release that never came: whatever it was, it's over.
        if !interaction.isIdle { cancelInteraction() }
        setHovered(nil)

        // The text view takes the presses inside it, so this one is outside and closes it.
        let closedText = editingTextId != nil
        stopEditingText()

        let isDouble = lastPressCanDouble && tool == .select
            && pointer.clickCount > 0 && pointer.clickCount.isMultiple(of: 2)
            && !pointer.shift && !pointer.alt && !pointer.isFree
        lastPressCanDouble = tool == .select && !closedText

        if isDouble {
            setInteraction(.finished)
            doubleClick(pointer)
            notifyChanged()
            return
        }

        switch tool {
        case .select:
            setInteraction(.pointing(AnnoPress(target: pressTarget(pointer), start: pointer)))
        // Outside the picture there is nothing to put them on.
        case .freehand where !isOnPage(pointer), .numberedCircle where !isOnPage(pointer), .text where !isOnPage(pointer):
            setInteraction(.finished)
        case .freehand:
            beginDrawing(pointer)
        case .numberedCircle:
            placeNumberedCircle(pointer)
        case .text:
            // Clicking existing text edits it, with the caret where the click was.
            if let shape = hitShape(at: pointer.pagePoint), shape.isText {
                setInteraction(.finished)
                startEditingText(shape.id, selecting: .at(pointer.pagePoint))
            } else {
                setInteraction(.pointing(AnnoPress(target: .create, start: pointer)))
            }
        case .rectangle, .filledRectangle, .ellipse, .highlight, .blur, .pixelate, .line, .arrow:
            setInteraction(.pointing(AnnoPress(target: .create, start: pointer)))
        }
        notifyChanged()
    }

    /// Whether a point is in what an export contains.
    private func isOnPage(_ pointer: PointerInfo) -> Bool { pageLimits?.contains(pointer.pagePoint) ?? true }

    /// What a press with the select tool is on, selecting it where that can't wait for the release.
    private func pressTarget(_ pointer: PointerInfo) -> AnnoPress.Target {
        if let handle = handle(at: pointer.pagePoint) { return .handle(handle) }

        if let shape = hitShape(at: pointer.pagePoint) {
            let wasSelected = selectedIds.contains(shape.id)
            if pointer.shift {
                selectedIds.insert(shape.id)
            } else if !wasSelected {
                // Inside a group of selected shapes the press may be the start of moving them
                // all, so picking this one waits for the release.
                if selectedIds.count > 1, isInsideSelection(pointer.pagePoint) {
                    return .shape(shape.id, wasSelected: true)
                }
                selectedIds = [shape.id]
            }
            return .shape(shape.id, wasSelected: wasSelected)
        }

        if isInsideSelection(pointer.pagePoint) { return .selection }
        if !pointer.shift { selectedIds.removeAll() }
        return .canvas
    }

    // MARK: - Double click

    private func doubleClick(_ pointer: PointerInfo) {
        let point = pointer.pagePoint
        let handle = handle(at: point)

        if let arrow = selectedArrow, let handle {
            toggleArrowHandle(arrow.id, handle)
            return
        }
        // A side of wrapped text lets it run to its own width again.
        if handle == .left || handle == .right, let shape = selectedShapes.first, selectedIds.count == 1,
           let props = shape.textProps, !props.autoSize {
            applyStyleToSelection { shape in
                var props = props
                props.autoSize = true
                shape.kind = .text(props)
            }
            return
        }
        // A small text can lie under its own handles, so the selection comes first.
        if selectedIds.count == 1, let shape = selectedShapes.first, shape.isTypable, isInsideSelection(point) {
            startEditingText(shape.id)
            return
        }
        if let shape = hitShape(at: point) {
            selectedIds = [shape.id]
            if shape.isTypable { startEditingText(shape.id) }
            return
        }
        // Empty screenshot: start typing there.
        guard handle == nil, !isInsideSelection(point), isOnPage(pointer) else { return }
        createText(at: point)
    }

    // MARK: - Move

    func pointerMove(_ pointer: PointerInfo) {
        if case let .pointing(press) = interaction {
            guard Vec.dist(press.start.screenPoint, pointer.screenPoint) >= Self.dragDistance else { return }
            beginDrag(press)
        }
        switch interaction {
        case .idle, .pointing, .finished:
            return
        case let .drawing(drag):
            draw(drag, to: pointer)
        case let .creatingBox(id, origin, last, snap):
            stretchBox(id, from: origin, last: last, snap: snap, to: pointer)
        case let .creatingText(id, origin):
            stretchText(id, from: origin, to: pointer)
        case let .creatingArrow(id, start):
            stretchArrow(id, from: start, to: pointer)
        case let .brushing(origin, base):
            let box = Box.fromPoints([origin, pointer.pagePoint])
            setBrush(box)
            selectedIds = base.union(shapes(in: box).map(\.id))
        case let .translating(drag):
            translate(drag, to: pointer)
        case let .resizing(drag):
            resize(drag, to: pointer)
        case let .rotating(drag):
            rotate(drag, to: pointer)
        case let .draggingArrowHandle(drag):
            dragArrowHandle(drag, to: pointer)
        }
        notifyChanged()
    }

    /// Turns a press into the drag it was the start of.
    private func beginDrag(_ press: AnnoPress) {
        let start = press.start
        switch press.target {
        case let .handle(handle):
            beginHandleDrag(handle, start)
        case .shape, .selection:
            // Shift may have taken the pressed shape out of the selection.
            if selectedIds.isEmpty { setInteraction(.finished) } else { beginTranslate(start) }
        case .canvas:
            setInteraction(.brushing(origin: start.pagePoint, base: selectedIds))
        case .create:
            switch tool {
            case .text: beginTextBox(start)
            case .line, .arrow: beginArrow(start)
            default: beginBox(start)
            }
        }
    }

    private func beginHandleDrag(_ handle: AnnoSelectionHandle, _ start: PointerInfo) {
        guard let bounds = selectionBounds else { return setInteraction(.finished) }
        switch handle {
        case .arrowStart, .arrowMiddle, .arrowEnd: beginArrowHandle(handle, start)
        case .rotate: beginRotate(bounds, start)
        default: beginResize(handle, bounds, start)
        }
    }

    // MARK: - Up

    func pointerUp(_ pointer: PointerInfo) {
        switch interaction {
        case .idle, .finished:
            break
        case let .pointing(press):
            click(press)
        case let .drawing(drag):
            finishDrawing(drag.id)
        case let .creatingBox(id, _, _, _), let .creatingArrow(id, _):
            finishCreating(id)
        case let .creatingText(id, _):
            setInteraction(.idle)
            endStep()
            startEditingText(id, isNew: true)
        case .brushing, .translating, .resizing, .rotating, .draggingArrowHandle:
            break
        }
        finishInteraction()
        endStep()
        notifyChanged()
    }

    /// A press and release in one place.
    private func click(_ press: AnnoPress) {
        let start = press.start
        switch press.target {
        case .canvas:
            break
        case .handle:
            // Handles lie over the lines they are on. Without a drag it was a click on the shape.
            if selectedArrow == nil, let hit = hitShape(at: start.pagePoint) {
                clickShape(hit.id, wasSelected: selectedIds.contains(hit.id), isAdding: start.shift)
            }
        case let .shape(id, wasSelected):
            clickShape(id, wasSelected: wasSelected, isAdding: start.shift)
        case .selection:
            // Nothing was hit, so this is a click on nothing.
            if !start.shift { selectedIds.removeAll() }
        case .create:
            guard isOnPage(start) else { return }
            switch tool {
            case .text: createText(at: start.pagePoint)
            // An arrow needs somewhere to go.
            case .line, .arrow: break
            default: placeBox(around: start.pagePoint)
            }
        }
    }

    private func clickShape(_ id: AnnoShapeID, wasSelected: Bool, isAdding: Bool) {
        if !isAdding {
            selectedIds = [id]
        } else if wasSelected {
            selectedIds.remove(id)
        } else {
            selectedIds.insert(id)
        }
    }

    /// Selects a shape that was just drawn, ready to be adjusted.
    private func finishCreating(_ id: AnnoShapeID) {
        guard let shape = document.shape(id) else { return }
        if let props = shape.arrowProps, Vec.distMin(props.start, props.end, pageDistance(forScreen: Self.dragDistance)) {
            // Brought back to where it began.
            document.delete([id])
            return
        }
        tool = .select
        selectedIds = [id]
    }

    private func finishInteraction() {
        setInteraction(.idle)
        setBrush(nil)
        setHintedBinding(nil)
        setSnapGuides([])
    }

    /// Drops the drag under way and puts everything back as it was.
    func cancelInteraction() {
        guard !interaction.isIdle else { return }
        if case let .brushing(_, base) = interaction { selectedIds = base }
        finishInteraction()
        cancelStep()
        notifyChanged()
    }

    /// Escape: gives up one thing at a time. False when there is nothing left to give up.
    func escape() -> Bool {
        if !interaction.isIdle {
            cancelInteraction()
        } else if editingTextId != nil {
            stopEditingText()
        } else if tool != .select {
            tool = .select
            notifyChanged()
        } else if !selectedIds.isEmpty {
            selectedIds.removeAll()
            notifyChanged()
        } else {
            return false
        }
        return true
    }

    // MARK: - Freehand

    private func beginDrawing(_ pointer: PointerInfo) {
        beginStep()
        var props = DrawProps()
        props.swatch = currentSwatch
        props.strokeWidth = pageStrokeWidth(currentStrokeWidth)
        props.isPen = pointer.isPen
        props.points = [Vec(0, 0, pointer.isPen ? pointer.pressure : 0.5)]
        let shape = AnnoShape(x: pointer.pagePoint.x, y: pointer.pagePoint.y, kind: .draw(props))
        document.add(shape)
        setInteraction(.drawing(AnnoDrawingDrag(id: shape.id, origin: pointer.pagePoint)))
    }

    private func draw(_ drag: AnnoDrawingDrag, to pointer: PointerInfo) {
        let pointer = limited(pointer)
        guard let shape = document.shape(drag.id), var props = shape.drawProps, let last = props.points.last else { return }
        var drag = drag
        let local = Vec(
            pointer.pagePoint.x - drag.origin.x,
            pointer.pagePoint.y - drag.origin.y,
            pointer.isPen ? pointer.pressure : 0.5
        )
        if pointer.shift {
            // Shift pulls a straight line from where it was pressed.
            let kept = drag.straightFrom ?? props.points.count
            drag.straightFrom = kept
            props.points.removeLast(props.points.count - kept)
            let from = props.points[kept - 1]
            props.points += (1...8).map { step in
                let t = Double(step) / 8
                return Vec(from.x + (local.x - from.x) * t, from.y + (local.y - from.y) * t, local.z)
            }
        } else {
            drag.straightFrom = nil
            // Points on top of the last one add nothing and cost a run of the stroke pipeline.
            if Vec.distMin(last, local, 0.5) { return }
            props.points.append(local)
        }
        setInteraction(.drawing(drag))
        document.update(drag.id) { $0.kind = .draw(props) }
    }

    private func finishDrawing(_ id: AnnoShapeID) {
        document.update(id) { shape in
            guard case var .draw(props) = shape.kind else { return }
            props.isComplete = true
            // A stroke that returns near its own start closes.
            if props.points.count > 3, Vec.distMin(props.points[0], props.points[props.points.count - 1], props.strokeWidth * 2) {
                props.isClosed = true
            }
            shape.kind = .draw(props)
        }
    }

    // MARK: - Boxes

    /// The shape the current box tool draws, at a size.
    private func boxKind(width: Double, height: Double) -> AnnoShapeKind {
        switch tool {
        case .highlight:
            return .highlight(HighlightProps(w: width, h: height))
        case .blur, .pixelate:
            return .redaction(RedactionProps(
                kind: tool == .blur ? .blur : .pixelate, w: width, h: height, density: currentRedactionDensity
            ))
        default:
            var props = GeoProps()
            props.geo = tool == .ellipse ? .ellipse : .rectangle
            props.fill = tool == .filledRectangle ? .solid : .none
            props.swatch = currentSwatch
            props.strokeWidth = pageStrokeWidth(currentStrokeWidth)
            props.w = width
            props.h = height
            return .geo(props)
        }
    }

    private func beginBox(_ start: PointerInfo) {
        beginStep()
        let snap = snapEngine(excluding: [])
        var origin = limited(start).pagePoint
        if !start.isFree { origin = Vec.add(origin, snap.snap(origin, threshold: snapThreshold).delta) }
        origin = Vec(origin.x.rounded(), origin.y.rounded())
        let shape = AnnoShape(x: origin.x, y: origin.y, kind: boxKind(width: 1, height: 1))
        document.add(shape)
        setInteraction(.creatingBox(id: shape.id, origin: origin, last: start.pagePoint, snap: snap))
    }

    private func stretchBox(_ id: AnnoShapeID, from origin: Vec, last: Vec, snap: SnapEngine, to pointer: PointerInfo) {
        var origin = origin
        // The space bar moves what has been drawn so far.
        if pointer.space {
            let moved = Vec.sub(pointer.pagePoint, last)
            origin = Vec((origin.x + moved.x).rounded(), (origin.y + moved.y).rounded())
        }
        setInteraction(.creatingBox(id: id, origin: origin, last: pointer.pagePoint, snap: snap))

        var end = limited(pointer).pagePoint
        setSnapGuides([])
        if !pointer.isFree, !pointer.shift {
            let snapped = snap.snap(end, threshold: snapThreshold)
            end = Vec.add(end, snapped.delta)
            setSnapGuides(snapped.guides)
        }
        var dx = end.x.rounded() - origin.x, dy = end.y.rounded() - origin.y
        if pointer.shift {
            // A square or a circle, as large as fits between here and the edge.
            var side = Swift.max(abs(dx), abs(dy))
            if let limits = pageLimits {
                side = Swift.min(
                    side,
                    dx < 0 ? origin.x - limits.minX : limits.maxX - origin.x,
                    dy < 0 ? origin.y - limits.minY : limits.maxY - origin.y
                )
            }
            side = Swift.max(1, side.rounded(.down))
            dx = dx < 0 ? -side : side
            dy = dy < 0 ? -side : side
        }
        // ⌥ grows it from the middle.
        let near = pointer.alt ? Vec(origin.x - abs(dx), origin.y - abs(dy))
            : Vec(Swift.min(origin.x, origin.x + dx), Swift.min(origin.y, origin.y + dy))
        let scale = pointer.alt ? 2.0 : 1
        document.update(id) { shape in
            shape.x = near.x
            shape.y = near.y
            shape.setBoxSize(width: abs(dx) * scale, height: abs(dy) * scale)
        }
    }

    /// A click instead of a drag puts down a box of a useful size, where the click was.
    private func placeBox(around point: Vec) {
        beginStep()
        let side = Swift.max(48, Swift.max(viewport.imageSize.width, viewport.imageSize.height) * 0.08).rounded()
        let corner = keptInside(Box((point.x - side / 2).rounded(), (point.y - side / 2).rounded(), side, side))
        let shape = AnnoShape(x: corner.x, y: corner.y, kind: boxKind(width: side, height: side))
        document.add(shape)
        finishCreating(shape.id)
    }

    /// Where a new shape's corner goes so that all of it can be seen.
    func keptInside(_ box: Box) -> Vec {
        guard let limits = pageLimits else { return box.point }
        return Vec(
            Swift.max(limits.minX, Swift.min(box.x, limits.maxX - box.w)),
            Swift.max(limits.minY, Swift.min(box.y, limits.maxY - box.h))
        )
    }

    // MARK: - Numbered callout

    /// A callout goes down on the press and follows the pointer until it is let go. The tool stays
    /// in hand, for the next number.
    private func placeNumberedCircle(_ pointer: PointerInfo) {
        beginStep()
        var props = NumberedProps()
        props.swatch = currentSwatch
        props.value = nextNumberedValue
        let edge = Double(Swift.max(viewport.imageSize.width, viewport.imageSize.height))
        props.diameter = Swift.max(24, edge * 0.039)
        let corner = keptInside(Box(
            pointer.pagePoint.x - props.diameter / 2, pointer.pagePoint.y - props.diameter / 2,
            props.diameter, props.diameter
        ))
        let shape = AnnoShape(x: corner.x, y: corner.y, kind: .numbered(props))
        document.add(shape)
        selectedIds = [shape.id]
        // From here it is a press on the callout, so a click leaves it be and a drag moves it.
        setInteraction(.pointing(AnnoPress(target: .shape(shape.id, wasSelected: false), start: pointer)))
    }

    var nextNumberedValue: Int {
        (document.shapes.compactMap { $0.numberedProps?.value }.max() ?? 0) + 1
    }
}
