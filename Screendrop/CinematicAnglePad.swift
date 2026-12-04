//
//  CinematicAnglePad.swift
//  Screendrop
//

import SwiftUI

/// Picks a zoom's cinematic angle by dragging towards the part of the
/// screen that should come forward. The outline is the screen as the
/// camera will see it, drawn through the same projection as the canvas.
struct CinematicAnglePad: View {
    @Binding var angle: CinematicAngle
    let settings: RecordingCinematicCamera

    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
    @State private var isDragging = false
    @State private var isHovering = false

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let screen = CGRect(
                x: size.width * 0.22, y: size.height * 0.2,
                width: size.width * 0.56, height: size.height * 0.6
            )
            let pose = CinematicPose(
                yaw: settings.maxYaw * angle.x,
                pitch: settings.maxPitch * angle.y,
                roll: -0.16 * settings.maxYaw * angle.x,
                push: 0,
                driftScale: 1,
                depth: 0
            )
            let projection = CinematicProjection.make(pose: pose, cardRect: screen, canvasSize: size)
            let corners = [
                CGPoint(x: 0, y: 0), CGPoint(x: screen.width, y: 0),
                CGPoint(x: screen.width, y: screen.height), CGPoint(x: 0, y: screen.height),
            ].map { corner in
                let p = projection.project(corner)
                return CGPoint(x: p.x + screen.minX, y: p.y + screen.minY)
            }
            let dot = CGPoint(
                x: size.width / 2 + CGFloat(angle.x) * size.width * 0.42,
                y: size.height / 2 + CGFloat(angle.y) * size.height * 0.4
            )

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: Radius.field, style: .continuous)
                    .fill(Color.primary.opacity(isHovering ? 0.055 : 0.035))

                Path { path in
                    path.addLines(corners)
                    path.closeSubpath()
                }
                .fill(Palette.highlight.opacity(0.08))
                .overlay {
                    Path { path in
                        path.addLines(corners)
                        path.closeSubpath()
                    }
                    .stroke(Palette.highlight.opacity(0.4), lineWidth: 1)
                }

                Circle()
                    .fill(Palette.highlight)
                    .frame(width: isDragging ? 12 : 10, height: isDragging ? 12 : 10)
                    .overlay(Circle().stroke(Color.white.opacity(0.9), lineWidth: 1.5))
                    .shadow(color: Color.black.opacity(0.22), radius: 3, y: 1)
                    .position(dot)
                    .animation(accessibilityReduceMotion ? nil : .hover, value: isDragging)
            }
            .clipShape(RoundedRectangle(cornerRadius: Radius.field, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Radius.field, style: .continuous)
                    .stroke(Color.primary.opacity(0.12), lineWidth: 0.5)
            }
            .contentShape(RoundedRectangle(cornerRadius: Radius.field, style: .continuous))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        isDragging = true
                        angle = CinematicAngle(
                            x: Double((value.location.x - size.width / 2) / (size.width * 0.42)),
                            y: Double((value.location.y - size.height / 2) / (size.height * 0.4))
                        )
                    }
                    .onEnded { _ in isDragging = false }
            )
            .simultaneousGesture(
                TapGesture(count: 2).onEnded {
                    withAnimation(accessibilityReduceMotion ? nil : .morphQuick) {
                        angle = CinematicAngle(x: 0, y: 0)
                    }
                }
            )
            .onHover { isHovering = $0 }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Camera angle")
            .accessibilityValue("Across \(Int(angle.x * 100)), up and down \(Int(angle.y * 100))")
            .accessibilityHint("Drag towards the part of the screen that should come forward. Double-click to face it square on.")
        }
        .frame(height: 118)
        .help("Drag towards the part of the screen that should come towards the camera. Double-click to face it square on.")
    }
}
