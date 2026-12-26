import CoreGraphics
import Foundation

/// Moving, resizing and turning what is selected. Every step is worked out from the document as it
/// was when the drag began, never from the step before, so nothing drifts and going back to where
/// the drag started is where it started.
extension AnnoEditor {
    // MARK: - Shared

    var snapThreshold: Double { pageDistance(forScreen: 5) }

    /// What a drag can line up with: the screenshot, and every shape with sides worth following.
    func snapEngine(excluding excluded: Set<AnnoShapeID>) -> SnapEngine {
        let siblings = document.shapes
            .filter { !excluded.contains($0.id) && !$0.isArrow && !$0.isPointer && $0.drawProps == nil }
            .compactMap { document.pageBounds($0.id) }
        let size = viewport.imageSize
        let image = size.width > 0 ? [Box(0, 0, Double(size.width), Double(size.height))] : []
        return SnapEngine(boxes: siblings + image, siblings: siblings)
    }

    /// A pointer held inside what an export contains, for the tools and handles that place a point.
    func limited(_ pointer: PointerInfo) -> PointerInfo {
        guard let limits = pageLimits else { return pointer }
        var pointer = pointer
        pointer.pagePoint = Vec(
            clamp(pointer.pagePoint.x, limits.minX, limits.maxX),
            clamp(pointer.pagePoint.y, limits.minY, limits.maxY)
        )
        return pointer
    }

    /// How much of a move keeps a box inside the limits. One already hanging over an edge can stay
    /// where it is or come in, but isn't pulled in.
    func limitedMove(_ move: Vec, of box: Box) -> Vec {
        guard let limits = pageLimits else { return move }
        func held(_ move: Double, _ toLow: Double, _ toHigh: Double) -> Double {
            clamp(move, Swift.min(toLow, toHigh, 0), Swift.max(toLow, toHigh, 0))
        }
        return Vec(
            held(move.x, limits.minX - box.minX, limits.maxX - box.maxX),
            held(move.y, limits.minY - box.minY, limits.maxY - box.maxY)
        )
    }

    // MARK: - Move

    func beginTranslate(_ start: PointerInfo) {
        beginStep()
        var drag = AnnoTranslateDrag(start: start.pagePoint, originals: selectedIds, before: document.snapshot())
        lift(&drag)
        setInteraction(.translating(drag))
    }

    /// Notes where everything selected starts from.
    private func lift(_ drag: inout AnnoTranslateDrag) {
        // An arrow moved away from what it is attached to lets go of it, or it wouldn't move.
        detachArrows(selectedIds)
        drag.positions = Dictionary(uniqueKeysWithValues: selectedShapes.map { ($0.id, Vec($0.x, $0.y)) })
        drag.constrainedBox = constrainedSelectionBounds
        drag.startBox = Box.common(selectedIds.compactMap { document.pageBounds($0) })
        drag.snap = snapEngine(excluding: selectedIds)
    }

    func translate(_ drag: AnnoTranslateDrag, to pointer: PointerInfo) {
        var drag = drag
        // ⌥ can be pressed or let go at any point of the drag.
        if pointer.alt != drag.isCopying {
            document.restore(drag.before)
            selectedIds = drag.originals
            if pointer.alt {
                let copies = insert(copyOf(drag.originals))
                if !copies.isEmpty { selectedIds = copies }
            }
            drag.isCopying = pointer.alt
            lift(&drag)
            setInteraction(.translating(drag))
        }

        var move = Vec.sub(pointer.pagePoint, drag.start)
        var xs = [0, 0.5, 1], ys = [0, 0.5, 1]
        if pointer.shift {
            if abs(move.x) > abs(move.y) { move.y = 0; ys = [] } else { move.x = 0; xs = [] }
        }
        var guides: [SnapGuide] = []
        var snapped = SnapEngine.Result()
        if !pointer.isFree {
            let box = Box(drag.startBox.x + move.x, drag.startBox.y + move.y, drag.startBox.w, drag.startBox.h)
            snapped = drag.snap.snap(box, threshold: snapThreshold, xs: xs, ys: ys)
            guides = snapped.guides
        }
        move = Vec(
            snapped.snappedX ? move.x + snapped.delta.x : move.x.rounded(),
            snapped.snappedY ? move.y + snapped.delta.y : move.y.rounded()
        )
        let held = drag.constrainedBox.map { limitedMove(move, of: $0) } ?? move
        // A guide for a place the limits kept it from would point at nothing.
        setSnapGuides(Vec.equals(held, move) ? guides : [])
        for (id, start) in drag.positions {
            document.update(id) { shape in
                shape.x = start.x + held.x
                shape.y = start.y + held.y
            }
        }
    }

    // MARK: - Resize

