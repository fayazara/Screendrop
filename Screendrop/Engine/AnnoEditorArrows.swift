import Foundation

/// Drawing arrows, dragging their ends and bow, and attaching them to other shapes.
extension AnnoEditor {
    // MARK: - Drawing

    func beginArrow(_ start: PointerInfo) {
        beginStep()
        let start = limited(start)
        var props = ArrowProps()
        props.start = Vec(0, 0)
        props.end = Vec(0, 0)
        props.arrowheadStart = tool == .line ? .none : currentArrowheadStart
        props.arrowheadEnd = tool == .line ? .none : currentArrowheadEnd
        props.swatch = currentSwatch
        props.strokeWidth = pageStrokeWidth(currentStrokeWidth)
        let shape = AnnoShape(x: start.pagePoint.x, y: start.pagePoint.y, kind: .arrow(props))
        document.add(shape)
        setInteraction(.creatingArrow(id: shape.id, start: start.pagePoint))
    }

    func stretchArrow(_ id: AnnoShapeID, from start: Vec, to pointer: PointerInfo) {
        let end = pointer.shift ? Self.stepped(limited(pointer).pagePoint, around: start) : limited(pointer).pagePoint
        updateArrow(id) { props, toLocal in props.end = toLocal.applyToPoint(end) }
        // Both ends every time: one inside the shape the other is on points at something in it.
        let from = pointer.isFree ? nil : bindingTarget(at: start, excluding: id)
        let to = pointer.isFree ? nil : bindingTarget(at: end, excluding: id)
        let isSame = from != nil && from?.id == to?.id
        attach(id, .start, to: isSame ? nil : from, at: start, isExact: false)
        attach(id, .end, to: isSame ? nil : to, at: end, isExact: pointer.alt)
        setHintedBinding(isSame ? nil : to?.id)
    }

    /// The nearest point on a whole step of 15° around another.
    static func stepped(_ point: Vec, around center: Vec) -> Vec {
        let delta = Vec.sub(point, center), step = PI / 12
        guard delta.len > 0 else { return point }
        return Vec.add(center, Vec.fromAngle((atan2(delta.y, delta.x) / step).rounded() * step, delta.len))
    }

    private func updateArrow(_ id: AnnoShapeID, _ change: (inout ArrowProps, _ toLocal: Mat) -> Void) {
        document.update(id) { shape in
            guard case var .arrow(props) = shape.kind else { return }
            change(&props, shape.pageTransform.inverse)
            shape.kind = .arrow(props)
        }
    }

    // MARK: - Attaching

    /// The shape an arrow's end would attach to. A solid shape takes one dropped anywhere on it; a
    /// hollow one only near its line, since inside it the arrow points at the screenshot.
    private func bindingTarget(at page: Vec, excluding arrow: AnnoShapeID) -> AnnoShape? {
        let margin = pageDistance(forScreen: Self.hitDistance)
        return document.shapes.last { shape in
            guard shape.id != arrow, !shape.isArrow, !shape.isImage, !shape.isHighlight, !shape.isRedaction else { return false }
            let distance = document.geometry(shape).distanceToPoint(
                document.pointInShapeSpace(shape, page), hitInside: shape.isFilled
            )
            return distance <= margin
        }
    }

    private func attach(_ id: AnnoShapeID, _ terminal: ArrowTerminal, to target: AnnoShape?, at page: Vec, isExact: Bool) {
        let current = document.arrowBindings(id)
        guard let target else {
            if (terminal == .start ? current.start : current.end) != nil {
                document.removeBinding(arrowId: id, terminal: terminal)
            }
            return
        }
        let bounds = document.geometry(target).bounds
        let local = document.pointInShapeSpace(target, page)
        let anchor = Vec(
            bounds.w == 0 ? 0.5 : (local.x - bounds.x) / bounds.w,
            bounds.h == 0 ? 0.5 : (local.y - bounds.y) / bounds.h
        )
        // Dropped about the middle it means the middle, and keeps aiming there as things move.
        let isCentered = target.isFilled && abs(anchor.x - 0.5) < 0.2 && abs(anchor.y - 0.5) < 0.2
        document.setBinding(ArrowBinding(
            arrowId: id,
            toId: target.id,
            terminal: terminal,
            normalizedAnchor: anchor,
            isPrecise: isExact || !isCentered,
            isExact: isExact
        ))
    }

    /// Lets arrows go of shapes that aren't in the same set, leaving them drawn exactly as they
    /// are.
    func detachArrows(_ ids: Set<AnnoShapeID>) {
        for id in ids {
            let loose = document.bindings(from: id).filter { !ids.contains($0.toId) }
            if !loose.isEmpty { detach(id, loose.map(\.terminal)) }
        }
    }

