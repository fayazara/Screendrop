//
//  OnboardingLogo.swift
//  Screendrop
//
//  The app's mark, three panels stacked in depth, running as a conveyor:
//  on each beat a new panel slides in flat and curls as it lands,
//  the front one flattens as it steps back, and the backmost lifts away.
//  The panel shape and colours come from the app icon's SVG
//  (Screendrop.icon/Assets), in its 623 × 716 coordinate space.
//

import SwiftUI

extension EnvironmentValues {
    /// Pins the logo's clock (seconds) for offscreen renders.
    @Entry var onboardingLogoTime: Double? = nil
}

struct OnboardingLogo: View {
    var height: CGFloat = 120
    /// Stops the belt. A step under way finishes first, so the mark always
    /// stops on a resting pose; unpausing carries on from there.
    var isPaused = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.onboardingLogoTime) private var fixedTime
    @State private var start = Date()
    /// The clock reading the belt stops at while paused.
    @State private var stopTime: Double?
    /// True once the clock has reached `stopTime`, so the timeline can stop
    /// redrawing.
    @State private var isFrozen = false
    @State private var pauseGeneration = 0

    static func width(forHeight height: CGFloat) -> CGFloat {
        LogoGeometry.size.width * height / LogoGeometry.size.height
    }

    /// Room around the mark for panels arriving and leaving, in SVG units.
    private static let margin: CGFloat = 360

    var body: some View {
        let scale = height / LogoGeometry.size.height
        let pad = Self.margin * scale
        Group {
            if let fixedTime {
                canvas(time: fixedTime, scale: scale)
            } else {
                TimelineView(.animation(paused: reduceMotion || isFrozen)) { context in
                    let elapsed = context.date.timeIntervalSince(start)
                    canvas(time: reduceMotion ? 0 : min(elapsed, stopTime ?? .infinity), scale: scale)
                }
            }
        }
        .onAppear {
            // Opening on a later step shows the mark at rest.
            if isPaused {
                stopTime = 0
                isFrozen = true
            }
        }
        .onChange(of: isPaused) { _, paused in
            if paused { pause() } else { resume() }
        }
        .frame(width: LogoGeometry.size.width * scale + pad * 2, height: height + pad * 2)
        .padding(-pad)
        .frame(width: LogoGeometry.size.width * scale, height: height)
        .allowsHitTesting(false)
        .accessibilityLabel("Screendrop")
    }

    private func pause() {
        pauseGeneration += 1
        let generation = pauseGeneration
        let now = Date().timeIntervalSince(start)
        let stop = LogoBelt.restTime(after: now)
        stopTime = stop
        guard stop > now else {
            isFrozen = true
            return
        }
        Task {
            try? await Task.sleep(for: .seconds(stop - now))
            if generation == pauseGeneration { isFrozen = true }
        }
    }

    private func resume() {
        pauseGeneration += 1
        // Pick the clock up where it stopped.
        let stop = stopTime ?? Date().timeIntervalSince(start)
        start = Date().addingTimeInterval(-stop)
        stopTime = nil
        isFrozen = false
    }

    private func canvas(time: Double, scale: CGFloat) -> some View {
        Canvas { context, _ in
            context.translateBy(x: Self.margin * scale, y: Self.margin * scale)
            context.scaleBy(x: scale, y: scale)
            for panel in LogoBelt.panels(at: time) {
                var layer = context
                layer.opacity = panel.opacity
                layer.translateBy(x: panel.offset.width, y: panel.offset.height)
                let path = LogoGeometry.panel(curl: panel.curl)
                let colors = LogoGeometry.colors[panel.colorIndex]
                // One layer per panel, so a fading panel's edge doesn't
                // show over its own fill.
                layer.drawLayer { panelLayer in
                    panelLayer.fill(path, with: .color(colors.fill))
                    panelLayer.stroke(
                        path,
                        with: .color(colors.edge),
                        style: StrokeStyle(lineWidth: LogoGeometry.lineWidth, lineCap: .round, lineJoin: .round)
                    )
                }
            }
        }
    }
}

// MARK: - Rhythm

/// Where the conveyor is: a count of finished steps plus the eased progress
/// of the current one. Panel n sits in slot n - position: 0 at the back,
/// 2 at the front, 3 waiting at the right, -1 gone above.
enum LogoBelt {
    /// The mark holds still this long before the first step.
    static let firstHold = 0.9
    /// One step plus the rest after it.
    static let beat = 1.5
    /// How long a step's travel takes.
    static let travel = 0.7

