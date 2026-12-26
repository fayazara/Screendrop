//
//  SocialPreviewPhoneFrame.swift
//  Screendrop
//
//  The iPhone around the social preview's screen, drawn as vectors so the
//  app ships no mockup images. All measurements are in the units of the
//  880 wide artwork it was traced from, whose screen is 804 wide: two units
//  to a point on the real phone.
//

import SwiftUI

/// The phone's continuous corner, as one curve used by the screen, the
/// bezel and the band. `corner` is how far along each side it reaches.
struct SocialPreviewPhoneShape: Shape {
    let corner: CGFloat

    func path(in rect: CGRect) -> Path {
        let length = min(corner, rect.width / 2, rect.height / 2)
        // The top left corner from the left edge to the top edge, as
        // fractions of its length.
        let points: [(CGFloat, CGFloat)] = [
            (0, 1),
            (0, 0.650), (0, 0.475), (0.0681, 0.3413),
            (0.128, 0.2237), (0.2237, 0.128), (0.3413, 0.0681),
            (0.475, 0), (0.650, 0), (1, 0),
        ]
        var path = Path()
        func add(from origin: CGPoint, x: CGFloat, y: CGFloat, reversed: Bool, isFirst: Bool = false) {
            let list = reversed ? points.reversed() : points
            let mapped = list.map { CGPoint(x: origin.x + x * $0.0 * length, y: origin.y + y * $0.1 * length) }
            if isFirst { path.move(to: mapped[0]) } else { path.addLine(to: mapped[0]) }
            for index in stride(from: 1, to: mapped.count, by: 3) {
                path.addCurve(to: mapped[index + 2], control1: mapped[index], control2: mapped[index + 1])
            }
        }
        add(from: CGPoint(x: rect.minX, y: rect.minY), x: 1, y: 1, reversed: false, isFirst: true)
        add(from: CGPoint(x: rect.maxX, y: rect.minY), x: -1, y: 1, reversed: true)
        add(from: CGPoint(x: rect.maxX, y: rect.maxY), x: -1, y: -1, reversed: false)
        add(from: CGPoint(x: rect.minX, y: rect.maxY), x: 1, y: -1, reversed: true)
        path.closeSubpath()
        return path
    }
}

enum SocialPreviewPhoneFrameMetrics {
    /// Points per unit of the artwork, for a 393 point wide screen.
    static let unit = SocialPreviewPhoneMetrics.width / 804
    /// From the screen to the edges of the drawing, buttons included.
    static let sideInset = 38 * unit
    static let endInset = 42 * unit
    static let screenCorner = 201.6 * unit
}

/// The body, drawn to whatever height the screen has: the corners keep
/// their shape and the straight sides stretch.
struct SocialPreviewPhoneFrame: View {
    let finish: Finish

    var body: some View {
        Canvas { context, size in
            let unit = SocialPreviewPhoneFrameMetrics.unit
            context.scaleBy(x: unit, y: unit)
            draw(&context, height: size.height / unit, unit: unit)
        }
        .accessibilityHidden(true)
    }

