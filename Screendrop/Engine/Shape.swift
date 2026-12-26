import AppKit
import Foundation

/// The shape model, ported from the drawing-app's `Model/Shape.swift` and widened to cover the
/// tools Screendrop has that a whiteboard doesn't (redactions, the spotlight highlight, numbered
/// callouts).
///
/// Page space is the screenshot's own pixel space: y-down, origin at the image's top-left, one
/// unit per image pixel. That makes export a 1:1 draw and lets the canvas be a pure camera on top,
/// which is what gives every tool the same rotate/resize behaviour for free.
nonisolated struct AnnoShapeID: Hashable, Codable {
    let raw: String
    init(_ raw: String = UUID().uuidString) { self.raw = raw }
}

// MARK: - Styles

/// Dash styles. Screendrop draws clean strokes, so `solid` is the default; the engine keeps the
/// others because arrows and geo share one stroke path.
nonisolated enum DashStyle: String, CaseIterable, Codable {
    case draw
    case solid
    case dashed
    case dotted

    var label: String { rawValue.capitalized }
}

/// How a geo shape's interior is painted.
nonisolated enum AnnoFillStyle: String, CaseIterable, Codable {
    case none
    case solid

    var label: String { self == .none ? "Outline" : "Solid" }
}

nonisolated enum GeoKind: String, CaseIterable, Codable {
    case rectangle
    case ellipse

    var label: String { rawValue.capitalized }
}

// MARK: - Props

nonisolated struct GeoProps: Codable, Equatable {
    var geo: GeoKind = .rectangle
    var w: Double = 100
    var h: Double = 100
    var swatch: AnnotationSwatch = .red
    /// Stroke width in page (image pixel) units, so resizing never changes it.
    var strokeWidth: Double = 8
    var fill: AnnoFillStyle = .none
    var dash: DashStyle = .solid
    /// Corner rounding for rectangles, in page units. Ellipses ignore it.
    var cornerRadius: Double = 0
}

nonisolated struct DrawProps: Codable, Equatable {
    /// Points in the shape's local space; `z` carries pressure.
    var points: [Vec] = []
    var isComplete = false
    var isPen = false
    var isClosed = false
    var swatch: AnnotationSwatch = .red
    var strokeWidth: Double = 8
}

nonisolated enum Arrowhead: String, CaseIterable, Codable {
    case none
    case arrow
    case triangle
    case square
    case dot
    case diamond
    case inverted
    case bar
}

nonisolated struct ArrowProps: Codable, Equatable {
    /// Terminals in the shape's local space. When a terminal is bound to another shape, the bound
    /// position wins and this is only a fallback.
    var start = Vec(0, 0)
    var end = Vec(100, 0)
    /// How far the arrow bows out from the straight line between its terminals.
    var bend: Double = 0
    var arrowheadStart: Arrowhead = .none
    var arrowheadEnd: Arrowhead = .arrow
    var swatch: AnnotationSwatch = .red
    var strokeWidth: Double = 8
    var dash: DashStyle = .solid
}

nonisolated enum TextAlign: String, CaseIterable, Codable {
    case start
    case middle
    case end

    var nsTextAlignment: NSTextAlignment {
        switch self {
        case .start: .left
        case .middle: .center
        case .end: .right
        }
    }

    init(_ alignment: NSTextAlignment) {
        switch alignment {
        case .center: self = .middle
        case .right: self = .end
        default: self = .start
        }
    }
}

nonisolated struct TextProps: Codable, Equatable, Hashable {
    var text: String = ""
    var swatch: AnnotationSwatch = .red
    /// Point size in page (image pixel) units.
    var fontSize: Double = 48
    var fontFamily: AnnoFontFamily = .pro
    var isBold = true
    var isItalic = false
    var isUnderline = false
    var align: TextAlign = .start
    /// The box's width. Meaningful only when `autoSize` is false, where text wraps into it.
    var w: Double = 16
    /// While true the box is exactly as wide as its text. Dragging a side handle turns it off,
    /// which is how text switches from growing to wrapping.
    var autoSize = true
}

nonisolated enum RedactionKind: String, CaseIterable, Codable {
    case blur
    case pixelate
}

nonisolated struct RedactionProps: Codable, Equatable {
    var kind: RedactionKind = .blur
    var w: Double = 100
    var h: Double = 100
    /// 0...1; drives blur radius and pixel block size.
    var density: Double = 0.55
}