    func beginResize(_ handle: AnnoSelectionHandle, _ bounds: AnnoSelectionBounds, _ start: PointerInfo) {
        beginStep()
        detachArrows(selectedIds)
        let shapes = selectedShapes
        let position = handle.position ?? Vec(1, 1)
        // A lone one of these only comes in one shape. A text's sides wrap it instead.
        let keepsAspect = (shapes.count == 1 && shapes[0].keepsProportions && !(shapes[0].isText && !handle.scalesY))
            || (handle.isCorner && shapes.contains(where: { $0.isImage }))
        setInteraction(.resizing(AnnoResizeDrag(
            handle: handle,
            bounds: bounds,
            before: document.snapshot(),
            shapes: shapes,
            grab: Vec.sub(bounds.boxPoint(position), bounds.transform.inverse.applyToPoint(start.pagePoint)),
            keepsAspect: keepsAspect,
            snap: snapEngine(excluding: selectedIds)
        )))
    }

    func resize(_ drag: AnnoResizeDrag, to pointer: PointerInfo) {
        guard let position = drag.handle.position else { return }
        document.restore(drag.before)
        let handle = drag.handle, bounds = drag.bounds, box = bounds.box
        let isUpright = abs(bounds.rotation) < 1e-6
        // Dragging the side of a text sets the width it wraps into.
        let isWrapping = drag.shapes.count == 1 && drag.shapes[0].isText && !handle.scalesY
        let locksAspect = !isWrapping && (drag.keepsAspect || pointer.shift)

        // Where the dragged edge should be, in the selection's own space.
        var edge = Vec.add(bounds.transform.inverse.applyToPoint(pointer.pagePoint), drag.grab)
        var guides: [SnapGuide] = []
        if isUpright, !locksAspect {
            var page = bounds.transform.applyToPoint(edge)
            var snapped = SnapEngine.Result()
            if !pointer.isFree {
                snapped = drag.snap.snap(page, threshold: snapThreshold, x: handle.scalesX, y: handle.scalesY)
                guides = snapped.guides
            }
            page = Vec(
                snapped.snappedX ? page.x + snapped.delta.x : page.x.rounded(),
                snapped.snappedY ? page.y + snapped.delta.y : page.y.rounded()
            )
            edge = bounds.transform.inverse.applyToPoint(page)
        } else if !isUpright, !drag.shapes[0].isImage {
            edge = Vec.add(bounds.transform.inverse.applyToPoint(limited(pointer).pagePoint), drag.grab)
        }

        // What stays put: the opposite side, or with ⌥ the middle.
        var fixed = pointer.alt ? Vec(0.5, 0.5) : Vec(1 - position.x, 1 - position.y)
        if !handle.scalesX { fixed.x = 0.5 }
        if !handle.scalesY { fixed.y = isWrapping ? 0 : 0.5 }
        let anchor = bounds.boxPoint(fixed), from = bounds.boxPoint(position)

        var scale = Vec(1, 1)
        if handle.scalesX, box.w > 0 { scale.x = (edge.x - anchor.x) / (from.x - anchor.x) }
        if handle.scalesY, box.h > 0 { scale.y = (edge.y - anchor.y) / (from.y - anchor.y) }

        // The selection anchor is shared, but only ordinary shapes must stay on the page.
        let constrained = drag.shapes.contains(where: { $0.isImage }) ? constrainedSelectionBounds : box
        let wanted = scale
        if locksAspect {
            var size = Swift.max(
                handle.scalesX && box.w > 0 ? abs(scale.x) : 0,
                handle.scalesY && box.h > 0 ? abs(scale.y) : 0
            )
            if isUpright, let box = constrained {
                size = Swift.min(
                    size,
                    largestScale(box.minX - anchor.x, box.maxX - anchor.x, bounds, anchor, \.x, scale.x < 0),
                    largestScale(box.minY - anchor.y, box.maxY - anchor.y, bounds, anchor, \.y, scale.y < 0)
                )
            }
            size = Swift.max(size, 1 / Swift.max(1, box.w, box.h))
            scale = Vec(scale.x < 0 ? -size : size, scale.y < 0 ? -size : size)
        } else {
            if isUpright, let box = constrained {
                scale.x = held(scale.x, largestScale(box.minX - anchor.x, box.maxX - anchor.x, bounds, anchor, \.x, scale.x < 0))
                scale.y = held(scale.y, largestScale(box.minY - anchor.y, box.maxY - anchor.y, bounds, anchor, \.y, scale.y < 0))
            }
            // Never thinner than a pixel.
            if box.w > 0, abs(scale.x) * box.w < 1 { scale.x = (scale.x < 0 ? -1 : 1) / box.w }
            if box.h > 0, abs(scale.y) * box.h < 1 { scale.y = (scale.y < 0 ? -1 : 1) / box.h }
        }
        setSnapGuides(Vec.equals(scale, wanted) ? guides : [])

        if isWrapping {
            wrapText(drag.shapes[0], width: box.w * Swift.max(0, scale.x), fixed: fixed)
        } else if drag.shapes.count == 1 {
            resizeAlone(drag.shapes[0], by: scale, fixed: fixed, bounds: bounds)
        } else {
            for shape in drag.shapes { resizeInGroup(shape, by: scale, anchor: anchor) }
        }
    }