    /// The step under way (-1 during the first hold) and its eased
    /// progress, which runs a little past 1 before settling.
    static func step(at time: Double) -> (index: Int, progress: Double) {
        let local = time - firstHold
        guard local > 0 else { return (-1, 1) }
        let steps = (local / beat).rounded(.down)
        let x = min((local - steps * beat) / travel, 1)
        return (Int(steps), settle(x))
    }

    /// The first moment at or after `time` when the belt is at rest: now,
    /// or the end of the step under way.
    static func restTime(after time: Double) -> Double {
        let local = time - firstHold
        guard local > 0 else { return time }
        let steps = (local / beat).rounded(.down)
        let into = local - steps * beat
        return into < travel ? firstHold + steps * beat + travel : time
    }

    /// A cartoon step: the belt winds back a touch, runs, overshoots its
    /// mark and settles back onto it.
    static func settle(_ x: Double) -> Double {
        guard x < 1 else { return 1 }
        let c = 1.2 * 1.525
        if x < 0.5 {
            let a = 2 * x
            return a * a * ((c + 1) * a - c) / 2
        }
        let a = 2 * x - 2
        return (a * a * ((c + 1) * a + c) + 2) / 2
    }

    struct Panel {
        let slot: Double
        let offset: CGSize
        let opacity: Double
        let curl: CGFloat
        let colorIndex: Int
    }

    static func panels(at time: Double) -> [Panel] {
        let (index, progress) = step(at: time)
        let position = Double(index) + progress
        let first = Int(position.rounded(.down)) - 1
        return (first...(first + 4)).compactMap { n in
            // The panel this step brings in swings up into the front on
            // its own arc.
            if n == index + 3 { return arriving(n: n, progress: progress) }
            let slot = Double(n) - position
            guard slot > -1, slot < 3 else { return nil }
            return panel(n: n, slot: slot)
        }
    }

    /// The new front panel: in flat from below right, curving up into
    /// place and bending into its curl just as it arrives.
    private static func arriving(n: Int, progress: Double) -> Panel? {
        let u = max(0, progress)
        guard u > 0.05 else { return nil }
        let step = LogoGeometry.step
        let end = CGPoint(x: 2 * step.width, y: 2 * step.height)
        let start = CGPoint(x: end.x + 400, y: end.y + 150)
        // From below right, not so low that it crosses the title under
        // the mark. The arc's corner sits under the landing spot, so the
        // panel ends its trip travelling straight up.
        let corner = CGPoint(x: end.x, y: start.y)
        let point: CGPoint
        if u <= 1 {
            let a = (1 - u) * (1 - u), b = 2 * u * (1 - u), c = u * u
            point = CGPoint(
                x: a * start.x + b * corner.x + c * end.x,
                y: a * start.y + b * corner.y + c * end.y
            )
        } else {
            // Past the mark: keep going up at the arc's final speed.
            point = CGPoint(x: end.x, y: end.y - (u - 1) * 2 * (start.y - end.y))
        }
        // Flat like a sheet of paper for most of the trip; only on the
        // last stretch, as it rises into place, does it bend into the
        // curl. The overshoot bends it a little further before it springs
        // back.
        let bend = min(max((u - 0.68) / 0.32, 0), 1)
        let curl = u > 1 ? 1 + (u - 1) * 2 : bend * bend * (3 - 2 * bend)
        return Panel(
            slot: 2,
            offset: CGSize(width: point.x, height: point.y),
            opacity: min(1, max(0, (u - 0.05) / 0.15)),
            curl: CGFloat(curl),
            colorIndex: ((n % 3) + 3) % 3
        )
    }

