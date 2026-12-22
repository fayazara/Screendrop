import SwiftUI

/// A multi-selection shown as a hand of prints: same-size cards with a
/// thick white edge, the front one upright on the right and the others
/// fanned out behind it to the left, all turning about one pivot below
/// the pile like cards held in a hand.
///
/// Hovering opens the hand: the cards spread further about the pivot, one
/// after another from the front, the front print lifts towards you, and the
/// whole pile leans after the pointer with the nearer cards travelling
/// further than the ones behind. A capture joining the selection is dealt
/// onto the pile from above; one leaving slips away. Purely for delight:
/// it selects nothing.
struct SelectionFan<Item: Identifiable, Face: View>: View {
    let items: [Item]
    @ViewBuilder var face: (Item) -> Face
    @State private var isOpen = false
    /// Where the pointer is over the pile, -1...1 on each axis.
    @State private var lean: CGPoint = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static var maximumCards: Int { 3 }

    var body: some View {
        let shown = Array(items.prefix(Self.maximumCards))
        GeometryReader { geometry in
            SelectionFanCards(items: shown, openness: isOpen ? 1 : 0, lean: lean, face: face)
                .frame(width: geometry.size.width, height: geometry.size.height)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    guard !reduceMotion else { return }
                    switch phase {
                    case .active(let location):
                        let half = CGSize(width: max(geometry.size.width / 2, 1), height: max(geometry.size.height / 2, 1))
                        let point = CGPoint(
                            x: min(max((location.x - half.width) / half.width, -1), 1),
                            y: min(max((location.y - half.height) / half.height, -1), 1)
                        )
                        withAnimation(SelectionFanGeometry.follow) { lean = point }
                        if !isOpen { isOpen = true }
                    case .ended:
                        withAnimation(SelectionFanGeometry.settle) { lean = .zero }
                        isOpen = false
                    }
                }
        }
        .frame(height: SelectionFanGeometry.frameHeight)
        .motion(.pop, value: shown.map(\.id))
    }
}

/// The fan's numbers in one place, so the stateless cards and the hover
/// tracking agree.
enum SelectionFanGeometry {
    /// The face of a print, inside its white edge: a little wider than tall,
    /// so a screenshot still reads as one.
    static let faceSize = CGSize(width: 128, height: 98)
    /// The white edge, about 5% of the width, like an instant print.
    static let border: CGFloat = 6
    static let frameHeight: CGFloat = 196

    /// How far below each card's centre the hand's pivot sits. Far enough
    /// that the fan is a gentle arc, not a pinwheel.
    static let pivot: CGFloat = 95
    /// The front print's tilt and the step between cards, at rest and open.
    static let frontAngle: (rest: Double, open: Double) = (4, 7)
    static let step: (rest: Double, open: Double) = (10, 17)

    /// The hand opening and closing. A little give on the way out, so the
    /// cards feel flicked open rather than slid; each card behind waits a
    /// beat for the one in front.
    static func spread(rank: Int) -> Animation {
        Animation.boundedSpring(duration: 0.5, bounce: 0.32).delay(Double(rank) * 0.03)
    }
    /// The pile chasing the pointer: quick and critically damped, so it
    /// tracks without trailing or wobbling.
    static let follow = Animation.interactiveSpring(response: 0.32, dampingFraction: 0.86)
    /// The lean easing back to centre when the pointer leaves.
    static let settle = Animation.boundedSpring(duration: 0.55, bounce: 0.18)
}

/// The cards for a given openness and lean, with no state of their own.
struct SelectionFanCards<Item: Identifiable, Face: View>: View {
    let items: [Item]
    var openness: CGFloat
    var lean: CGPoint
    @ViewBuilder var face: (Item) -> Face

    private typealias G = SelectionFanGeometry