    private func held(_ scale: Double, _ largest: Double) -> Double { clamp(scale, -largest, largest) }

    /// How far an axis can be scaled before the selection leaves the limits. Something already
    /// outside them can keep its size.
    private func largestScale(
        _ low: Double, _ high: Double,
        _ bounds: AnnoSelectionBounds, _ anchor: Vec, _ axis: KeyPath<Vec, Double>, _ isFlipped: Bool
    ) -> Double {
        guard let limits = pageLimits else { return .infinity }
        let at = bounds.transform.applyToPoint(anchor)[keyPath: axis]
        let toLow = at - limits.point[keyPath: axis]
        let toHigh = Vec(limits.maxX, limits.maxY)[keyPath: axis] - at
        // What reaches down and what reaches up, once flipped or not.
        let (down, up) = isFlipped ? (high, -low) : (-low, high)
        var largest = Double.infinity
        if down > 1e-9 { largest = Swift.min(largest, toLow / down) }
        if up > 1e-9 { largest = Swift.min(largest, toHigh / up) }
        return Swift.max(isFlipped ? 0 : 1, largest)
    }

    /// Scales one shape along its own sides, then puts the point that stays put back where it was.
    private func resizeAlone(_ shape: AnnoShape, by scale: Vec, fixed: Vec, bounds: AnnoSelectionBounds) {
        guard !shape.isMadeOfPoints else {
            let anchor = bounds.boxPoint(fixed)
            let stretch = Mat.multiply(
                Mat.multiply(bounds.transform, Mat.translate(anchor.x, anchor.y)),
                Mat.multiply(Mat.scale(scale.x, scale.y), Mat.multiply(Mat.translate(-anchor.x, -anchor.y), bounds.transform.inverse))
            )
            mapPoints(of: shape, through: stretch)
            return
        }
        var next = shape
        next.scaleContents(abs(scale.x), abs(scale.y))
        // Pulled past the far side, the box continues on the other side of it.
        let held = Vec(scale.x < 0 ? 1 - fixed.x : fixed.x, scale.y < 0 ? 1 - fixed.y : fixed.y)
        place(next, held, at: bounds.pagePoint(fixed))
    }

    /// Scales one shape of several, which share an upright frame.
    private func resizeInGroup(_ shape: AnnoShape, by scale: Vec, anchor: Vec) {
        let stretch = Mat.multiply(
            Mat.translate(anchor.x, anchor.y),
            Mat.multiply(Mat.scale(scale.x, scale.y), Mat.translate(-anchor.x, -anchor.y))
        )
        guard !shape.isMadeOfPoints else { return mapPoints(of: shape, through: stretch) }
        // A turned shape takes some of each scale on each of its sides.
        let c = abs(cos(shape.rotation)), s = abs(sin(shape.rotation))
        let sx = abs(scale.x), sy = abs(scale.y)
        var next = shape
        if (scale.x < 0) != (scale.y < 0) { next.rotation = -shape.rotation }
        if shape.keepsProportions {
            next.scaleContents(Swift.min(sx, sy), Swift.min(sx, sy))
        } else {
            next.scaleContents((sx * c * c + sy * s * s), (sy * c * c + sx * s * s))
        }
        let center = shape.pageTransform.applyToPoint(document.geometry(shape).bounds.center)
        place(next, Vec(0.5, 0.5), at: stretch.applyToPoint(center))
    }

    /// Positions a shape so that a point of its box, in 0...1, lands on a page point.
    private func place(_ shape: AnnoShape, _ normalized: Vec, at page: Vec) {
        document.update(shape)
        let bounds = document.geometry(shape).bounds
        let local = Vec(bounds.x + bounds.w * normalized.x, bounds.y + bounds.h * normalized.y)
        let offset = Vec.rot(local, shape.rotation)
        document.update(shape.id) { shape in
            shape.x = page.x - offset.x
            shape.y = page.y - offset.y
        }
    }

