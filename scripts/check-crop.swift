import AppKit

// Drives the crop session both editors share: snapping on a made-up window, and random drags,
// ratios, sizes and nudges against what must always hold. Run from the repo root:
// xcrun swiftc -parse-as-library -O -default-isolation MainActor -module-cache-path /tmp/crop-modules \
//   Screendrop/{AnnotationCropModels,CropEdgeMap,CropSession}.swift scripts/check-crop.swift \
//   -o /tmp/screendrop-crop-check && /tmp/screendrop-crop-check

enum ScreendropPreferences { static var cropSnapsToEdges = true }

struct Random: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return (state ^ (state >> 29)) &* 0xBF58476D1CE4E5B9
    }
}

@main
struct CropCheck {
    static var failures: [String] = []
    static func expect(_ condition: Bool, _ message: @autoclosure () -> String) {
        if !condition, failures.count < 12 { failures.append(message()) }
    }

    static let size = CGSize(width: 2000, height: 1400)
    /// A pale window on a pale desktop, with a soft shadow, a sidebar line, text and a photo.
    static let window = CGRect(x: 300, y: 200, width: 900, height: 700)
    static let sidebar: CGFloat = 520
    static let photo = CGRect(x: 1400, y: 200, width: 500, height: 900)

    static func picture() -> CGImage {
        let width = Int(size.width), height = Int(size.height)
        var random = Random(state: 7)
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let point = CGPoint(x: x, y: y)
                var gray = 250.0
                if window.contains(point) {
                    gray = 254
                    if x == Int(sidebar) || x == Int(sidebar) + 1 { gray = 230 }
                    // Rows of text: short strokes with gaps.
                    if x > 560, y % 40 < 22, x % 14 < 4 { gray = 40 }
                } else {
                    let dx = max(window.minX - point.x, point.x - window.maxX + 1, 0)
                    let dy = max(window.minY - point.y, point.y - window.maxY + 1, 0)
                    gray -= max(0, 20 - hypot(dx, dy)) * 0.25
                }
                if photo.contains(point) { gray = Double(UInt8.random(in: 0...255, using: &random)) }
                for channel in 0..<3 { bytes[(y * width + x) * 4 + channel] = UInt8(gray) }
            }
        }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: .init(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )!
    }

    static func main() {
        let edges = CropEdgeMap(image: picture())
        expect(edges != nil, "the picture's pixels were not read")
        snapping(edges)
        anything(edges)
        timing(edges)
        for failure in failures { print("FAIL:", failure) }
        if failures.isEmpty { print("PASS: crop snapping, and 60000 random crop steps") }
        exit(failures.isEmpty ? 0 : 1)
    }

    /// The picture at half size, away from the view's corner.
    static let frame = CGRect(x: 40, y: 30, width: 1000, height: 700)
    static func view(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: 40 + x / 2, y: 30 + y / 2) }

    static func dragged(
        _ edges: CropEdgeMap?, _ selection: CGRect, from: CGPoint, to: CGPoint,
        _ modifiers: NSEvent.ModifierFlags = [], aspect: CropAspectRatio = .freeform
    ) -> CropSession {
        let session = CropSession(size: size, selection: selection)
        if aspect != .freeform { session.setAspect(aspect) }
        session.edges = edges
        session.beginDrag(at: from, in: frame)
        session.updateDrag(to: to, in: frame, modifiers: modifiers)
        return session
    }

    static func snapping(_ edges: CropEdgeMap?) {
        let whole = CGRect(origin: .zero, size: size)
        // From the whole picture to near the window's corners.
        var session = dragged(edges, whole, from: view(2000, 1400), to: view(1207, 893))
        expect(session.rect == CGRect(x: 0, y: 0, width: 1200, height: 900), "the far corner went to \(session.rect)")
        expect(session.snappedX == 1200 && session.snappedY == 900, "the held lines are not reported")
        session.endDrag()
        expect(session.snappedX == nil && session.snappedY == nil, "a line is still held after the drag")
        session = dragged(edges, whole, from: view(0, 0), to: view(293, 208))
        expect(session.rect.origin == window.origin, "the near corner went to \(session.rect.origin)")

        session = dragged(edges, whole, from: view(2000, 1400), to: view(1207, 893), .command)
        expect(session.rect.size == CGSize(width: 1207, height: 893), "Command did not turn snapping off")
        ScreendropPreferences.cropSnapsToEdges = false
        session = dragged(edges, whole, from: view(2000, 1400), to: view(1207, 893))
        expect(session.rect.size == CGSize(width: 1207, height: 893), "the setting did not turn snapping off")
        ScreendropPreferences.cropSnapsToEdges = true

        session = dragged(edges, window, from: view(300, 550), to: view(513, 550))
        expect(session.rect.minX == sidebar || session.rect.minX == sidebar + 2, "the sidebar's line was missed: \(session.rect.minX)")
        session = dragged(edges, window, from: view(300, 550), to: view(480, 550))
        expect(session.rect.minX == 480, "snapped to something too far off: \(session.rect.minX)")
        // Nothing in text, a photo or a soft shadow is a line.
        for x in stride(from: CGFloat(600), to: 1100, by: 17) {
            session = dragged(edges, window, from: view(300, 550), to: view(x, 550))
            expect(session.rect.minX == x, "snapped to text at \(session.rect.minX), \(x)")
        }
        for x in stride(from: CGFloat(1430), to: 1870, by: 13) {
            session = dragged(edges, photo, from: view(1400, 650), to: view(x, 650))
            expect(session.rect.minX == x, "snapped inside a photo at \(session.rect.minX), \(x)")
        }
        session = dragged(edges, whole, from: view(0, 700), to: view(284, 700))
        expect(session.rect.minX == 284, "snapped to a shadow at \(session.rect.minX)")

        // The picture's own edge, but not while the drag is only leaving it.
        session = dragged(nil, window, from: view(300, 550), to: view(9, 550))
        expect(session.rect.minX == 0, "the picture's edge did not hold")
        session = dragged(nil, whole, from: view(0, 700), to: view(5, 700))
        expect(session.rect.minX == 5, "the picture's edge would not let go")

        // A hand that only trembles sideways stays on its column.
        session = dragged(edges, CGRect(x: 0, y: 0, width: 1195, height: 1400), from: view(1195, 1400), to: view(1196, 906))
        expect(session.rect == CGRect(x: 0, y: 0, width: 1196, height: 900), "a tremble snapped: \(session.rect)")

        // Moving, a new selection, a ratio and both sides at once.
        session = dragged(edges, CGRect(x: 100, y: 100, width: 300, height: 300), from: view(250, 250), to: view(456, 454))
        expect(session.rect.origin == window.origin && session.rect.width == 300 || session.rect.minX == window.minX,
               "a moved selection went to \(session.rect)")
        session = dragged(edges, CGRect(x: 1500, y: 1200, width: 100, height: 100), from: view(292, 205), to: view(1205, 907))
        expect(session.rect.maxX == 1200 && session.rect.maxY == 900, "a new selection went to \(session.rect)")
        session = dragged(edges, CGRect(x: 300, y: 200, width: 400, height: 400), from: view(700, 600), to: view(1193, 1093), aspect: .square)
        expect(session.rect.maxX == 1200 && session.rect.width == session.rect.height || session.rect.maxY == 900,
               "with a ratio the corner went to \(session.rect)")
        session = dragged(edges, CGRect(x: 600, y: 400, width: 200, height: 200), from: view(800, 500), to: view(1195, 500), .option)
        expect(session.rect.maxX == 1200 && session.rect.minX == 200, "from the middle it went to \(session.rect)")
    }

    static func anything(_ edges: CropEdgeMap?) {
        var random = Random(state: 99)
        var snaps = 0
        for round in 0..<200 {
            let session = CropSession(size: size)
            session.edges = round % 3 == 0 ? nil : edges
            var isRatioExact = true
            for step in 0..<300 {
                let scale = CGFloat.random(in: 0.2...3, using: &random)
                let frame = CGRect(
                    x: .random(in: -300...300, using: &random), y: .random(in: -300...300, using: &random),
                    width: size.width * scale, height: size.height * scale
                )
                func anywhere() -> CGPoint {
                    CGPoint(
                        x: .random(in: frame.minX - 60...frame.maxX + 60, using: &random),
                        y: .random(in: frame.minY - 60...frame.maxY + 60, using: &random)
                    )
                }
                let before = session.rect
                switch Int.random(in: 0..<12, using: &random) {
                case 0:
                    session.setAspect(CropAspectRatio.allCases.randomElement(using: &random)!)
                    isRatioExact = true
                case 1: session.reset(); isRatioExact = true
                case 2:
                    let typed = CGFloat.random(in: 1...3000, using: &random).rounded()
                    session.setSize(width: typed)
                    if session.aspect == .freeform {
                        expect(session.rect.width == min(max(typed, 24), size.width), "typed \(typed), got \(session.rect.width)")
                        expect(session.rect.height == before.height, "a typed width changed the height")
                    }
                case 3:
                    session.nudge(by: CGSize(width: Int.random(in: -40...40, using: &random), height: Int.random(in: -40...40, using: &random)))
                    expect(session.rect.size == before.size, "a nudge changed the size")
                default:
                    let box = session.viewRect(in: frame)
                    let grip = CropHandle.allCases.randomElement(using: &random)!
                    let onHandle = Bool.random(using: &random)
                    let start = onHandle
                        ? CGPoint(x: box.minX + box.width * grip.unitPoint.x, y: box.minY + box.height * grip.unitPoint.y)
                        : anywhere()
                    session.beginDrag(at: start, in: frame)
                    let target = session.drag?.target
                    var modifiers: NSEvent.ModifierFlags = []
                    if Int.random(in: 0..<5, using: &random) == 0 { modifiers.insert(.shift) }
                    if Int.random(in: 0..<5, using: &random) == 0 { modifiers.insert(.option) }
                    if Int.random(in: 0..<5, using: &random) == 0 { modifiers.insert(.command) }
                    let end = anywhere()
                    session.updateDrag(to: anywhere(), in: frame, modifiers: [])
                    session.updateDrag(to: end, in: frame, modifiers: modifiers)
                    if session.snappedX != nil || session.snappedY != nil {
                        snaps += 1
                        expect(!modifiers.contains(.command), "held to a line with Command down")
                    }
                    let once = session.rect
                    session.updateDrag(modifiers: modifiers)
                    expect(session.rect == once, "the same drag gave \(once), then \(session.rect)")
                    if target == .move { expect(session.rect.size == before.size, "a move changed the size") }
                    if case .handle(let handle)? = target, session.aspect == .freeform, modifiers.isDisjoint(with: [.shift, .option]) {
                        expect(handle.xDirection >= 0 ? session.rect.minX == before.minX : session.rect.maxX == before.maxX, "the far side moved")
                        expect(handle.yDirection >= 0 ? session.rect.minY == before.minY : session.rect.maxY == before.maxY, "the far side moved")
                    }
                    session.endDrag()
                }
                let rect = session.rect
                expect(session.bounds.contains(rect) && rect == rect.integral, "round \(round) step \(step): \(rect)")
                expect(rect.width >= 23 && rect.height >= 23, "round \(round) step \(step): too small, \(rect)")
                if isRatioExact, let ratio = session.aspect.pixelRatio(imageSize: size) {
                    expect(abs(rect.width - rect.height * ratio) <= 1 + ratio, "round \(round) step \(step): \(rect) is not \(session.aspect.title)")
                }
            }
        }
        expect(snaps > 500, "only \(snaps) random drags were held to a line")
    }

    static func timing(_ edges: CropEdgeMap?) {
        let session = CropSession(size: size)
        session.edges = edges
        session.beginDrag(at: view(2000, 1400), in: frame)
        let clock = ContinuousClock()
        let time = clock.measure {
            for step in 0..<1000 { session.updateDrag(to: view(1900 - CGFloat(step), 1300 - CGFloat(step) / 2), in: frame, modifiers: []) }
        }
        print("a drag step takes \(time / 1000)")
    }
}
