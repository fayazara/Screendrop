import Foundation

/// What is under the pointer: shapes, the selection's handles, and the cursor that says which.
/// A press, the hover outline and the cursor all ask here, so they can't disagree.
extension AnnoEditor {
    /// How close to a line counts as on it, in view points.
    static let hitDistance = 8.0
    /// The same for the selection's corners and edges.
    private static let cornerReach = 9.0
    private static let edgeReach = 6.0
    /// Turning starts this far outside a corner.
    private static let rotateReach = 22.0

    // MARK: - Shapes

    /// The shape a click at a page point picks up.
    ///
    /// Paint under the pointer wins, topmost first. A line passing nearby beats paint below it,
    /// since a thin stroke is hard to hit; the edge of a solid shape nearby doesn't, or it would
    /// take clicks meant for what is next to it.
    func hitShape(at pagePoint: Vec) -> AnnoShape? {
        let margin = pageDistance(forScreen: Self.hitDistance)
        var nearLine: (shape: AnnoShape, distance: Double)?
        var nearSolid: (shape: AnnoShape, distance: Double)?
        for shape in hitOrder {
            let distance = distanceToPaint(shape, pagePoint)
            if distance <= 0 { return nearLine?.shape ?? shape }
            guard distance <= margin else { continue }
            if shape.isFilled {
                if distance < nearSolid?.distance ?? .infinity { nearSolid = (shape, distance) }
            } else if distance < nearLine?.distance ?? .infinity {
                nearLine = (shape, distance)
            }
        }
        return nearLine?.shape ?? nearSolid?.shape
    }

    /// Top to bottom as painted, with the highlights last: they are see-through where they are, so
    /// anything in one is what the pointer is on.
    private var hitOrder: [AnnoShape] {
        let shapes = document.shapes.reversed()
        return shapes.filter { !$0.isRedaction && !$0.isHighlight }
            + shapes.filter(\.isRedaction) + shapes.filter(\.isHighlight)
    }

    /// Page units from a point to the nearest paint, zero or less when it is on some.
    private func distanceToPaint(_ shape: AnnoShape, _ pagePoint: Vec) -> Double {
        let distance = document.geometry(shape).distanceToPoint(
            document.pointInShapeSpace(shape, pagePoint), hitInside: shape.isFilled
        )
        return shape.isFilled ? distance : distance - shape.strokeWidth / 2
    }

    /// Shapes overlapping a page-space box, for brush selection.
    func shapes(in box: Box) -> [AnnoShape] {
        let polygon = box.corners
        return document.shapes.filter { shape in
            let localPolygon = shape.pageTransform.inverse.applyToPoints(polygon)
            return document.geometry(shape).overlapsPolygon(localPolygon)
        }
    }

    // MARK: - The selection's frame

    /// A lone arrow has handles on its line instead of a frame round it.
    var selectedArrow: AnnoShape? {
        guard selectedIds.count == 1, let shape = selectedShapes.first, shape.isArrow else { return nil }
        return shape
    }

    /// Whether a point is inside the frame of a selection that can be dragged by its empty middle.
    func isInsideSelection(_ pagePoint: Vec) -> Bool {
        guard selectedArrow == nil, let bounds = selectionBounds else { return false }
        return pointInPolygon(pagePoint, bounds.pageCorners)
    }

    /// Whether the frame shows handles at all.
    var showsHandles: Bool { tool == .select && editingTextId == nil && !selectedIds.isEmpty }

    /// An arrow's handles sit on its visible ends, not on the hidden point inside a shape it is
    /// attached to: the tip is what one reaches for.
    func arrowHandles(_ shape: AnnoShape) -> [(handle: AnnoSelectionHandle, page: Vec)] {
        guard let info = document.arrowInfo(shape.id) else { return [] }
        let toPage = shape.pageTransform
        return [
            (.arrowStart, toPage.applyToPoint(info.start.point)),
            (.arrowEnd, toPage.applyToPoint(info.end.point)),
            (.arrowMiddle, toPage.applyToPoint(info.middle)),
        ]
    }