    private func draw(_ context: inout GraphicsContext, height: CGFloat, unit: CGFloat) {
        /// A rectangle `inset` units in from the 880 wide drawing's sides,
        /// `top` units from its top and as much from its bottom.
        func shape(_ inset: CGFloat, _ top: CGFloat, corner: CGFloat) -> Path {
            SocialPreviewPhoneShape(corner: corner)
                .path(in: CGRect(x: inset, y: top, width: 880 - 2 * inset, height: height - 2 * top))
        }
        let outer = shape(8, 12, corner: 243.2)
        let rim = shape(20, 24, corner: 224)
        let bezel = shape(24, 28, corner: 217.6)

        drawButtons(&context)

        context.fill(outer, with: .linearGradient(
            finish.band,
            startPoint: CGPoint(x: 440, y: 12),
            endPoint: CGPoint(x: 440, y: height - 12)
        ))
        // The polished chamfer, and the dark line where it meets the glass.
        context.drawLayer { layer in
            layer.clip(to: outer)
            layer.addFilter(.blur(radius: 0.8 * unit))
            layer.stroke(rim, with: .color(finish.highlight), lineWidth: 12)
        }
        context.stroke(rim, with: .color(finish.edge), lineWidth: 4.4)

        context.fill(rim, with: .color(hex(0x262626)))
        innerGlow(&context, rim, color: hex(0x909090), width: 3, blur: 1.5 * unit)
        context.fill(bezel, with: .color(.black))
        innerGlow(&context, bezel, color: hex(0x303030), width: 6, blur: 3 * unit)

        // The band turns away from the light towards the bottom.
        context.fill(outer.subtracting(bezel), with: .linearGradient(
            Gradient(stops: [
                .init(color: .clear, location: 0.6),
                .init(color: .black.opacity(finish.bottomShade), location: 0.92),
                .init(color: .black.opacity(finish.bottomShade * 0.9), location: 1),
            ]),
            startPoint: CGPoint(x: 440, y: 12),
            endPoint: CGPoint(x: 440, y: height - 12)
        ))

        drawAntennaLines(&context, height: height)
        drawSpeaker(&context)
    }

    private func innerGlow(
        _ context: inout GraphicsContext, _ path: Path, color: Color, width: CGFloat, blur: CGFloat
    ) {
        context.drawLayer { layer in
            layer.clip(to: path)
            layer.addFilter(.blur(radius: blur))
            layer.stroke(path, with: .color(color), lineWidth: width)
        }
    }

    private func drawButtons(_ context: inout GraphicsContext) {
        // Action, volume up, volume down and the side button.
        let buttons: [(x: CGFloat, y: CGFloat, height: CGFloat)] = [
            (2, 382, 84), (2, 528, 135), (2, 698, 135), (869, 574, 214),
        ]
        for button in buttons {
            let rect = CGRect(x: button.x, y: button.y, width: 10, height: button.height)
            let path = Path(roundedRect: rect, cornerRadius: 3, style: .continuous)
            context.fill(path, with: .linearGradient(
                finish.button,
                startPoint: CGPoint(x: rect.midX, y: rect.minY),
                endPoint: CGPoint(x: rect.midX, y: rect.maxY)
            ))
            // Lit on the outer face, shaded where it enters the body.
            let isLeft = button.x < 440
            context.drawLayer { layer in
                layer.clip(to: path)
                layer.fill(
                    Path(CGRect(x: isLeft ? rect.minX : rect.maxX - 1, y: rect.minY, width: 1, height: rect.height)),
                    with: .color(finish.buttonHighlight)
                )
                layer.fill(
                    Path(CGRect(x: isLeft ? rect.minX + 3 : rect.minX, y: rect.minY, width: 3, height: rect.height)),
                    with: .color(.black.opacity(0.25))
                )
            }
        }
    }

    private func drawAntennaLines(_ context: inout GraphicsContext, height: CGFloat) {
        for (index, y) in [196, height - 216].enumerated() {
            for (side, x) in [8, 860].enumerated() {
                let colors = finish.antennae[index * 2 + side]
                context.fill(
                    Path(CGRect(x: CGFloat(x), y: y, width: 12, height: 18)),
                    with: .linearGradient(
                        Gradient(colors: colors.map { hex($0) }),
                        startPoint: CGPoint(x: CGFloat(x), y: y),
                        endPoint: CGPoint(x: CGFloat(x) + 12, y: y)
                    )
                )
            }
        }
    }

