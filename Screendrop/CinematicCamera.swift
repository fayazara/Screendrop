//
//  CinematicCamera.swift
//  Screendrop
//
//  A 3D camera over the screen card: the card tilts in perspective, the
//  camera pushes in until the screen fills the frame, and what falls away
//  from the subject goes soft. Nothing here is a second camera. Where the
//  frame looks and how far it is zoomed still come from the zoom spring;
//  this only turns the plane towards the viewer, picking the angle from
//  where the spring is looking, and eases it slowly so the screen settles
//  into each angle instead of snapping.
//
//  The angle rule: the side of the screen the subject sits on comes towards
//  the camera and the rest of the screen recedes. A zoom on the sidebar
//  swings the left edge forward; one on the message box tips the top away.
//  A zoom can carry its own angle (`ZoomCue.cinematicAngle`) instead.
//

import CoreGraphics
import Foundation
import QuartzCore
import simd

/// The project's cinematic camera settings. Nil in a project that never
/// turned it on.
nonisolated struct RecordingCinematicCamera: Codable, Equatable, Sendable {
    var isEnabled = false
    /// How far the plane turns, 0...1.
    var angle: Double = 0.5
    /// A slow orbit while a shot holds, 0 (still) ... 1.
    var drift: Double = 0.3
    /// Depth of field: how soft the receding parts get, 0...1.
    var depth: Double = 0.5
    /// How slowly a new angle is reached, 0 (brisk) ... 1 (languid).
    var glide: Double = 0.5

    init() {}

    private enum CodingKeys: String, CodingKey {
        case isEnabled, angle, drift, depth, glide
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        angle = Self.unit(try container.decodeIfPresent(Double.self, forKey: .angle) ?? 0.5)
        drift = Self.unit(try container.decodeIfPresent(Double.self, forKey: .drift) ?? 0.3)
        depth = Self.unit(try container.decodeIfPresent(Double.self, forKey: .depth) ?? 0.5)
        glide = Self.unit(try container.decodeIfPresent(Double.self, forKey: .glide) ?? 0.5)
    }

    /// The largest turn about the vertical axis, in degrees.
    var maxYaw: Double { 6 + 22 * Self.unit(angle) }
    /// Tipping forward or back reads stronger than turning, so it is gentler.
    var maxPitch: Double { maxYaw * 0.6 }

    static func unit(_ value: Double) -> Double {
        value.isFinite ? min(max(value, 0), 1) : 0.5
    }
}

/// A zoom's own angle, instead of the automatic one: which part of the
/// screen comes towards the camera. (-1, -1) brings the top-left corner
/// forward; (0, 0) faces the screen square on.
nonisolated struct CinematicAngle: Codable, Equatable, Sendable {
    var x: Double
    var y: Double

    init(x: Double, y: Double) {
        self.x = Self.signedUnit(x)
        self.y = Self.signedUnit(y)
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let pair = try container.decode([Double].self)
        self.init(x: pair.first ?? 0, y: pair.count > 1 ? pair[1] : 0)
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode([Self.signedUnit(x), Self.signedUnit(y)])
    }

    static func signedUnit(_ value: Double) -> Double {
        value.isFinite ? min(max(value, -1), 1) : 0
    }
}

/// Where the camera is at one moment.
nonisolated struct CinematicPose: Equatable, Sendable {
    /// Degrees. Positive yaw brings the right edge forward; positive pitch
    /// brings the bottom edge forward.
    var yaw: Double
    var pitch: Double
    var roll: Double
    /// 0 while wide (the card floats in the frame) ... 1 once the camera
    /// has pushed in until the screen fills it.
    var push: Double
    /// A slow extra push from the drift, as a scale (1 = none).
    var driftScale: Double
    /// Depth of field strength, 0...1.
    var depth: Double
    /// What the camera turns and pushes in about: the subject (the
    /// pointer), as a normalized source point, eased like the angle. Nil
    /// turns about the card's centre.
    var subject: CGPoint? = nil

    static let flat = CinematicPose(yaw: 0, pitch: 0, roll: 0, push: 0, driftScale: 1, depth: 0)

    var isFlat: Bool { abs(yaw) < 0.01 && abs(pitch) < 0.01 && abs(roll) < 0.01 && push < 0.001 && driftScale < 1.0001 }

    /// The rotation as a matrix on (x right, y down, z away from the viewer).
    var rotation: simd_double3x3 {
        let y = yaw * .pi / 180, p = pitch * .pi / 180, r = roll * .pi / 180
        // Turning about the vertical axis: z = -x sin(yaw). A positive yaw
        // moves the right edge (x > 0) towards the viewer (z < 0).
        let ry = simd_double3x3(rows: [
            SIMD3(cos(y), 0, sin(y)),
            SIMD3(0, 1, 0),
            SIMD3(-sin(y), 0, cos(y)),
        ])
        // z = -y sin(pitch): a positive pitch brings the bottom forward.
        let rx = simd_double3x3(rows: [
            SIMD3(1, 0, 0),
            SIMD3(0, cos(p), sin(p)),
            SIMD3(0, -sin(p), cos(p)),
        ])
        let rz = simd_double3x3(rows: [
            SIMD3(cos(r), -sin(r), 0),
            SIMD3(sin(r), cos(r), 0),
            SIMD3(0, 0, 1),
        ])
        return rz * rx * ry
    }
}