nonisolated struct HighlightProps: Codable, Equatable {
    var w: Double = 100
    var h: Double = 100
}

nonisolated struct NumberedProps: Codable, Equatable {
    var value: Int = 1
    var diameter: Double = 64
    var swatch: AnnotationSwatch = .red
}

/// The look of a screenshot's mouse pointer. The macOS arrow is the system's own; the rest are
/// Studio's vector pointers, so they stay sharp however large the pointer is drawn.
nonisolated enum AnnoPointerStyle: String, CaseIterable, Codable {
    case macOS
    case pointer
    case rounded
    case sharp
    case triangle
    case soft
    case hand
    case circle

    /// Styles a later build drops open on the macOS arrow instead of failing the whole document.
    init(from decoder: Decoder) throws {
        let rawValue = try decoder.singleValueContainer().decode(String.self)
        self = AnnoPointerStyle(rawValue: rawValue) ?? .macOS
    }

    var title: String {
        switch self {
        case .macOS: "macOS"
        case .pointer: "Pointer"
        case .rounded: "Rounded"
        case .sharp: "Sharp"
        case .triangle: "Triangle"
        case .soft: "Soft"
        case .hand: "Hand"
        case .circle: "Circle"
        }
    }

    /// The vector artwork, or nil for the macOS arrow.
    nonisolated var vectorShape: PointerShape? {
        switch self {
        case .macOS: nil
        case .pointer: .pointer
        case .rounded: .rounded
        case .sharp: .sharp
        case .triangle: .triangle
        case .soft: .soft
        case .hand: .hand
        case .circle: .transparent
        }
    }
}

/// The mouse pointer drawn into a screenshot. The shape's box is the artwork's, so the shape's
/// origin is the artwork's top-left corner and the tip sits at `AnnoPointerArtwork.hotSpot`.
nonisolated struct PointerProps: Codable, Equatable {
    var style: AnnoPointerStyle = .macOS
    /// Page pixels per cursor point. The display's own backing scale draws the pointer at the
    /// size it was on screen; resizing scales this.
    var scale: Double = 2

    /// The artwork's box, in page units.
    var size: CGSize {
        let art = AnnoPointerArtwork.art(for: style)
        return CGSize(width: art.size.width * scale, height: art.size.height * scale)
    }

    /// The tip, in the shape's local space.
    var hotSpot: Vec {
        let art = AnnoPointerArtwork.art(for: style)
        return Vec(art.hotSpot.x * scale, art.hotSpot.y * scale)
    }

    /// Smallest and largest sizes, as multiples of the pointer's points.
    static let scaleRange: ClosedRange<Double> = 0.5...40
}

/// An image pasted on top of the screenshot.
///
/// The encoded bytes (PNG or JPEG, always upright) live in the shape so the edit document stays a
/// single sidecar and undo snapshots stay cheap copy-on-write values. Decoded pixels are cached
/// separately, by `assetID`, in `AnnoImageCache`.
nonisolated struct ImageProps: Codable, Equatable {
    /// Identifies `data`. The bytes never change for a given ID, which keeps equality and the
    /// decode cache from ever touching the payload.
    var assetID: String = UUID().uuidString
    var data: Data
    var w: Double
    var h: Double

    static func == (lhs: ImageProps, rhs: ImageProps) -> Bool {
        lhs.assetID == rhs.assetID && lhs.w == rhs.w && lhs.h == rhs.h
    }
}

// MARK: - Shape

nonisolated enum AnnoShapeKind: Codable, Equatable {
    case geo(GeoProps)
    case draw(DrawProps)
    case arrow(ArrowProps)
    case text(TextProps)
    case redaction(RedactionProps)
    case highlight(HighlightProps)
    case numbered(NumberedProps)
    case pointer(PointerProps)
    case image(ImageProps)
}