    /// Moves every point a stroke or an arrow is made of.
    private func mapPoints(of shape: AnnoShape, through map: Mat) {
        var next = shape
        let origin = map.applyToPoint(Vec(shape.x, shape.y))
        next.x = origin.x
        next.y = origin.y
        let toLocal = Mat.multiply(next.pageTransform.inverse, Mat.multiply(map, shape.pageTransform))
        switch shape.kind {
        case var .draw(props):
            props.points = props.points.map(toLocal.applyToPoint)
            next.kind = .draw(props)
        case var .arrow(props):
            let ends = ArrowShared.terminalsInArrowSpace(document, shape, document.arrowBindings(shape.id))
            props.start = toLocal.applyToPoint(ends.start)
            props.end = toLocal.applyToPoint(ends.end)
            if props.bend != 0 {
                // The bow goes wherever its middle goes, which also turns it over in a mirror.
                let across = Vec.sub(ends.end, ends.start).uni.per
                let middle = toLocal.applyToPoint(Vec.add(Vec.med(ends.start, ends.end), Vec.mul(across, -props.bend)))
                props.bend = Self.bend(from: props.start, to: props.end, through: middle)
            }
            next.kind = .arrow(props)
        default:
            break
        }
        document.update(next)
    }

    private func wrapText(_ shape: AnnoShape, width: Double, fixed: Vec) {
        guard var props = shape.textProps else { return }
        let anchor = Vec(fixed.x * document.geometry(shape).bounds.w, 0)
        props.w = Swift.max(TextMeasure.minWidth, width.rounded())
        props.autoSize = false
        var next = shape
        next.kind = .text(props)
        place(next, fixed, at: shape.pageTransform.applyToPoint(anchor))
    }

    // MARK: - Turn

    func beginRotate(_ bounds: AnnoSelectionBounds, _ start: PointerInfo) {
        beginStep()
        detachArrows(selectedIds)
        setInteraction(.rotating(AnnoRotateDrag(
            center: bounds.pageCenter,
            startAngle: Vec.angle(bounds.pageCenter, start.pagePoint),
            before: document.snapshot(),
            baseRotation: bounds.rotation
        )))
    }

    func rotate(_ drag: AnnoRotateDrag, to pointer: PointerInfo) {
        document.restore(drag.before)
        var turn = Vec.angle(drag.center, pointer.pagePoint) - drag.startAngle
        if pointer.shift {
            let step = PI / 12
            turn = ((drag.baseRotation + turn) / step).rounded() * step - drag.baseRotation
        }
        for id in selectedIds {
            document.update(id) { shape in
                let origin = Vec.rotWith(Vec(shape.x, shape.y), drag.center, turn)
                shape.x = origin.x
                shape.y = origin.y
                // Kept in -π...π, and exactly straight when it is meant to be.
                let rotation = atan2(sin(shape.rotation + turn), cos(shape.rotation + turn))
                shape.rotation = abs(rotation) < 1e-9 ? 0 : rotation
            }
        }
    }
}

// MARK: - Shapes

nonisolated extension AnnoShape {
    /// A stroke or an arrow, resized by moving its points. The rest are boxes.
    var isMadeOfPoints: Bool { drawProps != nil || isArrow }

    /// Shapes that can't be stretched one way only.
    var keepsProportions: Bool {
        switch kind {
        case .text, .numbered, .pointer: true
        default: false
        }
    }

    mutating func setBoxSize(width: Double, height: Double) {
        let w = Swift.max(1, width), h = Swift.max(1, height)
        switch kind {
        case var .geo(p): p.w = w; p.h = h; kind = .geo(p)
        case var .redaction(p): p.w = w; p.h = h; kind = .redaction(p)
        case var .highlight(p): p.w = w; p.h = h; kind = .highlight(p)
        default: break
        }
    }

    /// Scales what is in a box-like shape, leaving where it sits alone.
    mutating func scaleContents(_ sx: Double, _ sy: Double) {
        let uniform = Swift.min(sx, sy)
        switch kind {
        case let .geo(p): setBoxSize(width: p.w * sx, height: p.h * sy)
        case let .redaction(p): setBoxSize(width: p.w * sx, height: p.h * sy)
        case let .highlight(p): setBoxSize(width: p.w * sx, height: p.h * sy)
        case var .image(p):
            p.w *= sx
            p.h *= sy
            kind = .image(p)
        case var .numbered(p):
            p.diameter = Swift.max(8, p.diameter * uniform)
            kind = .numbered(p)
        case var .pointer(p):
            p.scale = clamp(p.scale * uniform, PointerProps.scaleRange.lowerBound, PointerProps.scaleRange.upperBound)
            kind = .pointer(p)
        case var .text(p):
            p.fontSize = Swift.max(4, p.fontSize * uniform)
            if !p.autoSize { p.w = Swift.max(TextMeasure.minWidth, p.w * uniform) }
            kind = .text(p)
        case .draw, .arrow:
            break
        }
    }
}