/// The projection of the card for one pose: a homography from the card's
/// own coordinates (origin at its top-left, in canvas points or pixels) to
/// the same space, after turning and pushing in about the card's centre.
/// Preview and export draw through the same matrix.
nonisolated struct CinematicProjection: Sendable {
    /// Column-vector convention: [X·w, Y·w, w] = H · [x, y, 1].
    let homography: simd_double3x3
    /// The plane's depth gradient in card coordinates, normalized, for the
    /// depth of field: depth grows along it away from the centre.
    let depthDirection: CGVector
    /// How far the plane recedes at the card's farthest corner, as a
    /// fraction of the camera distance; 0 when square on.
    let depthReach: Double

    /// - Parameters:
    ///   - cardRect: the card in the canvas.
    ///   - canvasSize: the canvas, which a pushed-in card should cover.
    ///   - pivot: the point, in card coordinates, that stays put while the
    ///     card turns and grows; nil for the centre.
    static func make(
        pose: CinematicPose, cardRect: CGRect, canvasSize: CGSize, pivot: CGPoint? = nil
    ) -> CinematicProjection {
        let w = max(Double(cardRect.width), 1), h = max(Double(cardRect.height), 1)
        let px = pivot.map { min(max(Double($0.x), 0), w) } ?? w / 2
        let py = pivot.map { min(max(Double($0.y), 0), h) } ?? h / 2
        let rotation = pose.rotation
        // A long lens: the camera stands back 1.8 card widths. Closer than
        // that the near edge balloons and text there gets coarse.
        let distance = 1.8 * max(w, h)
        func homography(scale s: Double) -> simd_double3x3 {
            let r = rotation
            // Centered: (u, v) -> (s R00 u + s R01 v, s R10 u + s R11 v,
            // 1 + s (R20 u + R21 v) / D).
            let k = simd_double3x3(rows: [
                SIMD3(s * r[0, 0], s * r[1, 0], 0),
                SIMD3(s * r[0, 1], s * r[1, 1], 0),
                SIMD3(s * r[0, 2] / distance, s * r[1, 2] / distance, 1),
            ])
            let toCenter = simd_double3x3(rows: [SIMD3(1, 0, -px), SIMD3(0, 1, -py), SIMD3(0, 0, 1)])
            let back = simd_double3x3(rows: [SIMD3(1, 0, px), SIMD3(0, 1, py), SIMD3(0, 0, 1)])
            return back * k * toCenter
        }
        // The scale at which the turned card covers the whole canvas.
        var fill = 1.0
        if pose.push > 0.0001 {
            let corners = [
                CGPoint(x: 0, y: 0), CGPoint(x: canvasSize.width, y: 0),
                CGPoint(x: 0, y: canvasSize.height), CGPoint(x: canvasSize.width, y: canvasSize.height),
            ].map { SIMD3(Double($0.x - cardRect.minX), Double($0.y - cardRect.minY), 1) }
            // A sliver of overscan, so the card's rounded corners never peek in.
            let inset = 0.012 * max(w, h)
            func covers(_ s: Double) -> Bool {
                let inverse = homography(scale: s).inverse
                return corners.allSatisfy { corner in
                    let p = inverse * corner
                    guard abs(p.z) > 1e-9 else { return false }
                    let x = p.x / p.z, y = p.y / p.z
                    return x >= inset && x <= w - inset && y >= inset && y <= h - inset
                }
            }
            if !covers(1) {
                var low = 1.0, high = 4.0
                if covers(high) {
                    for _ in 0..<24 {
                        let mid = (low + high) / 2
                        if covers(mid) { high = mid } else { low = mid }
                    }
                    fill = high
                } else {
                    fill = high
                }
            }
        }
        // Linear in push, which is linear in the zoom spring's
        // magnification: the card grows in step with the zoom inside it,
        // so the two read as one move with the spring's own timing.
        let scale = (1 + (fill - 1) * min(max(pose.push, 0), 1)) * max(pose.driftScale, 1)
        // Depth of a card point relative to the centre: s (R20 u + R21 v).
        let gx = rotation[0, 2], gy = rotation[1, 2]
        let length = (gx * gx + gy * gy).squareRoot()
        let reach = scale * (abs(gx) * w / 2 + abs(gy) * h / 2) / distance
        return CinematicProjection(
            homography: homography(scale: scale),
            depthDirection: length > 1e-6 ? CGVector(dx: gx / length, dy: gy / length) : CGVector(dx: 1, dy: 0),
            depthReach: reach
        )
    }

    /// The same mapping as a Core Animation transform, for a view whose
    /// bounds are the card (origin top-left).
    var transform3D: CATransform3D {
        let m = homography
        var t = CATransform3DIdentity
        // Core Animation multiplies row vectors: [x y 0 1] · M.
        t.m11 = CGFloat(m[0, 0]); t.m21 = CGFloat(m[1, 0]); t.m41 = CGFloat(m[2, 0])
        t.m12 = CGFloat(m[0, 1]); t.m22 = CGFloat(m[1, 1]); t.m42 = CGFloat(m[2, 1])
        t.m14 = CGFloat(m[0, 2]); t.m24 = CGFloat(m[1, 2]); t.m44 = CGFloat(m[2, 2])
        t.m13 = 0; t.m23 = 0; t.m33 = 1; t.m43 = 0
        t.m31 = 0; t.m32 = 0; t.m34 = 0
        return t
    }

    func project(_ point: CGPoint) -> CGPoint {
        let p = homography * SIMD3(Double(point.x), Double(point.y), 1)
        guard abs(p.z) > 1e-9 else { return point }
        return CGPoint(x: p.x / p.z, y: p.y / p.z)
    }

    static func smootherstep(_ x: Double) -> Double {
        let t = min(max(x, 0), 1)
        return t * t * t * (t * (t * 6 - 15) + 10)
    }
}