    /// The earpiece slot, in the gap above the screen.
    private func drawSpeaker(_ context: inout GraphicsContext) {
        var path = Path()
        path.move(to: CGPoint(x: 617.8, y: 24))
        path.addCurve(to: CGPoint(x: 599, y: 28), control1: CGPoint(x: 611.4, y: 24), control2: CGPoint(x: 604.9, y: 25.4))
        path.addCurve(to: CGPoint(x: 580.2, y: 32), control1: CGPoint(x: 593.1, y: 30.6), control2: CGPoint(x: 586.6, y: 32))
        path.addLine(to: CGPoint(x: 297.8, y: 32))
        path.addCurve(to: CGPoint(x: 279, y: 28), control1: CGPoint(x: 291.4, y: 32), control2: CGPoint(x: 284.9, y: 30.6))
        path.addCurve(to: CGPoint(x: 260.2, y: 24), control1: CGPoint(x: 273.1, y: 25.4), control2: CGPoint(x: 266.6, y: 24))
        path.closeSubpath()
        context.fill(path, with: .color(hex(0x1F1F1F)))
    }
}

extension SocialPreviewPhoneFrame {
    struct Finish {
        /// Top to bottom.
        let band: Gradient
        let highlight: Color
        let edge: Color
        let bottomShade: Double
        let button: Gradient
        let buttonHighlight: Color
        /// Top left, top right, bottom left, bottom right, each left to right.
        let antennae: [[UInt32]]

        static let black = Finish(
            band: gradient([(0, 0x201E20), (0.06, 0x171617), (0.6, 0x171617), (0.8, 0x1E1C1D), (1, 0x282527)]),
            highlight: hex(0x9A979A),
            edge: hex(0x0D0C0C),
            bottomShade: 0.45,
            button: gradient([
                (0, 0x252325), (0.025, 0x252325), (0.04, 0xF2EEF0), (0.07, 0xF2EEF0), (0.09, 0x2F2D2F),
                (0.91, 0x2F2D2F), (0.93, 0x151415), (0.955, 0x7C787B), (0.97, 0x7C787B), (0.985, 0x151415),
            ]),
            buttonHighlight: hex(0xB0ACAE),
            antennae: [
                [0x2F2C2E, 0x3D393C, 0x545054, 0x787478, 0x949094, 0x282627],
                [0x272526, 0x625E62, 0x908D91, 0x6B676B, 0x534F53, 0x363335],
                [0x242325, 0x2D2C2E, 0x39373B, 0x4C4A4E, 0x5F5D60, 0x181719],
                [0x1F1E20, 0x504F53, 0x5D5C60, 0x515053, 0x3F3E41, 0x2A292B],
            ]
        )

        static let glacier = Finish(
            band: gradient([(0, 0x747F90), (0.06, 0x7D8899), (0.6, 0x7D8899), (0.8, 0x768294), (1, 0x5B687C)]),
            highlight: hex(0xFBFEFF),
            edge: hex(0x555E6C),
            bottomShade: 0.16,
            button: gradient([
                (0, 0xA1AEC1), (0.025, 0xA1AEC1), (0.04, 0xFFFFFF), (0.07, 0xFFFFFF), (0.11, 0xA3AEC0),
                (0.91, 0xA3AEC0), (0.93, 0x79869B), (0.955, 0xE5F2FF), (0.97, 0xC3CED9), (0.985, 0x79869B),
            ]),
            buttonHighlight: hex(0xFFFFFF),
            antennae: [
                [0x697287, 0x8790A4, 0xA8B1C4, 0xC2CBDD, 0xCFD7E9, 0x474C5F],
                [0x494F61, 0xAAB1C3, 0xC7CFE1, 0xADB6C8, 0x939BAF, 0x6A7388],
                [0x596378, 0x6B7489, 0x7F889C, 0x939BAF, 0x9FA7BA, 0x383E50],
                [0x414759, 0x99A1B4, 0xA5ADC0, 0x919AAE, 0x80899D, 0x5D667B],
            ]
        )

        private static func gradient(_ stops: [(CGFloat, UInt32)]) -> Gradient {
            Gradient(stops: stops.map { .init(color: hex($0.1), location: $0.0) })
        }
    }
}

private func hex(_ value: UInt32) -> Color {
    Color(
        red: Double((value >> 16) & 0xFF) / 255,
        green: Double((value >> 8) & 0xFF) / 255,
        blue: Double(value & 0xFF) / 255
    )
}
