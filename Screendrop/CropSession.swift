//
//  CropSession.swift
//  Screendrop
//
//  One visit to crop mode, in the screenshot editor or in Studio: the
//  selection, its ratio, the drag in progress and what it is held to. The
//  session owns hit testing as well as the geometry, so the pointer, a press
//  and the drawn handles agree on what sits where.
//
//  Everything is in the picture's own pixels. Pointers arrive in view points
//  with the frame the whole picture is drawn at, so zooming or scrolling
//  during a drag keeps the edge under the pointer.
//

import AppKit
import Observation

@Observable
final class CropSession {
    /// Smallest selection edge, in pixels.
    static let minimumPixels: CGFloat = 24
    /// How near, in view points, an edge is pulled to a line in the picture.
    static let snapRadius: CGFloat = 7

    /// The whole picture.
    let bounds: CGRect
    /// The selection, on whole pixels.
    private(set) var rect: CGRect
    private(set) var aspect: CropAspectRatio = .freeform
    private(set) var drag: CropDrag?
    /// The lines the dragged edges are held to.
    private(set) var snappedX: CGFloat?
    private(set) var snappedY: CGFloat?
    /// The picture's lines, once they are loaded.
    @ObservationIgnored var edges: CropEdgeMap?
    /// Where the picture was at the drag's last step.
    @ObservationIgnored private var lastFrame = CGRect.zero

    init(size: CGSize, selection: CGRect? = nil) {
        bounds = CGRect(origin: .zero, size: size)
        rect = bounds
        if let selection { rect = CropGeometry.snapped(selection, in: bounds) }
    }

    var isDragging: Bool { drag != nil }

    private var ratio: CGFloat? { aspect.pixelRatio(imageSize: bounds.size) }

    private var minimumSize: CGSize {
        CGSize(width: min(Self.minimumPixels, bounds.width), height: min(Self.minimumPixels, bounds.height))
    }

    // MARK: Commands

    /// The whole picture, or as much of it as the ratio allows.
    func reset() {
        rect = ratio.map { CropGeometry.snapped(CropGeometry.largest(aspect: $0, in: bounds), in: bounds) } ?? bounds
    }

    func setAspect(_ aspect: CropAspectRatio) {
        self.aspect = aspect
        guard let ratio else { return }
        rect = CropGeometry.snapped(CropGeometry.reshaped(rect, aspect: ratio, in: bounds, minimumSize: minimumSize), in: bounds)
    }

    /// A typed size, about the selection's middle. With a ratio, the other
    /// side follows.
    func setSize(width: CGFloat? = nil, height: CGFloat? = nil) {
        guard drag == nil else { return }
        var size = CGSize(width: width ?? rect.width, height: height ?? rect.height)
        guard size.width.isFinite, size.height.isFinite else { return }
        if let ratio {
            if width == nil { size.width = size.height * ratio } else { size.height = size.width / ratio }
            let least = max(minimumSize.width / size.width, minimumSize.height / size.height)
            let most = min(bounds.width / size.width, bounds.height / size.height)
            let fit = min(max(1, least), most)
            size = CGSize(width: size.width * fit, height: size.height * fit)
        } else {
            size.width = min(max(size.width, minimumSize.width), bounds.width)
            size.height = min(max(size.height, minimumSize.height), bounds.height)
        }
        // The corner is put on a pixel first, so rounding can't take one off the size.
        let origin = CGPoint(x: (rect.midX - size.width / 2).rounded(), y: (rect.midY - size.height / 2).rounded())
        rect = CropGeometry.snapped(
            CropGeometry.move(CGRect(origin: origin, size: size), by: .zero, in: bounds), in: bounds
        )
    }

    /// Arrow keys: moves the selection by whole pixels.
    func nudge(by delta: CGSize) {
        guard drag == nil else { return }
        rect = CropGeometry.snapped(CropGeometry.move(rect, by: delta, in: bounds), in: bounds)
    }

    // MARK: On screen

    /// The selection in view points, for a picture drawn at `frame`.
    func viewRect(in frame: CGRect) -> CGRect {
        guard bounds.width > 0, bounds.height > 0 else { return .zero }
        let scaleX = frame.width / bounds.width, scaleY = frame.height / bounds.height
        return CGRect(
            x: frame.minX + rect.minX * scaleX, y: frame.minY + rect.minY * scaleY,
            width: rect.width * scaleX, height: rect.height * scaleY
        )
    }

    /// The drag's own cursor while dragging, so a fast pointer can't flicker
    /// it through other zones; otherwise that of whatever a press would grab.
    func cursor(at pointer: CGPoint, in frame: CGRect) -> NSCursor {
        switch drag?.target ?? CropHitTest.target(at: pointer, box: viewRect(in: frame)) {
        case .handle(let handle): .frameResize(position: handle.frameResizePosition, directions: .all)
        case .move: isDragging ? .closedHand : .openHand
        case .newSelection: .crosshair
        }
    }