nonisolated struct AnnoShape: Codable, Equatable, Identifiable {
    var id: AnnoShapeID
    /// Position of the shape's local origin, in page space.
    var x: Double
    var y: Double
    var rotation: Double = 0
    /// 0...1, applied to the whole shape when drawn.
    var opacity: Double = 1
    var kind: AnnoShapeKind

    init(
        id: AnnoShapeID = AnnoShapeID(),
        x: Double,
        y: Double,
        rotation: Double = 0,
        opacity: Double = 1,
        kind: AnnoShapeKind
    ) {
        self.id = id
        self.x = x
        self.y = y
        self.rotation = rotation
        self.opacity = opacity
        self.kind = kind
    }

    var pageTransform: Mat {
        Mat.compose(x: x, y: y, rotation: rotation)
    }

    var strokeWidth: Double {
        switch kind {
        case let .geo(p): p.strokeWidth
        case let .draw(p): p.strokeWidth
        case let .arrow(p): p.strokeWidth
        case .text, .redaction, .highlight, .numbered, .pointer, .image: 0
        }
    }

    /// The tool this shape belongs to, for the inspector and the style presets.
    var tool: AnnotationTool {
        switch kind {
        case let .geo(p):
            switch (p.geo, p.fill) {
            case (.rectangle, .none): .rectangle
            case (.rectangle, .solid): .filledRectangle
            case (.ellipse, _): .ellipse
            }
        case .draw: .freehand
        case let .arrow(p):
            p.arrowheadStart == .none && p.arrowheadEnd == .none ? .line : .arrow
        case .text: .text
        case let .redaction(p): p.kind == .blur ? .blur : .pixelate
        case .highlight: .highlight
        case .numbered: .numberedCircle
        // The pointer isn't drawn with a tool; its controls live in the Pointer section.
        case .pointer: .select
        // A pasted image has no style of its own, so the inspector shows nothing for it.
        case .image: .select
        }
    }

    var swatch: AnnotationSwatch? {
        switch kind {
        case let .geo(p): p.swatch
        case let .draw(p): p.swatch
        case let .arrow(p): p.swatch
        case let .text(p): p.swatch
        case let .numbered(p): p.swatch
        case .redaction, .highlight, .pointer, .image: nil
        }
    }

    /// Whether a click anywhere inside the shape grabs it, as opposed to only its outline.
    var isFilled: Bool {
        switch kind {
        case let .geo(p): p.fill != .none
        // A closed stroke is still only a line.
        case .draw, .arrow: false
        // Text, redactions, the highlight and numbered callouts are solid objects.
        case .text, .redaction, .highlight, .numbered, .pointer, .image: true
        }
    }

    var isArrow: Bool {
        if case .arrow = kind { return true }
        return false
    }

    var isText: Bool {
        if case .text = kind { return true }
        return false
    }

    var isRedaction: Bool {
        if case .redaction = kind { return true }
        return false
    }

    var isHighlight: Bool {
        if case .highlight = kind { return true }
        return false
    }

    var isPointer: Bool {
        if case .pointer = kind { return true }
        return false
    }

    var pointerProps: PointerProps? {
        if case let .pointer(p) = kind { return p }
        return nil
    }

    var isImage: Bool {
        if case .image = kind { return true }
        return false
    }

    var drawProps: DrawProps? {
        if case let .draw(p) = kind { return p }
        return nil
    }

    var arrowProps: ArrowProps? {
        if case let .arrow(p) = kind { return p }
        return nil
    }

    var textProps: TextProps? {
        if case let .text(p) = kind { return p }
        return nil
    }

    var redactionProps: RedactionProps? {
        if case let .redaction(p) = kind { return p }
        return nil
    }

    var numberedProps: NumberedProps? {
        if case let .numbered(p) = kind { return p }
        return nil
    }
}

// MARK: - Bindings

nonisolated enum ArrowTerminal: String, Codable {
    case start
    case end
}

/// A binding between an arrow terminal and a shape.
nonisolated struct ArrowBinding: Codable, Equatable {
    var arrowId: AnnoShapeID
    var toId: AnnoShapeID
    var terminal: ArrowTerminal
    /// Where on the bound shape's bounds the terminal points, in 0...1 of its width and height.
    var normalizedAnchor: Vec
    /// When false the terminal snaps to the shape's center rather than the anchor.
    var isPrecise: Bool
    /// When true the arrow stops exactly at the terminal rather than at the shape's edge.
    var isExact: Bool
}

// MARK: - Codable support

nonisolated extension AnnotationSwatch: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, title, red, green, blue, alpha
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            try container.decode(String.self, forKey: .id),
            title: try container.decode(String.self, forKey: .title),
            red: try container.decode(CGFloat.self, forKey: .red),
            green: try container.decode(CGFloat.self, forKey: .green),
            blue: try container.decode(CGFloat.self, forKey: .blue),
            alpha: try container.decodeIfPresent(CGFloat.self, forKey: .alpha) ?? 1
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(red, forKey: .red)
        try container.encode(green, forKey: .green)
        try container.encode(blue, forKey: .blue)
        try container.encode(alpha, forKey: .alpha)
    }
}