/// The camera's pose over the edited movie, integrated once per change and
/// read by preview and export alike.
nonisolated struct CinematicCameraTimeline: Sendable {
    private struct Sample: Sendable {
        var yaw: Float
        var pitch: Float
        var push: Float
        var driftScale: Float
        var subjectX: Float
        var subjectY: Float
    }

    private let samples: [Sample]
    private let duration: TimeInterval
    private let settings: RecordingCinematicCamera

    static let none = CinematicCameraTimeline(samples: [], duration: 0, settings: RecordingCinematicCamera())
    static let stepRate: Double = 60

    var isEmpty: Bool { samples.isEmpty }

    /// - Parameters:
    ///   - viewport: the zoom spring's frame at an edited time; its anchor is
    ///     where the camera looks, normalized in the source.
    ///   - angles: zooms that carry their own angle, by edited range.
    static func build(
        settings: RecordingCinematicCamera,
        duration: TimeInterval,
        angles: [(range: Range<TimeInterval>, angle: CinematicAngle)],
        zooms: [(range: Range<TimeInterval>, magnification: Double)] = [],
        viewport: (TimeInterval) -> ViewportFrame,
        subject: (TimeInterval) -> CGPoint? = { _ in nil }
    ) -> CinematicCameraTimeline {
        guard settings.isEnabled, duration.isFinite, duration > 0 else { return .none }
        let dt = 1 / stepRate
        let count = max(2, Int((duration * stepRate).rounded(.up)) + 1)
        // The angle settles like a critically damped camera head; glide
        // stretches its settling time from about 0.7 s to 2.4 s.
        let settle = 0.7 + 1.7 * RecordingCinematicCamera.unit(settings.glide)
        let omega = 4.6 / settle
        // Unzoomed, the screen faces the camera square on; the angle comes
        // in with a zoom. The side a centred subject leans to starts left.
        var side = -1.0
        var tip = 1.0
        var direction = SIMD2<Double>(0, 0)
        var velocity = SIMD2<Double>(0, 0)
        var focus = SIMD2<Double>(0.5, 0.5)
        var focusVelocity = SIMD2<Double>(0, 0)
        // The magnification of the zoom in force, or of the last one while
        // it lets go, so the push reaches exactly 1 when any zoom lands.
        var reference = 1.5
        // A shot runs from zooming in to zooming fully out again; zooms
        // close together play as one (the zoom stays in across their gap).
        // Its angle is picked as the zoom lands and then held, so a run of
        // clicks never swings the screen back and forth.
        var shotAngle: SIMD2<Double>?
        var samples: [Sample] = []
        samples.reserveCapacity(count)
        for index in 0..<count {
            let time = min(Double(index) * dt, duration)
            let frame = viewport(time)
            let magnification = frame.magnification.isFinite ? frame.magnification : 1
            if let zoom = zooms.first(where: { $0.range.contains(time) }), zoom.magnification > 1.01 {
                // Mid-shot, a smaller zoom lowers the reference straight
                // away and a larger one never raises it, so the turn and
                // push stay fully in while the zoom amount changes.
                reference = shotAngle == nil ? zoom.magnification : min(reference, zoom.magnification)
            }
            // How far the zoom spring has come towards its zoom, linear in
            // its magnification. The push and the angle's strength use it
            // as is, going in and coming out: easing it again, or through a
            // second spring, puts a second timing on top of the zoom's and
            // the move stalls, then lurches.
            let zoomed = min(max((Double(magnification) - 1) / max(reference - 1, 0.05), 0), 1)
            let push = zoomed
            var target: SIMD2<Double>
            if let custom = angles.first(where: { $0.range.contains(time) })?.angle {
                target = SIMD2(custom.x, custom.y)
            } else {
                let dx = clamp((Double(frame.anchor.x) - 0.5) / 0.3)
                let dy = clamp((Double(frame.anchor.y) - 0.5) / 0.3)
                // Near the middle the side holds from the last shot, so a
                // centred subject never faces the camera square on.
                if zoomed > 0.5 {
                    if abs(dx) > 0.12 { side = dx < 0 ? -1 : 1 }
                    if abs(dy) > 0.2 { tip = dy < 0 ? -1 : 1 }
                }
                let close = SIMD2(
                    side * (0.45 + 0.55 * abs(dx)),
                    tip * (0.3 + 0.7 * abs(dy))
                )
                if zoomed < 0.1 { shotAngle = nil }
                if let shotAngle {
                    target = shotAngle
                } else {
                    target = close
                    if zoomed >= 0.9 { shotAngle = close }
                }
            }
            let point = subject(time) ?? frame.anchor
            let focusTarget = SIMD2(Double(point.x), Double(point.y))
            // Only which way the screen faces glides; how far it turns
            // rides the zoom. The subject eases the same way, so the pivot
            // never jitters with the pointer.
            if index == 0 {
                direction = target
                focus = focusTarget
            } else {
                let acceleration = omega * omega * (target - direction) - 2 * omega * velocity
                velocity += acceleration * dt
                direction += velocity * dt
                let focusAcceleration = omega * omega * (focusTarget - focus) - 2 * omega * focusVelocity
                focusVelocity += focusAcceleration * dt
                focus += focusVelocity * dt
            }
            // The drift: a slow orbit and breathing push while a shot holds,
            // periods long enough that it never reads as the image slipping.
            // None while unzoomed, so a flat screen stays still.
            let drift = RecordingCinematicCamera.unit(settings.drift) * min(max(push, 0), 1)
            let orbit = SIMD2(
                0.16 * sin(2 * .pi * time / 11 + 0.7),
                0.1 * sin(2 * .pi * time / 14.5)
            ) * drift
            let breathing = 1 + 0.035 * drift * (0.5 - 0.5 * cos(2 * .pi * time / 17))
            let shaped = direction * zoomed + orbit
            samples.append(Sample(
                yaw: Float(settings.maxYaw * shaped.x),
                // A positive direction.y brings the bottom forward.
                pitch: Float(settings.maxPitch * shaped.y),
                push: Float(min(max(push, 0), 1)),
                driftScale: Float(breathing),
                subjectX: Float(focus.x),
                subjectY: Float(focus.y)
            ))
        }
        return CinematicCameraTimeline(samples: samples, duration: duration, settings: settings)
    }

    func pose(at time: TimeInterval) -> CinematicPose? {
        guard !samples.isEmpty, time.isFinite else { return nil }
        let position = min(max(time, 0), duration) * Self.stepRate
        let index = min(Int(position), samples.count - 1)
        let a = samples[index]
        let b = samples[min(index + 1, samples.count - 1)]
        let t = Float(position - Double(index))
        let yaw = Double(a.yaw + (b.yaw - a.yaw) * t)
        let pitch = Double(a.pitch + (b.pitch - a.pitch) * t)
        let push = Double(a.push + (b.push - a.push) * t)
        return CinematicPose(
            yaw: yaw,
            pitch: pitch,
            // A dutch tilt that leans with the turn, as a handheld
            // operator's would.
            roll: -0.16 * yaw,
            push: push,
            driftScale: Double(a.driftScale + (b.driftScale - a.driftScale) * t),
            depth: RecordingCinematicCamera.unit(settings.depth) * push,
            subject: CGPoint(
                x: CGFloat(a.subjectX + (b.subjectX - a.subjectX) * t),
                y: CGFloat(a.subjectY + (b.subjectY - a.subjectY) * t)
            )
        )
    }

    private static func clamp(_ value: Double) -> Double {
        value.isFinite ? min(max(value, -1), 1) : 0
    }
}