    // MARK: Dragging

    func beginDrag(at pointer: CGPoint, in frame: CGRect) {
        guard let point = pixel(at: pointer, in: frame) else { return }
        lastFrame = frame
        drag = CropDrag(
            target: CropHitTest.target(at: pointer, box: viewRect(in: frame)),
            startRect: rect, startPoint: point, startPointer: pointer, pointer: pointer
        )
    }

    /// Without a pointer or a frame, goes over the drag again where it is:
    /// the view scrolled, or a modifier key changed.
    func updateDrag(
        to pointer: CGPoint? = nil, in frame: CGRect? = nil, modifiers: NSEvent.ModifierFlags = NSEvent.modifierFlags
    ) {
        guard var drag else { return }
        let frame = frame ?? lastFrame
        lastFrame = frame
        if let pointer { drag.pointer = pointer }
        if !drag.hasTravelled {
            // A click leaves the selection alone.
            let least: CGFloat = drag.target == .newSelection ? 3 : 1
            drag.hasTravelled = hypot(drag.pointer.x - drag.startPointer.x, drag.pointer.y - drag.startPointer.y) >= least
        }
        self.drag = drag
        guard drag.hasTravelled, let point = pixel(at: drag.pointer, in: frame) else { return }

        let fromCenter = modifiers.contains(.option)
        let aspect = aspect(of: drag, isHeld: modifiers.contains(.shift))
        var translation = CGSize(width: point.x - drag.startPoint.x, height: point.y - drag.startPoint.y)
        func proposed() -> CGRect {
            drag.proposed(
                by: translation, in: bounds, aspect: aspect, minimumSize: minimumSize, fromCenter: fromCenter
            )
        }

        var next = proposed()
        var held: (x: CGFloat?, y: CGFloat?) = (nil, nil)
        if ScreendropPreferences.cropSnapsToEdges, !modifiers.contains(.command) {
            held = lines(for: next, drag: drag, translation: translation, scale: frame.width / bounds.width)
            hold(&translation, at: &held, of: next, drag: drag, aspect: aspect, fromCenter: fromCenter)
            next = proposed()
        }
        next = CropGeometry.snapped(next, in: bounds)
        rect = next

        // The bounds or a minimum size may have kept an edge from its line.
        let x = held.x.flatMap { [next.minX, next.maxX].contains($0) ? $0 : nil }
        let y = held.y.flatMap { [next.minY, next.maxY].contains($0) ? $0 : nil }
        if (x != nil && x != snappedX) || (y != nil && y != snappedY) {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        if x != snappedX { snappedX = x }
        if y != snappedY { snappedY = y }
    }

    func endDrag() {
        guard drag != nil else { return }
        drag = nil
        snappedX = nil
        snappedY = nil
    }

    /// A preset's ratio; without one, Shift keeps the ratio the drag started
    /// with, or a square for a new selection.
    private func aspect(of drag: CropDrag, isHeld: Bool) -> CGFloat? {
        if let ratio { return ratio }
        guard isHeld else { return nil }
        if drag.target == .newSelection { return 1 }
        return drag.startRect.height > 0 ? drag.startRect.width / drag.startRect.height : nil
    }

    private func pixel(at pointer: CGPoint, in frame: CGRect) -> CGPoint? {
        guard frame.width > 0, frame.height > 0, pointer.x.isFinite, pointer.y.isFinite else { return nil }
        return CGPoint(
            x: (pointer.x - frame.minX) * bounds.width / frame.width,
            y: (pointer.y - frame.minY) * bounds.height / frame.height
        )
    }

    // MARK: Snapping

    /// Which way the drag pulls on each axis: -1 the near edge, 1 the far one,
    /// 0 neither.
    private func directions(of drag: CropDrag, _ translation: CGSize) -> (x: CGFloat, y: CGFloat) {
        switch drag.target {
        case .handle(let handle): (handle.xDirection, handle.yDirection)
        case .newSelection: (translation.width < 0 ? -1 : 1, translation.height < 0 ? -1 : 1)
        case .move: (0, 0)
        }
    }

    /// The nearest line to each edge the drag moves.
    private func lines(
        for proposed: CGRect, drag: CropDrag, translation: CGSize, scale: CGFloat
    ) -> (x: CGFloat?, y: CGFloat?) {
        let radius = Self.snapRadius / scale
        // An axis the hand only trembles along stays put.
        let least = 2 / scale
        let direction = directions(of: drag, translation)

        func nearest(
            _ axis: CropEdgeMap.Axis, moved: CGFloat, direction: CGFloat,
            low: CGFloat, high: CGFloat, startLow: CGFloat, startHigh: CGFloat,
            limit: CGFloat, span: ClosedRange<CGFloat>
        ) -> CGFloat? {
            guard abs(moved) >= least else { return nil }
            var candidates: [(edge: CGFloat, start: CGFloat)] = []
            if drag.target == .move || direction < 0 { candidates.append((low, startLow)) }
            if drag.target == .move || direction > 0 { candidates.append((high, startHigh)) }
            var best: (line: CGFloat, distance: CGFloat)?
            for (edge, start) in candidates {
                var line = edges?.line(axis, near: edge, radius: radius, span: span)?.position
                // The picture's own edge, unless the drag is just leaving it.
                for bound in [0, limit] where bound != start && abs(edge - bound) <= radius {
                    if line.map({ abs($0 - edge) > abs(bound - edge) }) ?? true { line = bound }
                }
                if let line, abs(line - edge) < best?.distance ?? .infinity { best = (line, abs(line - edge)) }
            }
            return best?.line
        }

        let start = drag.target == .newSelection ? CGRect(origin: drag.startPoint, size: .zero) : drag.startRect
        return (
            nearest(
                .vertical, moved: translation.width, direction: direction.x,
                low: proposed.minX, high: proposed.maxX, startLow: start.minX, startHigh: start.maxX,
                limit: bounds.width, span: proposed.minY...proposed.maxY
            ),
            nearest(
                .horizontal, moved: translation.height, direction: direction.y,
                low: proposed.minY, high: proposed.maxY, startLow: start.minY, startHigh: start.maxY,
                limit: bounds.height, span: proposed.minX...proposed.maxX
            )
        )
    }

    /// Changes `translation` so the dragged edges land on `lines`. With a
    /// ratio only one line can be met, so the nearer one is.
    private func hold(
        _ translation: inout CGSize, at lines: inout (x: CGFloat?, y: CGFloat?), of proposed: CGRect,
        drag: CropDrag, aspect: CGFloat?, fromCenter: Bool
    ) {
        if drag.target == .move {
            func offset(_ line: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
                abs(line - low) <= abs(line - high) ? line - low : line - high
            }
            if let x = lines.x { translation.width = proposed.minX + offset(x, proposed.minX, proposed.maxX) - drag.startRect.minX }
            if let y = lines.y { translation.height = proposed.minY + offset(y, proposed.minY, proposed.maxY) - drag.startRect.minY }
            return
        }

        let direction = directions(of: drag, translation)
        let start = drag.target == .newSelection
            ? CGRect(
                x: min(max(drag.startPoint.x, bounds.minX), bounds.maxX),
                y: min(max(drag.startPoint.y, bounds.minY), bounds.maxY), width: 0, height: 0
            )
            : drag.startRect
        // A new selection is measured from where the press was, which can be off the picture.
        let slack = drag.target == .newSelection
            ? CGSize(width: start.minX - drag.startPoint.x, height: start.minY - drag.startPoint.y) : .zero
        let edgeX = direction.x < 0 ? proposed.minX : proposed.maxX
        let edgeY = direction.y < 0 ? proposed.minY : proposed.maxY
        if let aspect, aspect > 0, direction.x != 0, direction.y != 0, lines.x != nil || lines.y != nil {
            let farX = lines.x.map { abs($0 - edgeX) / aspect } ?? .infinity
            let farY = lines.y.map { abs($0 - edgeY) } ?? .infinity
            let share: CGFloat = fromCenter ? 2 : 1
            let anchorX = fromCenter ? start.midX : (direction.x < 0 ? start.maxX : start.minX)
            let anchorY = fromCenter ? start.midY : (direction.y < 0 ? start.maxY : start.minY)
            let width: CGFloat
            if farX <= farY, let x = lines.x {
                width = abs(x - anchorX) * share
                lines.y = nil
            } else {
                width = abs((lines.y ?? edgeY) - anchorY) * share * aspect
                lines.x = nil
            }
            translation = CGSize(
                width: direction.x * (width - start.width) / share + slack.width,
                height: direction.y * (width / aspect - start.height) / share + slack.height
            )
            return
        }
        if let x = lines.x { translation.width = x - (direction.x < 0 ? start.minX : start.maxX) + slack.width }
        if let y = lines.y { translation.height = y - (direction.y < 0 ? start.minY : start.maxY) + slack.height }
    }
}

extension CropHandle {
    var frameResizePosition: NSCursor.FrameResizePosition {
        switch self {
        case .topLeft: .topLeft
        case .top: .top
        case .topRight: .topRight
        case .left: .left
        case .right: .right
        case .bottomLeft: .bottomLeft
        case .bottom: .bottom
        case .bottomRight: .bottomRight
        }
    }
}
