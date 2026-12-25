import AppKit

extension NSCursor {
    static func annotation(_ cursor: AnnoCursor) -> NSCursor {
        switch cursor {
        case .arrow: .arrow
        case .move: .openHand
        case .moving: .closedHand
        case .place: .annotationPlus
        case .text: .iBeam
        case let .resize(angle): .annotationResize(angle)
        case let .rotate(angle): .annotationRotate(angle)
        }
    }

    static let annotationPlus: NSCursor = {
        let size = NSSize(width: 22, height: 22)
        let image = NSImage(size: size)
        image.lockFocus()

        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let outline = NSBezierPath()
        outline.move(to: CGPoint(x: center.x - 6, y: center.y))
        outline.line(to: CGPoint(x: center.x + 6, y: center.y))
        outline.move(to: CGPoint(x: center.x, y: center.y - 6))
        outline.line(to: CGPoint(x: center.x, y: center.y + 6))
        NSColor.white.setStroke()
        outline.lineWidth = 5
        outline.lineCapStyle = .round
        outline.stroke()

        let plus = NSBezierPath()
        plus.move(to: CGPoint(x: center.x - 6, y: center.y))
        plus.line(to: CGPoint(x: center.x + 6, y: center.y))
        plus.move(to: CGPoint(x: center.x, y: center.y - 6))
        plus.line(to: CGPoint(x: center.x, y: center.y + 6))
        NSColor.black.setStroke()
        plus.lineWidth = 2
        plus.lineCapStyle = .round
        plus.stroke()

        image.unlockFocus()
        return NSCursor(image: image, hotSpot: center)
    }()

    /// The system's resize cursor nearest to a direction.
    private static func annotationResize(_ angle: Double) -> NSCursor {
        let positions: [NSCursor.FrameResizePosition] = [
            .right, .bottomRight, .bottom, .bottomLeft, .left, .topLeft, .top, .topRight,
        ]
        let step = Int((angle / (.pi / 4)).rounded())
        return .frameResize(position: positions[((step % 8) + 8) % 8], directions: .all)
    }

    private static var rotateCursors: [Int: NSCursor] = [:]

    /// An arc with an arrow at each end, bulging away from the selection. The system has none.
    private static func annotationRotate(_ angle: Double) -> NSCursor {
        let step = ((Int((angle * 180 / .pi / 5).rounded()) % 72) + 72) % 72
        if let cursor = rotateCursors[step] { return cursor }
        let middle = CGFloat(step) * 5 * .pi / 180
        let image = NSImage(size: NSSize(width: 24, height: 24), flipped: true) { _ in
            let center = CGPoint(x: 12 - cos(middle) * 3, y: 12 - sin(middle) * 3)
            let spread = CGFloat.pi * 0.3, radius: CGFloat = 6
            let path = NSBezierPath()
            path.appendArc(
                withCenter: center, radius: radius,
                startAngle: (middle - spread) * 180 / .pi, endAngle: (middle + spread) * 180 / .pi
            )
            for (end, sign) in [(middle - spread, CGFloat(-1)), (middle + spread, 1)] {
                let out = CGVector(dx: cos(end), dy: sin(end))
                let along = CGVector(dx: -sin(end) * sign, dy: cos(end) * sign)
                func point(_ ahead: CGFloat, _ aside: CGFloat) -> CGPoint {
                    CGPoint(
                        x: center.x + out.dx * (radius + aside) + along.dx * ahead,
                        y: center.y + out.dy * (radius + aside) + along.dy * ahead
                    )
                }
                path.move(to: point(-1, 2.8))
                path.line(to: point(2.5, 0))
                path.line(to: point(-1, -2.8))
            }
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            NSColor.white.setStroke()
            path.lineWidth = 4
            path.stroke()
            NSColor.black.setStroke()
            path.lineWidth = 1.6
            path.stroke()
            return true
        }
        let cursor = NSCursor(image: image, hotSpot: NSPoint(x: 12, y: 12))
        rotateCursors[step] = cursor
        return cursor
    }
}