    /// Which selection handle, if any, is under a page point. Distances are in view points, so
    /// handles are as easy to grab at every zoom level.
    func handle(at pagePoint: Vec) -> AnnoSelectionHandle? {
        guard showsHandles, let bounds = selectionBounds else { return nil }
        let scale = viewport.scale

        if let arrow = selectedArrow {
            return arrowHandles(arrow)
                .map { ($0.handle, Vec.dist($0.page, pagePoint) * scale) }
                .filter { $0.1 <= Self.cornerReach }
                .min { $0.1 < $1.1 }?.0
        }

        let local = bounds.transform.inverse.applyToPoint(pagePoint)
        let p = Vec((local.x - bounds.box.x) * scale, (local.y - bounds.box.y) * scale)
        let w = bounds.box.w * scale, h = bounds.box.h * scale
        let isInside = p.x > 0 && p.x < w && p.y > 0 && p.y < h
        // On a small shape the handles leave the middle free to move it by.
        let inward = Swift.min(w, h) / 4

        let corners = AnnoSelectionHandle.corners.map { handle in
            (handle, Vec.dist(p, Vec(handle.position!.x * w, handle.position!.y * h)))
        }
        let nearest = corners.min { $0.1 < $1.1 }!
        if nearest.1 <= (isInside ? Swift.min(Self.cornerReach, inward) : Self.cornerReach) { return nearest.0 }

        let reach = isInside ? Swift.min(Self.edgeReach, inward) : Self.edgeReach
        for edge in edgeHandles {
            let along = edge.scalesX ? p.y >= 0 && p.y <= h : p.x >= 0 && p.x <= w
            let away = edge.scalesX ? abs(p.x - edge.position!.x * w) : abs(p.y - edge.position!.y * h)
            if along, away <= reach { return edge }
        }

        // Turning gives way to a shape that happens to sit by the corner.
        if !isInside, nearest.1 <= Self.rotateReach,
           hitShape(at: pagePoint).map({ selectedIds.contains($0.id) }) ?? true {
            return .rotate(corner: AnnoSelectionHandle.corners.firstIndex(of: nearest.0)!)
        }
        return nil
    }

    /// The sides that mean something for what is selected.
    private var edgeHandles: [AnnoSelectionHandle] {
        guard selectedIds.count == 1, let shape = selectedShapes.first else { return AnnoSelectionHandle.edges }
        switch shape.kind {
        // Dragging a side sets the width the text wraps into; its height follows.
        case .text: return [.left, .right]
        case .numbered, .pointer: return []
        default: return AnnoSelectionHandle.edges
        }
    }

    // MARK: - Hover and cursor

    /// Follows the pointer while no button is down.
    func pointerHovered(_ pointer: PointerInfo?) {
        guard let pointer, interaction.isIdle, editingTextId == nil else { return setHovered(nil) }
        switch tool {
        case .select:
            setHovered(handle(at: pointer.pagePoint) == nil ? hitShape(at: pointer.pagePoint)?.id : nil)
        case .text:
            let hit = hitShape(at: pointer.pagePoint)
            setHovered(hit?.isText == true ? hit?.id : nil)
        default:
            setHovered(nil)
        }
    }

    func cursor(at pointer: PointerInfo) -> AnnoCursor {
        switch interaction {
        case .translating: return .moving
        case let .resizing(drag): return cursor(for: drag.handle, bounds: drag.bounds)
        case let .rotating(drag):
            return .rotate(Vec.angle(drag.center, pointer.pagePoint))
        case .draggingArrowHandle: return .moving
        case .brushing: return .arrow
        case .drawing, .creatingBox, .creatingText, .creatingArrow: return .place
        case let .pointing(press):
            if case let .handle(handle) = press.target, let bounds = selectionBounds {
                return cursor(for: handle, bounds: bounds)
            }
        case .idle, .finished: break
        }

        switch tool {
        case .select:
            if let handle = handle(at: pointer.pagePoint), let bounds = selectionBounds {
                return cursor(for: handle, bounds: bounds)
            }
            return hitShape(at: pointer.pagePoint) != nil || isInsideSelection(pointer.pagePoint) ? .move : .arrow
        case .text:
            return .text
        default:
            return .place
        }
    }

    private func cursor(for handle: AnnoSelectionHandle, bounds: AnnoSelectionBounds) -> AnnoCursor {
        if case let .rotate(corner) = handle {
            let position = AnnoSelectionHandle.corners[corner].position!
            return .rotate(atan2(position.y - 0.5, position.x - 0.5) + bounds.rotation)
        }
        guard let position = handle.position else { return .move }
        return .resize(atan2(position.y - 0.5, position.x - 0.5) + bounds.rotation)
    }
}