    private static func panel(n: Int, slot: Double) -> Panel {
        let step = LogoGeometry.step
        let offset: CGSize
        let opacity: Double
        if slot < 0 {
            // The backmost lifts straight up and fades.
            offset = CGSize(width: 0, height: slot * 300)
            opacity = max(0, 1 + slot * 1.6)
        } else if slot <= 2 {
            offset = CGSize(width: slot * step.width, height: slot * step.height)
            opacity = 1
        } else {
            // A new panel slides in from the right at the front's height.
            let e = slot - 2
            offset = CGSize(width: 2 * step.width + e * 360, height: 2 * step.height)
            // Opaque before it reaches the front panel, so nothing shows
            // through it, and invisible at the far end, so the next one
            // doesn't peek in while the belt overshoots.
            opacity = min(1, max(0, (0.85 - e) / 0.35))
        }
        // Curled at the front and while arriving, a little extra while it
        // is still moving; flat by the middle.
        let curl = slot >= 2 ? 1 + (slot - 2) * 0.35 : max(0, slot - 1)
        // Colours cycle so the resting mark matches the icon: green at the
        // back, amber in the middle, rose at the front.
        let colorIndex = ((n % 3) + 3) % 3
        return Panel(slot: slot, offset: offset, opacity: opacity, curl: CGFloat(curl), colorIndex: colorIndex)
    }
}

// MARK: - Geometry

enum LogoGeometry {
    static let size = CGSize(width: 623, height: 716)
    static let lineWidth: CGFloat = 18.8377
    /// The distance from one panel to the next one in front of it.
    static let step = CGSize(width: 131.78, height: 79.87)

    static let colors: [(fill: Color, edge: Color)] = [
        (Color(hex: 0x34D399), Color(hex: 0x022C22)),
        (Color(hex: 0xFBBF24), Color(hex: 0x451A03)),
        (Color(hex: 0xFB7185), Color(hex: 0x4C0519)),
    ]

    /// One panel in the back slot's position. `curl` 0 is the flat panel
    /// (the back two in the icon, completed where the icon hides them) and
    /// 1 is the front panel's curled shape; both are drawn with the same
    /// segments so one can become the other.
    static func panel(curl: CGFloat) -> Path {
        func p(_ flat: CGPoint, _ curled: CGPoint) -> CGPoint {
            CGPoint(x: flat.x + (curled.x - flat.x) * curl, y: flat.y + (curled.y - flat.y) * curl)
        }
        var path = Path()
        path.move(to: p(.init(x: 237.72, y: 434.25), .init(x: 329.04, y: 433.28)))
        // Bottom edge.
        path.addLine(to: p(.init(x: 70.08, y: 531.05), .init(x: 151.85, y: 535.51)))
        // Bottom-left corner.
        path.addCurve(
            to: p(.init(x: 9.42, y: 498.40), .init(x: 85.34, y: 533.06)),
            control1: p(.init(x: 36.55, y: 550.41), .init(x: 134.77, y: 545.36)),
            control2: p(.init(x: 9.42, y: 537.22), .init(x: 113.86, y: 555.80))
        )
        // Lower left side, which the curl bends forward.
        path.addCurve(
            to: p(.init(x: 9.42, y: 322.27), .init(x: 9.42, y: 322.27)),
            control1: p(.init(x: 9.42, y: 439.69), .init(x: 34.36, y: 492.45)),
            control2: p(.init(x: 9.42, y: 380.98), .init(x: 9.42, y: 396.94))
        )
        path.addLine(to: CGPoint(x: 9.42, y: 201.05))
        // Top-left corner.
        path.addCurve(
            to: CGPoint(x: 45.36, y: 115.00),
            control1: CGPoint(x: 9.42, y: 143.97),
            control2: CGPoint(x: 18.42, y: 130.54)
        )
        // Top edge.
        path.addLine(to: CGPoint(x: 213.02, y: 18.25))
        // Top-right corner.
        path.addCurve(
            to: CGPoint(x: 273.66, y: 50.89),
            control1: CGPoint(x: 246.55, y: -1.10),
            control2: CGPoint(x: 273.66, y: 12.09)
        )
        path.addLine(to: CGPoint(x: 273.66, y: 156.74))
        // Lower right side, flaring out as it curls.
        path.addCurve(
            to: p(.init(x: 273.66, y: 348.20), .init(x: 334.46, y: 352.96)),
            control1: p(.init(x: 273.66, y: 220.56), .init(x: 273.64, y: 223.54)),
            control2: p(.init(x: 273.66, y: 284.38), .init(x: 293.30, y: 307.39))
        )
        // Bottom-right corner.
        path.addCurve(
            to: p(.init(x: 237.72, y: 434.25), .init(x: 329.04, y: 433.28)),
            control1: p(.init(x: 273.66, y: 405.27), .init(x: 356.77, y: 377.65)),
            control2: p(.init(x: 264.66, y: 418.71), .init(x: 354.94, y: 418.32))
        )
        path.closeSubpath()
        return path
    }
}

private extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}
