import CoreGraphics
import Foundation

/// The vocabulary of the pointer: what an event carries, what a press can grab, and what a drag
/// has to remember to keep going. `AnnoEditorInteraction.swift` moves between these.

// MARK: - Pointer

/// What the canvas view knows about a pointer event.
struct PointerInfo {
    var screenPoint: Vec
    var pagePoint: Vec
    var pressure: Double = 0.5
    var isPen = false
    var shift = false
    var alt = false
    var command = false
    var control = false
    /// The space bar, which moves a shape while it is being drawn.
    var space = false
    /// 1 for a click, 2 for the second press of a double click, and so on.
    var clickCount = 1

    /// ⌘ or ⌃ turns off everything that pulls the pointer somewhere: guides and attaching arrows.
    var isFree: Bool { command || control }
}

/// Where the page sits on screen.
struct AnnoViewport: Equatable {
    /// The image's frame in view coordinates.
    var imageFrame: CGRect = .zero
    /// The image's size in pixels - the extent of page space.
    var imageSize: CGSize = .zero

    /// View points per page unit.
    var scale: Double {
        guard imageSize.width > 0, imageFrame.width > 0 else { return 1 }
        return Double(imageFrame.width / imageSize.width)
    }
}

/// What the pointer should look like, for the canvas to pick a cursor from.
enum AnnoCursor: Equatable {
    case arrow, move, moving, place, text
    /// Radians, pointing out from the middle of the selection.
    case resize(Double)
    case rotate(Double)
}

// MARK: - Selection frame

/// Which part of the selection the pointer grabbed.
enum AnnoSelectionHandle: Equatable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
    case rotate(corner: Int)
    /// An arrow's own handles.
    case arrowStart, arrowMiddle, arrowEnd

    static let corners: [AnnoSelectionHandle] = [.topLeft, .topRight, .bottomRight, .bottomLeft]
    static let edges: [AnnoSelectionHandle] = [.top, .right, .bottom, .left]

    /// Where the handle sits on the selection box, in 0...1. Nil for those that aren't on it.
    var position: Vec? {
        switch self {
        case .topLeft: Vec(0, 0)
        case .top: Vec(0.5, 0)
        case .topRight: Vec(1, 0)
        case .right: Vec(1, 0.5)
        case .bottomRight: Vec(1, 1)
        case .bottom: Vec(0.5, 1)
        case .bottomLeft: Vec(0, 1)
        case .left: Vec(0, 0.5)
        case .rotate, .arrowStart, .arrowMiddle, .arrowEnd: nil
        }
    }

    var scalesX: Bool { position.map { $0.x != 0.5 } ?? false }
    var scalesY: Bool { position.map { $0.y != 0.5 } ?? false }
    var isCorner: Bool { scalesX && scalesY }
}

/// The selection's frame: a box in some space, plus the transform from that space to the page.
/// For a single shape that's the shape's own space, so a rotated shape gets a rotated frame.
struct AnnoSelectionBounds {
    var box: Box
    var transform: Mat
    /// Radians the frame is turned by.
    var rotation: Double = 0

    var pageCorners: [Vec] { transform.applyToPoints(box.corners) }
    var pageCenter: Vec { transform.applyToPoint(box.center) }

    /// A point given in 0...1 of the box, in the box's own space.
    func boxPoint(_ normalized: Vec) -> Vec {
        Vec(box.x + box.w * normalized.x, box.y + box.h * normalized.y)
    }

    func pagePoint(_ normalized: Vec) -> Vec { transform.applyToPoint(boxPoint(normalized)) }
}

// MARK: - Interaction

/// The interaction state machine. A press is `pointing` until it has moved far enough to be a
/// drag, so a click never nudges, resizes or leaves an undo step behind.
enum AnnoInteraction {
    case idle
    case pointing(AnnoPress)
    /// The press has done all it is going to; the rest of the drag is ignored.
    case finished
    case drawing(AnnoDrawingDrag)
    case creatingBox(id: AnnoShapeID, origin: Vec, last: Vec, snap: SnapEngine)
    case creatingText(id: AnnoShapeID, origin: Vec)
    case creatingArrow(id: AnnoShapeID, start: Vec)
    case brushing(origin: Vec, base: Set<AnnoShapeID>)
    case translating(AnnoTranslateDrag)
    case resizing(AnnoResizeDrag)
    case rotating(AnnoRotateDrag)
    case draggingArrowHandle(AnnoArrowHandleDrag)

    var isIdle: Bool { if case .idle = self { true } else { false } }

    /// Whether the view should scroll along when the drag reaches its edge.
    var scrollsAtEdges: Bool {
        switch self {
        case .idle, .pointing, .finished, .drawing, .rotating: false
        default: true
        }
    }
}

/// A press that hasn't become a drag yet.
struct AnnoPress {
    enum Target {
        case handle(AnnoSelectionHandle)
        case shape(AnnoShapeID, wasSelected: Bool)
        /// The empty inside of the selection's frame.
        case selection
        case canvas
        /// A tool that draws, which starts its shape once the pointer moves.
        case create
    }

    var target: Target
    var start: PointerInfo
}

struct AnnoDrawingDrag {
    let id: AnnoShapeID
    let origin: Vec
    /// While Shift draws a straight line: how many points came before it.
    var straightFrom: Int?
}

struct AnnoTranslateDrag {
    let start: Vec
    /// What was selected as the drag began, and the document it began from.
    let originals: Set<AnnoShapeID>
    let before: AnnoDocument.Snapshot
    /// ⌥ drags copies and leaves the originals behind.
    var isCopying = false
    var positions: [AnnoShapeID: Vec] = [:]
    var startBox = Box()
    var constrainedBox: Box?
    var snap = SnapEngine()
}

struct AnnoResizeDrag {
    let handle: AnnoSelectionHandle
    let bounds: AnnoSelectionBounds
    let before: AnnoDocument.Snapshot
    let shapes: [AnnoShape]
    /// From the pointer to the handle, so the edge doesn't jump to the pointer.
    let grab: Vec
    /// Some shapes only come in one proportion.
    let keepsAspect: Bool
    let snap: SnapEngine
}

struct AnnoRotateDrag {
    let center: Vec
    let startAngle: Double
    let before: AnnoDocument.Snapshot
    /// The angle Shift counts its steps from: a lone shape lands on whole steps itself.
    let baseRotation: Double
}

struct AnnoArrowHandleDrag {
    let id: AnnoShapeID
    let handle: AnnoSelectionHandle
    let start: Vec
    let grab: Vec
    let bend: Double
}