    var body: some View {
        ZStack {
            ForEach(Array(items.enumerated()), id: \.element.id) { rank, item in
                let pose = Self.pose(rank: rank, count: items.count, openness: openness)
                SelectionPrint(isRaised: rank == 0 && openness > 0.5) { face(item) }
                    .scaleEffect(pose.scale)
                    .rotationEffect(.degrees(pose.angle))
                    .offset(x: pose.offset.width + lean.x * parallax(rank),
                            y: pose.offset.height + lean.y * parallax(rank) * 0.6)
                    .animation(G.spread(rank: rank), value: openness)
                    .zIndex(Double(items.count - rank))
                    .transition(.asymmetric(
                        insertion: .modifier(active: DealtIn(progress: 0), identity: DealtIn(progress: 1)),
                        removal: .opacity.combined(with: .scale(scale: 0.9)).combined(with: .offset(y: 12))
                    ))
            }
        }
        // The pile leans after the pointer, the side under it pressing
        // away; a long lens keeps the cards from stretching.
        .rotation3DEffect(
            .degrees(Double(hypot(lean.x, lean.y)) * 7),
            axis: (x: lean.y, y: -lean.x, z: 0),
            perspective: 0.35
        )
        .offset(y: 8)
    }

    /// How far a card travels with the pointer: the front one most, so the
    /// pile has depth.
    private func parallax(_ rank: Int) -> CGFloat { 7 - CGFloat(rank) * 2 }

    struct Pose {
        var angle: Double
        var offset: CGSize
        var scale: CGFloat
    }

    static func pose(rank: Int, count: Int, openness: CGFloat) -> Pose {
        let poses = (0..<count).map { rawPose(rank: $0, openness: openness) }
        // Swinging the back cards left about the pivot moves the pile's
        // middle off centre; slide the whole hand back under the frame.
        let xs = poses.map(\.offset.width)
        let middle = ((xs.min() ?? 0) + (xs.max() ?? 0)) / 2
        var pose = poses[rank]
        pose.offset.width -= middle
        return pose
    }

    private static func rawPose(rank: Int, openness: CGFloat) -> Pose {
        let t = Double(openness)
        let front = G.frontAngle.rest + (G.frontAngle.open - G.frontAngle.rest) * t
        let step = G.step.rest + (G.step.open - G.step.rest) * t
        let angle = front - Double(rank) * step
        let radians = angle * .pi / 180
        // Turning about a pivot below the card swings it sideways and drops
        // it a little; the cards behind also stand a touch higher, so their
        // top edges peek over the one in front.
        let x = G.pivot * CGFloat(sin(radians))
        let y = G.pivot * CGFloat(1 - cos(radians)) - CGFloat(rank) * (5 + 4 * openness)
        let lift = rank == 0 ? -7 * openness : 0
        let scale = 1 - CGFloat(rank) * 0.035 + (rank == 0 ? 0.035 * openness : 0)
        return Pose(angle: angle, offset: CGSize(width: x, height: y + lift), scale: scale)
    }
}

/// A card dropping onto the pile: it falls in from above, turned and a
/// little larger, and lands under the `pop` spring.
private struct DealtIn: ViewModifier {
    var progress: CGFloat

    func body(content: Content) -> some View {
        let remaining = 1 - progress
        content
            .scaleEffect(1 + 0.1 * remaining)
            .rotationEffect(.degrees(16 * Double(remaining)))
            .offset(x: 18 * remaining, y: -48 * remaining)
            .opacity(Double(progress))
    }
}

/// One capture as a print: a white card with the capture inset in it, and
/// two shadows - a tight contact edge, and a broad, faint ambient one that
/// falls on the cards below. Lifted, the ambient shadow grows and softens.
struct SelectionPrint<Face: View>: View {
    var isRaised = false
    @ViewBuilder var face: Face

    private typealias G = SelectionFanGeometry

    var body: some View {
        let radius = Radius.nested(inner: Radius.thumbnail, padding: G.border)
        face
            .frame(width: G.faceSize.width, height: G.faceSize.height)
            .clipShape(.rect(cornerRadius: Radius.thumbnail, style: .continuous))
            .overlay {
                // A faint inner rule, so a white capture still has an edge
                // against the white border.
                RoundedRectangle(cornerRadius: Radius.thumbnail, style: .continuous)
                    .strokeBorder(.black.opacity(0.06), lineWidth: 0.5)
            }
            .padding(G.border)
            .background(.white, in: .rect(cornerRadius: radius, style: .continuous))
            .hairline(radius: radius, opacity: 0.06)
            .compositingGroup()
            .shadow(color: .black.opacity(0.10), radius: 0.75, y: 0.5)
            .shadow(color: .black.opacity(isRaised ? 0.16 : 0.11), radius: isRaised ? 18 : 11, y: isRaised ? 12 : 6)
    }
}
