//
//  Motion.swift
//  Screendrop
//
//  The app's motion vocabulary. Springs may bounce, but a bounce is measured
//  in points, not percent: a spring overshoots by a fixed share of the
//  distance it travels, so the same token that gives a chip a lively 2pt
//  settle would throw a card 25pt past its mark across a window.
//  `boundedSpring` keeps the bounce the token asks for on short moves and
//  damps it on long ones so no move overshoots by more than a few points.
//  Every springy token goes through it. Content that changes meaning blurs
//  across instead of cross-fading, and glass shapes are born out of, and
//  melt back into, their neighbours through `GlassEffectContainer`.
//
//  Pick a token by what moves:
//    morph       a control appears, leaves or changes shape
//    morphQuick  small feedback: a press, a label or glyph swap, a hover reveal
//    fold        a section's height
//    panel       a whole panel or card travelling: inspectors, the shelf
//    canvasMove  the editor's picture moving to a new frame
//    hover       a hover or selection tint
//    fade        anything that only changes opacity
//

import AppKit
import SwiftUI

extension Animation {
    /// Things that appear, part or change shape. A soft settle with no
    /// visible overshoot: the bouncy spring this replaced carried every
    /// shape about 8% past its mark, which read as the whole app wobbling.
    static let morph = Animation.boundedSpring(duration: 0.34, bounce: 0.12)
    /// Something arriving with a little delight: a card landing on a
    /// stack, a panel's content swapping in. The one token that visibly
    /// overshoots, so keep it to objects, never to layout or panels.
    static let pop = Animation.boundedSpring(duration: 0.42, bounce: 0.3)

    /// A tighter one for small feedback such as presses, tab switches and
    /// label swaps.
    static let morphQuick = Animation.boundedSpring(duration: 0.22, bounce: 0.08)

    /// Folding a list section open or closed: quick and smooth, with no
    /// overshoot. A bounce on a panel's height reads as the whole list
    /// wobbling; a slow one reads as the app being slow.
    static let fold = Animation.smooth(duration: 0.18)

    /// A whole panel or card travelling across the window or through the
    /// screen edge. Overshoot grows with distance, so these have none.
    static let panel = Animation.smooth(duration: 0.32)

    /// The editor's image moving to a new frame (entering, applying or
    /// cancelling a crop). The longest move in the app, so it gets the most
    /// time and no bounce: any overshoot on a zoomed-in crop whips.
    static let canvasMove = Animation.smooth(duration: 0.4)

    /// A hover or selection tint. Short enough to keep up with a pointer
    /// crossing a row of controls, or arrow keys moving through a grid.
    static let hover = Animation.easeOut(duration: 0.12)

    /// Something that only fades: a hint, a badge, a dimmed layer.
    static let fade = Animation.easeOut(duration: 0.18)

    /// A spring with `bounce` on short moves, damped on long ones so it
    /// never overshoots its mark by more than `maxOvershoot` points.
    static func boundedSpring(
        duration: TimeInterval,
        bounce: Double,
        maxOvershoot: Double = BoundedSpring.defaultMaxOvershoot
    ) -> Animation {
        Animation(BoundedSpring(duration: duration, bounce: bounce, maxOvershoot: maxOvershoot))
    }

    private static var reducesMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// `morph`, or no animation when Reduce Motion is on. For use outside views.
    static var morphIfAllowed: Animation? { reducesMotion ? nil : .morph }

    /// `morphQuick`, or no animation when Reduce Motion is on.
    static var morphQuickIfAllowed: Animation? { reducesMotion ? nil : .morphQuick }

    /// `panel`, or no animation when Reduce Motion is on.
    static var panelIfAllowed: Animation? { reducesMotion ? nil : .panel }

    /// `fold`, or no animation when Reduce Motion is on.
    static var foldIfAllowed: Animation? { reducesMotion ? nil : .fold }

    /// `canvasMove`, or no animation when Reduce Motion is on.
    static var canvasMoveIfAllowed: Animation? { reducesMotion ? nil : .canvasMove }
}

/// A spring whose overshoot is capped in points rather than set as a share
/// of the distance. The animated delta's length decides the damping: up to
/// the cap the spring keeps its bounce; past it, the damping ratio is solved
/// so the peak overshoot lands exactly on the cap. Duration is unchanged, so
/// long and short moves still arrive together. Interrupted animations add
/// up, as SwiftUI's own springs do when they don't merge.
nonisolated struct BoundedSpring: CustomAnimation {
    /// Enough to read as a settle at any size, never as a wobble.
    static let defaultMaxOvershoot: Double = 4

    var duration: TimeInterval
    var bounce: Double
    var maxOvershoot: Double

    func animate<V: VectorArithmetic>(value: V, time: TimeInterval, context: inout AnimationContext<V>) -> V? {
        let spring = spring(for: value)
        guard time < spring.settlingDuration else { return nil }
        return spring.value(target: value, time: time)
    }

    func velocity<V: VectorArithmetic>(value: V, time: TimeInterval, context: AnimationContext<V>) -> V? {
        spring(for: value).velocity(target: value, time: time)
    }

    private func spring<V: VectorArithmetic>(for value: V) -> Spring {
        let distance = value.magnitudeSquared.squareRoot()
        return Spring(duration: duration, bounce: Self.bounce(bounce, distance: distance, maxOvershoot: maxOvershoot))
    }

    /// The bounce whose overshoot on `distance` is at most `maxOvershoot`.
    static func bounce(_ bounce: Double, distance: Double, maxOvershoot: Double) -> Double {
        guard bounce > 0, distance.isFinite, distance > maxOvershoot else { return bounce }
        let allowed = maxOvershoot / distance
        guard allowed < overshoot(forBounce: bounce) else { return bounce }
        // Peak overshoot of a damped spring is exp(-πζ/√(1-ζ²)); solved for ζ.
        let logRatio = log(allowed)
        let damping = -logRatio / (Double.pi * Double.pi + logRatio * logRatio).squareRoot()
        return min(bounce, max(0, 1 - damping))
    }

    /// The share of the distance a spring with this bounce overshoots.
    static func overshoot(forBounce bounce: Double) -> Double {
        let damping = 1 - bounce
        guard damping < 1 else { return 0 }
        return exp(-Double.pi * damping / (1 - damping * damping).squareRoot())
    }
}

private struct MotionModifier<Value: Equatable>: ViewModifier {
    let animation: Animation
    let value: Value
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : animation, value: value)
    }
}

extension View {
    /// Animates changes to `value` with `morph` unless told otherwise, respecting Reduce Motion.
    func motion<Value: Equatable>(_ animation: Animation = .morph, value: Value) -> some View {
        modifier(MotionModifier(animation: animation, value: value))
    }
}

extension AnyTransition {
    /// A glyph or chip focusing in from a blur as it grows, the way a new
    /// control emerges out of the one that was there before.
    static var blurPop: AnyTransition {
        AnyTransition(.blurReplace).combined(with: .scale(scale: 0.88))
    }

    /// Content swapping in: it fades up from slightly smaller and pops
    /// into place under `pop`; it leaves with a plain, quick fade.
    static var popIn: AnyTransition {
        .asymmetric(
            insertion: .opacity.combined(with: .scale(scale: 0.94)),
            removal: .opacity.animation(.fade)
        )
    }

    /// Floating chrome entering from just below its resting place, focusing
    /// in from a blur.
    static var rise: AnyTransition {
        AnyTransition(.blurReplace)
            .combined(with: .scale(scale: 0.96, anchor: .bottom))
            .combined(with: .offset(y: 6))
    }
}