    /// Lets go of shapes that are about to be deleted.
    func detachArrows(from targets: Set<AnnoShapeID>) {
        let loose = document.bindings.filter { targets.contains($0.toId) && !targets.contains($0.arrowId) }
        for (id, bindings) in Dictionary(grouping: loose, by: \.arrowId) { detach(id, bindings.map(\.terminal)) }
    }

    private func detach(_ id: AnnoShapeID, _ terminals: [ArrowTerminal]) {
        guard let info = document.arrowInfo(id) else { return }
        // The visible tips become the arrow's own ends.
        let start = terminals.contains(.start) ? info.start.point : info.start.handle
        let end = terminals.contains(.end) ? info.end.point : info.end.handle
        updateArrow(id) { props, _ in
            props.start = start
            props.end = end
            if let arc = info.handleArc {
                // The same circle, over the shorter piece that was showing.
                let a = Vec.angle(arc.center, start), b = Vec.angle(arc.center, end)
                let angle = props.bend < 0 ? clockwiseAngleDist(a, b) : counterClockwiseAngleDist(a, b)
                let bow = arc.radius * (1 - cos(angle / 2))
                props.bend = props.bend < 0 ? -bow : bow
            }
        }
        for terminal in terminals { document.removeBinding(arrowId: id, terminal: terminal) }
    }

    // MARK: - Handles

    func beginArrowHandle(_ handle: AnnoSelectionHandle, _ start: PointerInfo) {
        guard let arrow = selectedArrow, let props = arrow.arrowProps,
              let at = arrowHandles(arrow).first(where: { $0.handle == handle })?.page
        else { return setInteraction(.finished) }
        beginStep()
        setInteraction(.draggingArrowHandle(AnnoArrowHandleDrag(
            id: arrow.id,
            handle: handle,
            start: start.pagePoint,
            grab: Vec.sub(at, start.pagePoint),
            bend: props.bend
        )))
    }

    func dragArrowHandle(_ drag: AnnoArrowHandleDrag, to pointer: PointerInfo) {
        guard let shape = document.shape(drag.id), let info = document.arrowInfo(drag.id) else { return }
        if drag.handle == .arrowMiddle {
            bow(drag, info: info, shape: shape, to: pointer)
            return
        }
        let isStart = drag.handle == .arrowStart
        let terminal: ArrowTerminal = isStart ? .start : .end
        var held = pointer
        held.pagePoint = Vec.add(pointer.pagePoint, drag.grab)
        var page = limited(held).pagePoint
        if pointer.shift {
            let other = shape.pageTransform.applyToPoint(isStart ? info.end.point : info.start.point)
            page = Self.stepped(page, around: other)
        }
        updateArrow(drag.id) { props, toLocal in
            if isStart { props.start = toLocal.applyToPoint(page) } else { props.end = toLocal.applyToPoint(page) }
        }
        var target = pointer.isFree ? nil : bindingTarget(at: page, excluding: drag.id)
        let bindings = document.arrowBindings(drag.id)
        if let target_ = target, target_.id == (isStart ? bindings.end : bindings.start)?.toId { target = nil }
        attach(drag.id, terminal, to: target, at: page, isExact: pointer.alt)
        setHintedBinding(target?.id)
    }

    /// Bends the arrow by as much as its middle was pulled sideways.
    private func bow(_ drag: AnnoArrowHandleDrag, info: ArrowInfo, shape: AnnoShape, to pointer: PointerInfo) {
        let across = Vec.sub(info.end.handle, info.start.handle)
        guard across.len > 0 else { return }
        let toLocal = shape.pageTransform.inverse
        let pulled = Vec.sub(toLocal.applyToPoint(pointer.pagePoint), toLocal.applyToPoint(drag.start))
        let side = across.uni.per
        var bend = drag.bend - (pulled.x * side.x + pulled.y * side.y)
        if abs(bend) < Swift.max(ArrowConstants.minArrowBend, pageDistance(forScreen: 5)) { bend = 0 }
        updateArrow(drag.id) { props, _ in props.bend = bend }
    }

    /// How far off the straight line between two points a third one is, as an arrow's bend.
    static func bend(from start: Vec, to end: Vec, through middle: Vec) -> Double {
        let side = Vec.sub(end, start).uni.per, off = Vec.sub(middle, Vec.med(start, end))
        return -(off.x * side.x + off.y * side.y)
    }

    /// A double click on a handle: an end gains or loses its head, the middle straightens.
    func toggleArrowHandle(_ id: AnnoShapeID, _ handle: AnnoSelectionHandle) {
        applyStyleToSelection { shape in
            guard case var .arrow(props) = shape.kind else { return }
            switch handle {
            case .arrowStart: props.arrowheadStart = props.arrowheadStart == .none ? .arrow : .none
            case .arrowEnd: props.arrowheadEnd = props.arrowheadEnd == .none ? .arrow : .none
            default: props.bend = 0
            }
            shape.kind = .arrow(props)
        }
    }
}
