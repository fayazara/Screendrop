//
//  StudioTimelineBlocks.swift
//  Screendrop
//
//  The blocks on the Studio timeline's tracks - zooms, camera layouts, text,
//  images and effects, audio - and the one interaction engine they share.
//  Blocks only draw. Each track hit-tests the pointer against the same
//  frames it draws with and runs a single drag gesture, so a block is never
//  swallowed by its own trim handles, and every track selects, moves, trims
//  and creates the same way.
//

import AppKit
import SwiftUI

// MARK: - Metrics

enum StudioBlockMetrics {
    static let cornerRadius: CGFloat = 8
    /// Room above and below a block inside its track; the selection rim
    /// sits in it.
    static let inset: CGFloat = 3
    /// Narrowest a block draws, however short, so it stays visible and
    /// grabbable on a fitted timeline.
    static let minimumWidth: CGFloat = 24
    /// The selection's handles, outside the block's ends.
    static let handleWidth: CGFloat = 8
    static let rimWidth: CGFloat = 2
    /// The rim's outer corners. A selected block's corners tighten to the
    /// rim's inner edge, so the frame runs an even width all the way round
    /// instead of bulging into rounder block corners.
    static let selectionCornerRadius: CGFloat = 6
    static let selectedCornerRadius: CGFloat = selectionCornerRadius - rimWidth
    /// How far past an unselected block's end a trim can still be grabbed.
    static let edgeOutset: CGFloat = 4
    /// How far into an unselected block its trim reaches, at most. Never
    /// more than a fifth of the block, so its middle always moves it.
    static let edgeInset: CGFloat = 6
    /// How far into a selected block its outside handles still answer.
    static let handleOverlap: CGFloat = 2
    /// The least of a selected block left to move it by between handles
    /// folded inside its ends.
    static let foldedMiddleWidth: CGFloat = 16
    static let labelInset: CGFloat = 9
    /// Pointer travel before a press on a block becomes a move, or a press
    /// on empty track becomes a new block.
    static let dragThreshold: CGFloat = 3

    static var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }
}

extension EnvironmentValues {
    /// The corners of the block being drawn: tighter while it's selected.
    @Entry var studioBlockCornerRadius: CGFloat = StudioBlockMetrics.cornerRadius
}

private struct StudioBlockClip: ViewModifier {
    @Environment(\.studioBlockCornerRadius) private var cornerRadius

    func body(content: Content) -> some View {
        content.clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

extension View {
    /// Clips to the block's corners as they are drawn right now.
    func studioBlockClip() -> some View {
        modifier(StudioBlockClip())
    }
}

// MARK: - Model

/// One block on a track: what it stands for and where it sits on the
/// edited timeline.
struct StudioLaneBlock<Item: Identifiable>: Identifiable where Item.ID == UUID {
    let item: Item
    let editorStart: TimeInterval
    let editorEnd: TimeInterval

    var id: UUID { item.id }
    var editorLength: TimeInterval { max(0, editorEnd - editorStart) }
}

enum StudioBlockEditKind: Equatable {
    case move
    case trimLeading
    case trimTrailing
}

/// A drag in progress, measured from the block as the press found it -
/// the live block re-derives on every update, so measuring against it would
/// compound the translation.
struct StudioBlockEdit<Item: Identifiable> where Item.ID == UUID {
    let base: StudioLaneBlock<Item>
    let kind: StudioBlockEditKind
    /// Editor seconds the pointer has travelled since the press.
    let delta: TimeInterval
    /// Points the pointer has travelled up (negative) or down since the
    /// press, for tracks whose blocks can change row.
    var verticalTranslation: CGFloat = 0
    /// Points the pointer has travelled sideways, before the neighbours
    /// stopped the block.
    var horizontalTranslation: CGFloat = 0
}

/// What a drag across empty track does.
enum StudioLaneEmptyBehavior {
    /// Scrubs the playhead.
    case scrub
    /// A click scrubs; a drag draws out a new block. The dashed draft is the
    /// block: `commit` gets exactly the range it shows, already fitted
    /// between the neighbours and grown to `minimumLength` (timeline
    /// seconds), and must add it as is.
    case create(
        tint: Color,
        minimumLength: TimeInterval,
        commit: (ClosedRange<TimeInterval>) -> Void
    )
}

/// A block's place on the edited timeline.
struct StudioLaneSpan: Equatable {
    let id: UUID
    let editorStart: TimeInterval
    let editorEnd: TimeInterval
}

/// Whether blocks on a track may overlap.
enum StudioLaneOverlap {
    case allowed
    /// Moves, trims and new blocks stop at the neighbours, as zooms and
    /// camera layouts must. `spans` is every block on the track, not just
    /// the ones drawn, so a drag also stops at a neighbour scrolled out of
    /// view.
    case forbidden(spans: [StudioLaneSpan])
}

/// Where a drag across empty track puts a new block, in editor time.
///
/// The block starts where the press landed and runs to the pointer, either
/// way, stopped at the edges of the gap the press landed in. A drag shorter
/// than `minimumLength` still makes a block that long, grown in the drag's
/// direction (and back from the gap's end if it runs out of room), so the
/// draft never shows less than will be added. Nil when the gap is too short
/// to hold a block at all.
func studioDraftRange(
    anchor: TimeInterval,
    pointer: TimeInterval,
    gap: ClosedRange<TimeInterval>,
    minimumLength: TimeInterval
) -> ClosedRange<TimeInterval>? {
    guard gap.contains(anchor), gap.upperBound - gap.lowerBound >= minimumLength else { return nil }
    let pointer = min(max(pointer, gap.lowerBound), gap.upperBound)
    var lower = min(anchor, pointer)
    var upper = max(anchor, pointer)
    if upper - lower < minimumLength {
        if pointer >= anchor {
            upper = min(lower + minimumLength, gap.upperBound)
            lower = upper - minimumLength
        } else {
            lower = max(upper - minimumLength, gap.lowerBound)
            upper = lower + minimumLength
        }
    }
    return lower...upper
}

/// The empty stretch of track around `time`: from the end of the last block
/// before it to the start of the first block after it, or the timeline's
/// ends. Nil when `time` is inside a block.
func studioGap(
    around time: TimeInterval,
    spans: [StudioLaneSpan],
    duration: TimeInterval
) -> ClosedRange<TimeInterval>? {
    guard !spans.contains(where: { $0.editorStart < time && time < $0.editorEnd }) else { return nil }
    let floor = spans.map(\.editorEnd).filter { $0 <= time }.max() ?? 0
    let ceiling = spans.map(\.editorStart).filter { $0 >= time }.min() ?? duration
    return floor...max(floor, ceiling)
}

/// How a track turns block edits into model changes.
struct StudioBlockLaneActions<Item: Identifiable> where Item.ID == UUID {
    let select: (Item) -> Void
    /// An edit is starting: open one undo step.
    let begin: (StudioBlockEditKind) -> Void
    let edit: (StudioBlockEdit<Item>) -> Void
    /// The edit is done: close the undo step.
    let end: (StudioBlockEditKind) -> Void
}

/// What a block's content needs to know to draw itself.
struct StudioBlockState {
    let width: CGFloat
    let height: CGFloat
    let isSelected: Bool
    let isHovered: Bool
    /// Selection handles folded over the block's ends, which its label
    /// keeps clear of.
    var tuck = StudioHandleTuck()
}

// MARK: - Geometry and hit-testing

/// Where a block draws on its track. Rendering and hit-testing both use it,
/// so what you see is what you grab.
struct StudioBlockFrame: Equatable {
    let minX: CGFloat
    let width: CGFloat

    var maxX: CGFloat { minX + width }

    init(editorStart: TimeInterval, editorEnd: TimeInterval, scale: StudioTimelineScale) {
        let startX = scale.x(for: editorStart)
        let natural = CGFloat(max(0, editorEnd - editorStart)) * scale.pointsPerSecond
        // A block running past the edited video's end is cut there; one
        // drawn wider than it lasts slides inward to stay whole.
        let span = scale.endX - scale.startX
        let visible = min(natural, scale.endX - startX)
        let width = min(max(StudioBlockMetrics.minimumWidth, visible), span)
        self.width = width
        self.minX = min(startX, max(scale.startX, scale.endX - width))
    }

    /// How far into this block, when unselected, its ends trim.
    var edgeInset: CGFloat {
        min(StudioBlockMetrics.edgeInset, width * 0.2)
    }

    /// Which of the selection's handles fold inside the block's ends. A
    /// handle goes outside an end only where there is room for it: over a
    /// block that touches this one it would hide that block's end and take
    /// its clicks. (The timeline's own ends always leave room - see
    /// `StudioTimelineScale.edgeInset`.)
    func tuckedHandles(neighbours: [StudioBlockFrame]) -> StudioHandleTuck {
        let reach = StudioBlockMetrics.handleWidth
        let leadingRoom = (minX - reach)..<minX
        let trailingRoom = maxX..<(maxX + reach)
        let wantsLeading = neighbours.contains {
            $0.maxX > leadingRoom.lowerBound + 0.5 && $0.minX < leadingRoom.upperBound - 0.5
        }
        let wantsTrailing = neighbours.contains {
            $0.minX < trailingRoom.upperBound - 0.5 && $0.maxX > trailingRoom.lowerBound + 0.5
        }
        // A folded handle needs a grabbable middle left beside it.
        let middle = StudioBlockMetrics.foldedMiddleWidth
        let both = wantsLeading && wantsTrailing && width >= reach * 2 + middle
        let one = width >= reach + middle
        return StudioHandleTuck(
            leading: wantsLeading && (both || (!wantsTrailing && one)),
            trailing: wantsTrailing && (both || (!wantsLeading && one))
        )
    }
}

/// Selection handles folded inside a block's ends instead of outside them.
struct StudioHandleTuck: Equatable {
    var leading = false
    var trailing = false
}

enum StudioBlockEdge: Equatable {
    case leading
    case trailing
}

/// What the pointer is over on a track.
enum StudioBlockTarget: Equatable {
    case empty
    case body(UUID)
    case edge(UUID, StudioBlockEdge)

    var blockID: UUID? {
        switch self {
        case .empty: nil
        case .body(let id), .edge(let id, _): id
        }
    }
}

struct StudioBlockHitTester {
    struct Entry {
        let id: UUID
        let frame: StudioBlockFrame
        /// Answers only as a body, never by its ends.
        var isFixed = false
    }

    /// Bottom to top, as drawn.
    let entries: [Entry]
    let selectedID: UUID?

    func target(atX x: CGFloat) -> StudioBlockTarget {
        // The selected block draws on top with its handles outside its
        // ends, so it answers first: the handles trim, the block moves.
        // A handle folded inside an end answers over that much of the block.
        if let selected = entries.last(where: { $0.id == selectedID }) {
            let frame = selected.frame
            let reach = StudioBlockMetrics.handleWidth
            let overlap = StudioBlockMetrics.handleOverlap
            let tuck = frame.tuckedHandles(neighbours: entries.filter { $0.id != selected.id }.map(\.frame))
            let leading = tuck.leading
                ? frame.minX - overlap..<(frame.minX + reach + overlap)
                : frame.minX - reach..<(frame.minX + overlap)
            let trailing = tuck.trailing
                ? (frame.maxX - reach - overlap)...(frame.maxX + overlap)
                : (frame.maxX - overlap)...(frame.maxX + reach)
            if leading.contains(x) {
                return .edge(selected.id, .leading)
            }
            if trailing.contains(x) {
                return .edge(selected.id, .trailing)
            }
            if x >= frame.minX, x <= frame.maxX {
                return .body(selected.id)
            }
        }

        // Otherwise the topmost block whose middle is under the pointer.
        for entry in entries.reversed() where entry.id != selectedID {
            let frame = entry.frame
            let inset = entry.isFixed ? 0 : frame.edgeInset
            if x >= frame.minX + inset, x <= frame.maxX - inset {
                return .body(entry.id)
            }
        }

        // Then the nearest end within reach. Where two blocks meet, the end
        // of the block the pointer is inside wins over a neighbour's reach.
        var nearest: (target: StudioBlockTarget, isInside: Bool, distance: CGFloat)?
        for entry in entries where entry.id != selectedID && !entry.isFixed {
            let frame = entry.frame
            let isInside = x >= frame.minX && x <= frame.maxX
            let candidates: [(StudioBlockEdge, CGFloat, ClosedRange<CGFloat>)] = [
                (.leading, frame.minX, (frame.minX - StudioBlockMetrics.edgeOutset)...(frame.minX + frame.edgeInset)),
                (.trailing, frame.maxX, (frame.maxX - frame.edgeInset)...(frame.maxX + StudioBlockMetrics.edgeOutset)),
            ]
            for (edge, edgeX, reach) in candidates where reach.contains(x) {
                let distance = abs(x - edgeX)
                let isBetter = nearest.map { best in
                    isInside != best.isInside ? isInside : distance < best.distance
                } ?? true
                if isBetter {
                    nearest = (.edge(entry.id, edge), isInside, distance)
                }
            }
        }
        return nearest?.target ?? .empty
    }
}

// MARK: - Rows

/// The rows a track whose blocks may overlap spreads them over, so no block
/// ever hides another. Blocks are placed in the order they were added, each
/// on the highest row with room for it: one added later never pushes an
/// older one down, and a block falls back up when the one it made room for
/// moves away.
struct StudioLaneRows: Equatable {
    /// Blocks that overlap one another as drawn, run into each other, which
    /// a tucked track shows as one block.
    struct Stack: Identifiable, Equatable {
        let id: UUID
        /// In the order they were added.
        let memberIDs: [UUID]
        let editorStart: TimeInterval
        let editorEnd: TimeInterval

        var editorLength: TimeInterval { max(0, editorEnd - editorStart) }
    }

    static let single = StudioLaneRows(rowByID: [:], count: 1, stacks: [])

    private(set) var rowByID: [UUID: Int]
    /// Always at least one.
    private(set) var count: Int
    private(set) var stacks: [Stack]

    func row(of id: UUID) -> Int {
        rowByID[id] ?? 0
    }

    /// The stack a block is tucked into, if it overlaps another.
    func stack(containing id: UUID) -> Stack? {
        stacks.first { $0.memberIDs.contains(id) }
    }

    /// `spans` in the order the items were added. Two blocks share a row
    /// only if they don't touch as drawn: `minimumLength` is how long the
    /// narrowest block draws on a fitted timeline, the widest a short block
    /// ever looks, so rows never change while the timeline zooms.
    static func packing(
        _ spans: [StudioLaneSpan],
        minimumLength: TimeInterval,
        duration: TimeInterval
    ) -> StudioLaneRows {
        var rows: [[ClosedRange<TimeInterval>]] = []
        var rowByID: [UUID: Int] = [:]
        for span in spans {
            let drawn = drawnRange(of: span, minimumLength: minimumLength, duration: duration)
            let row = rows.firstIndex { taken in
                !taken.contains { $0.lowerBound < drawn.upperBound - 0.0001 && drawn.lowerBound < $0.upperBound - 0.0001 }
            } ?? rows.count
            if row == rows.count { rows.append([]) }
            rows[row].append(drawn)
            rowByID[span.id] = row
        }
        return StudioLaneRows(
            rowByID: rowByID,
            count: max(1, rows.count),
            stacks: stacking(spans, minimumLength: minimumLength, duration: duration)
        )
    }

    /// Runs of blocks that overlap as drawn, two or more to a run.
    private static func stacking(
        _ spans: [StudioLaneSpan],
        minimumLength: TimeInterval,
        duration: TimeInterval
    ) -> [Stack] {
        let order = Dictionary(spans.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        let sorted = spans
            .map { (span: $0, drawn: drawnRange(of: $0, minimumLength: minimumLength, duration: duration)) }
            .sorted { $0.drawn.lowerBound < $1.drawn.lowerBound }
        var runs: [[StudioLaneSpan]] = []
        var runEnd = -TimeInterval.infinity
        for entry in sorted {
            if !runs.isEmpty, entry.drawn.lowerBound < runEnd - 0.0001 {
                runs[runs.count - 1].append(entry.span)
                runEnd = max(runEnd, entry.drawn.upperBound)
            } else {
                runs.append([entry.span])
                runEnd = entry.drawn.upperBound
            }
        }
        return runs.filter { $0.count > 1 }.map { run in
            let members = run.sorted { order[$0.id, default: 0] < order[$1.id, default: 0] }
            return Stack(
                id: stackID(for: members[0].id),
                memberIDs: members.map(\.id),
                editorStart: run.map(\.editorStart).min() ?? 0,
                editorEnd: run.map(\.editorEnd).max() ?? 0
            )
        }
    }

    /// A stack's own id, made from its oldest block's so it stays put while
    /// blocks join or leave, and never equals a block's.
    private static func stackID(for id: UUID) -> UUID {
        var bytes = id.uuid
        bytes.0 ^= 0xA5
        bytes.15 ^= 0x5A
        return UUID(uuid: bytes)
    }

    /// The time a block covers as `StudioBlockFrame` draws it: never shorter
    /// than `minimumLength`, and slid back from the end to stay whole.
    private static func drawnRange(
        of span: StudioLaneSpan,
        minimumLength: TimeInterval,
        duration: TimeInterval
    ) -> ClosedRange<TimeInterval> {
        let start = max(0, span.editorStart)
        let visible = min(max(0, span.editorEnd - start), max(0, duration - start))
        let length = min(max(minimumLength, visible), max(duration, minimumLength))
        let lower = max(0, min(start, duration - length))
        return lower...(lower + length)
    }
}

// MARK: - Track

/// One track of blocks. Owns every pointer interaction on the track: hover,
/// the cursor, selection, moving, trimming, scrubbing and drawing out new
/// blocks. Each kind of block supplies only its content, its menu, and how
/// an edit lands in the model.
struct StudioBlockLane<Item: Identifiable, Content: View, Menu: View, Decoration: View>: View
where Item.ID == UUID {
    let model: RecordingStudioModel
    /// The blocks to draw, bottom to top. Usually only those on screen.
    let blocks: [StudioLaneBlock<Item>]
    let selectedID: UUID?
    let scale: StudioTimelineScale
    let height: CGFloat
    let overlap: StudioLaneOverlap
    let empty: StudioLaneEmptyBehavior
    var onScrubbing: ((Bool) -> Void)?
    /// The selection's yellow frame, and the grip on a hovered end. Off for
    /// a track whose blocks aren't boxes and mark their own selection.
    var drawsFrame = true
    /// A click on empty track, at the time it landed. Not called when the
    /// click let go of something that was selected.
    var onEmptyClick: ((TimeInterval) -> Void)?
    let actions: StudioBlockLaneActions<Item>
    @ViewBuilder let decoration: () -> Decoration
    @ViewBuilder let content: (StudioLaneBlock<Item>, StudioBlockState) -> Content
    @ViewBuilder let menu: (StudioLaneBlock<Item>) -> Menu
    let help: (StudioLaneBlock<Item>) -> String
    /// Blocks that only answer a click: no trimming or moving, and the whole
    /// block is its body. A tucked stack is one.
    var isFixed: (Item) -> Bool = { _ in false }

    /// A press on the track, from mouse-down to mouse-up.
    private enum Press {
        /// On a block, not yet far enough to edit it.
        case block(StudioLaneBlock<Item>, StudioBlockEditKind)
        case editing(StudioLaneBlock<Item>, StudioBlockEditKind)
        /// On empty track that can grow a new block, not yet dragged.
        case empty(startTime: TimeInterval)
        /// Drawing out a new block from where the press landed.
        case creating(startTime: TimeInterval)
        case scrubbing
    }

    @State private var press: Press?
    /// The block a drag across empty track will add on release.
    @State private var draft: ClosedRange<TimeInterval>?
    @State private var hover: StudioBlockTarget = .empty
    /// The pressed block's folded handles, held until the release.
    @State private var pressTuck: (id: UUID, tuck: StudioHandleTuck)?
    /// The press on empty track found something selected and let go of it.
    @State private var pressDeselected = false
    /// True while the pointer is down on the track. Unlike `press`, it lets
    /// go by itself when the system cancels the drag (a context menu
    /// opening, say) and the drag never ends.
    @GestureState private var isPointerDown = false

    private var blockHeight: CGFloat {
        height - StudioBlockMetrics.inset * 2
    }

    var body: some View {
        let frames = Dictionary(blocks.map {
            ($0.id, StudioBlockFrame(editorStart: $0.editorStart, editorEnd: $0.editorEnd, scale: scale))
        }, uniquingKeysWith: { first, _ in first })
        let selected = blocks.first { $0.id == selectedID }

        ZStack(alignment: .topLeading) {
            // The track's own surface: presses between blocks land here.
            Color.clear

            decoration()
                .allowsHitTesting(false)

            if let draft, case .create(let tint, _, _) = empty {
                StudioDraftBlock(
                    frame: StudioBlockFrame(editorStart: draft.lowerBound, editorEnd: draft.upperBound, scale: scale),
                    height: blockHeight,
                    tint: tint
                )
            }

            // The selected block draws last, so its handles sit over its
            // neighbours.
            ForEach(blocks.filter { $0.id != selectedID } + (selected.map { [$0] } ?? [])) { block in
                if let frame = frames[block.id] {
                    blockView(block, frame: frame, frames: frames)
                }
            }

            if drawsFrame, let selected, let frame = frames[selected.id] {
                let tuck = tuck(for: selected.id, frames: frames)
                StudioSelectionFrame(blockWidth: frame.width, blockHeight: blockHeight, tuck: tuck)
                    .offset(
                        x: frame.minX - (tuck.leading ? 0 : StudioBlockMetrics.handleWidth),
                        y: StudioBlockMetrics.inset - StudioBlockMetrics.rimWidth
                    )
                    .allowsHitTesting(false)
            }
        }
        .frame(height: height, alignment: .topLeading)
        .contentShape(Rectangle())
        .gesture(dragGesture(frames: frames))
        .onContinuousHover { phase in
            switch phase {
            case .active(let location):
                let target = hitTester(frames).target(atX: location.x)
                if target != hover { hover = target }
            case .ended:
                if hover != .empty { hover = .empty }
            }
        }
        .pointerStyle(pointerStyle)
        // A drag that was cancelled, or whose track went away, still has to
        // close its edit: the model is left holding an open undo step and a
        // "dragging" flag otherwise, and the next press resumes the old one.
        .onChange(of: isPointerDown) { _, isDown in
            if !isDown { finish(commitsDraft: false) }
        }
        .onDisappear { finish(commitsDraft: false) }
    }

    @ViewBuilder
    private func blockView(_ block: StudioLaneBlock<Item>, frame: StudioBlockFrame, frames: [UUID: StudioBlockFrame]) -> some View {
        let isSelected = block.id == selectedID
        let state = StudioBlockState(
            width: frame.width,
            height: blockHeight,
            isSelected: isSelected,
            isHovered: activeTarget.blockID == block.id,
            tuck: isSelected ? tuck(for: block.id, frames: frames) : StudioHandleTuck()
        )
        let cornerRadius = isSelected ? StudioBlockMetrics.selectedCornerRadius : StudioBlockMetrics.cornerRadius
        content(block, state)
            .environment(\.studioBlockCornerRadius, cornerRadius)
            .frame(width: frame.width, height: blockHeight, alignment: .leading)
            .overlay {
                // An unselected block shows which end the pointer would trim.
                if drawsFrame, !isSelected, case .edge(block.id, let edge) = activeTarget {
                    StudioBlockGrip()
                        .frame(maxWidth: .infinity, alignment: edge == .leading ? .leading : .trailing)
                        .padding(.horizontal, 3)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .contextMenu { menu(block) }
            .help(help(block))
            .offset(x: frame.minX, y: StudioBlockMetrics.inset)
    }

    /// The selected block's folded handles, from the blocks beside it on
    /// this track, as the hit tester finds them. Held from the press to the
    /// release: a trim that crosses a neighbour's reach would otherwise
    /// flip the handle in and out on every frame.
    private func tuck(for id: UUID, frames: [UUID: StudioBlockFrame]) -> StudioHandleTuck {
        if let pressTuck, pressTuck.id == id { return pressTuck.tuck }
        guard let frame = frames[id] else { return StudioHandleTuck() }
        let neighbours = frames.filter { $0.key != id }.map(\.value)
        return frame.tuckedHandles(neighbours: neighbours)
    }

    // MARK: Pointer

    private func hitTester(_ frames: [UUID: StudioBlockFrame]) -> StudioBlockHitTester {
        StudioBlockHitTester(
            entries: blocks.compactMap { block in
                frames[block.id].map { .init(id: block.id, frame: $0, isFixed: isFixed(block.item)) }
            },
            selectedID: selectedID
        )
    }

    /// The press's target while one is held, the hovered one otherwise.
    private var activeTarget: StudioBlockTarget {
        switch press {
        case .block(let block, let kind), .editing(let block, let kind):
            switch kind {
            case .move: .body(block.id)
            case .trimLeading: .edge(block.id, .leading)
            case .trimTrailing: .edge(block.id, .trailing)
            }
        case .empty, .creating, .scrubbing:
            .empty
        case nil:
            hover
        }
    }

    private var pointerStyle: PointerStyle? {
        guard case .edge(_, let edge) = activeTarget else { return nil }
        return .frameResize(position: edge == .leading ? .leading : .trailing)
    }

    private func dragGesture(frames: [UUID: StudioBlockFrame]) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($isPointerDown) { _, isDown, _ in isDown = true }
            .onChanged { value in
                guard scale.pointsPerSecond > 0 else { return }
                if press == nil {
                    begin(at: value.startLocation.x, frames: frames)
                }
                update(
                    translation: value.location.x - value.startLocation.x,
                    vertical: value.location.y - value.startLocation.y,
                    x: value.location.x
                )
            }
            .onEnded { _ in finish(commitsDraft: true) }
    }

    private func begin(at x: CGFloat, frames: [UUID: StudioBlockFrame]) {
        model.pause()
        let target = hitTester(frames).target(atX: x)
        if let id = target.blockID, let block = blocks.first(where: { $0.id == id }) {
            // Selecting on mouse-down shows the handles before any drag.
            pressTuck = (id, tuck(for: id, frames: frames))
            actions.select(block.item)
            let kind: StudioBlockEditKind = switch target {
            case .edge(_, .leading): .trimLeading
            case .edge(_, .trailing): .trimTrailing
            default: .move
            }
            press = .block(block, kind)
            return
        }

        // Empty track lets go of the selection, like clicking empty canvas,
        // and scrubs.
        pressDeselected = model.focusedItem != nil || model.rangeSelection != nil
        model.clearTimelineSelection()
        let time = scale.time(forX: x)
        model.seek(to: time)
        onScrubbing?(true)
        switch empty {
        case .scrub: press = .scrubbing
        case .create: press = .empty(startTime: time)
        }
    }

    private func update(translation: CGFloat, vertical: CGFloat, x: CGFloat) {
        let time = scale.time(forX: x)
        switch press {
        case .block(let block, let kind):
            // A fixed block was answered on the press; it doesn't move.
            if isFixed(block.item) { return }
            // A trim follows the pointer from the first point; a move waits
            // out a small wobble so a click only selects.
            let threshold = kind == .move ? StudioBlockMetrics.dragThreshold : 0.5
            guard abs(translation) >= threshold || (kind == .move && abs(vertical) >= threshold) else { return }
            actions.begin(kind)
            press = .editing(block, kind)
            // The preview stays on the playhead while a block is dragged,
            // instead of chasing the pointer.
            model.isDraggingTimelineBlock = true
            edit(block, kind: kind, translation: translation, vertical: vertical)
        case .editing(let block, let kind):
            edit(block, kind: kind, translation: translation, vertical: vertical)
        case .empty(let startTime):
            if abs(translation) < StudioBlockMetrics.dragThreshold {
                model.seek(to: time)
                return
            }
            onScrubbing?(false)
            press = .creating(startTime: startTime)
            draft = draftRange(from: startTime, to: time)
        case .creating(let startTime):
            draft = draftRange(from: startTime, to: time)
        case .scrubbing:
            model.seek(to: time)
        case nil:
            break
        }
    }

    private func edit(_ block: StudioLaneBlock<Item>, kind: StudioBlockEditKind, translation: CGFloat, vertical: CGFloat) {
        var delta = Double(translation) * scale.secondsPerPoint
        if case .forbidden(let spans) = overlap {
            // Stop at the neighbours here, on the timeline, where the
            // block's length is the one you see. Stopping later, in
            // recording time, would park it with a length measured where
            // the pointer is - over a sped-up clip, a different one.
            let room = room(around: block, among: spans)
            switch kind {
            case .move:
                delta = min(max(delta, room.lowerBound - block.editorStart),
                            room.upperBound - block.editorEnd)
            case .trimLeading:
                delta = max(delta, room.lowerBound - block.editorStart)
            case .trimTrailing:
                delta = min(delta, room.upperBound - block.editorEnd)
            }
        }
        actions.edit(StudioBlockEdit(
            base: block,
            kind: kind,
            delta: delta,
            verticalTranslation: vertical,
            horizontalTranslation: translation
        ))
    }

    /// The gap a block sits in: from the end of the block before it to the
    /// start of the block after it, or the timeline's ends.
    private func room(around block: StudioLaneBlock<Item>, among spans: [StudioLaneSpan]) -> ClosedRange<TimeInterval> {
        let others = spans.filter { $0.id != block.id }
        let floor = others.map(\.editorEnd).filter { $0 <= block.editorStart + 0.0001 }.max() ?? 0
        let ceiling = others.map(\.editorStart).filter { $0 >= block.editorEnd - 0.0001 }.min() ?? scale.duration
        return floor...max(floor, ceiling)
    }

    /// Ends the press. A cancelled one keeps what an edit has done so far,
    /// like a release, but adds nothing from a draft.
    private func finish(commitsDraft: Bool) {
        switch press {
        case .editing(_, let kind):
            model.isDraggingTimelineBlock = false
            actions.end(kind)
        case .creating:
            if commitsDraft, let draft, case .create(_, _, let commit) = empty {
                commit(draft)
            }
        case .empty(let startTime):
            onScrubbing?(false)
            if commitsDraft, !pressDeselected { onEmptyClick?(startTime) }
        case .scrubbing:
            onScrubbing?(false)
        case .block, nil:
            break
        }
        press = nil
        pressTuck = nil
        draft = nil
    }

    /// The block a drag from `start` to `current` would add, or nil when
    /// there's no room for one where the press landed.
    private func draftRange(from start: TimeInterval, to current: TimeInterval) -> ClosedRange<TimeInterval>? {
        guard case .create(_, let minimumLength, _) = empty else { return nil }
        let gap: ClosedRange<TimeInterval>? = switch overlap {
        case .allowed: 0...scale.duration
        case .forbidden(let spans): studioGap(around: start, spans: spans, duration: scale.duration)
        }
        guard let gap else { return nil }
        return studioDraftRange(anchor: start, pointer: current, gap: gap, minimumLength: minimumLength)
    }
}

extension StudioBlockLane where Decoration == EmptyView {
    init(
        model: RecordingStudioModel,
        blocks: [StudioLaneBlock<Item>],
        selectedID: UUID?,
        scale: StudioTimelineScale,
        height: CGFloat,
        overlap: StudioLaneOverlap = .allowed,
        empty: StudioLaneEmptyBehavior,
        onScrubbing: ((Bool) -> Void)? = nil,
        actions: StudioBlockLaneActions<Item>,
        @ViewBuilder content: @escaping (StudioLaneBlock<Item>, StudioBlockState) -> Content,
        @ViewBuilder menu: @escaping (StudioLaneBlock<Item>) -> Menu,
        help: @escaping (StudioLaneBlock<Item>) -> String,
        isFixed: @escaping (Item) -> Bool = { _ in false }
    ) {
        self.init(
            model: model,
            blocks: blocks,
            selectedID: selectedID,
            scale: scale,
            height: height,
            overlap: overlap,
            empty: empty,
            onScrubbing: onScrubbing,
            actions: actions,
            decoration: { EmptyView() },
            content: content,
            menu: menu,
            help: help,
            isFixed: isFixed
        )
    }
}

/// Where a dragged block lands in the recording. It keeps its length on the
/// timeline, not in the recording, so sliding it from a sped-up clip onto a
/// normal one doesn't stretch it (or squeeze it the other way).
func studioMovedSourceRange(
    model: RecordingStudioModel,
    editorStart: TimeInterval,
    editorLength: TimeInterval
) -> (start: TimeInterval, end: TimeInterval) {
    let start = min(max(0, editorStart), max(0, model.duration - editorLength))
    return (
        model.sourceTime(atEditorTime: start),
        model.sourceTime(atEditorTime: start + editorLength)
    )
}

// MARK: - Drawing

/// How a block is painted: the bright tint with white marks on it, as in
/// Edits and CapCut. Selection doesn't change the body; a rim goes around it.
struct StudioBlockStyle {
    let tint: NSColor
    /// Marks on the body.
    var onTint: Color = .white

    static let zoom = StudioBlockStyle(tint: .controlAccentColor)
    static let layout = StudioBlockStyle(tint: .systemGreen)
    static let text = StudioBlockStyle(tint: .systemPurple)
    static let image = StudioBlockStyle(tint: .systemTeal)
    static let effect = StudioBlockStyle(tint: .systemGray)
    static let audio = StudioBlockStyle(tint: .systemIndigo)

    /// The tint, lifted a touch toward white in light mode; the pointer
    /// lifts it a little more.
    func fill(isHovering: Bool) -> Color {
        let tint = tint
        return Color(nsColor: NSColor(name: nil) { appearance in
            var resolved = tint
            appearance.performAsCurrentDrawingAppearance {
                resolved = tint.usingColorSpace(.sRGB) ?? tint
            }
            let lift = (appearance.isDarkAppearance ? 0 : 0.08) + (isHovering ? 0.1 : 0)
            return lift > 0 ? resolved.blended(withFraction: lift, of: .white) ?? resolved : resolved
        })
    }
}

/// A block's body: one flat fill and a hairline rim, so neighbouring blocks
/// and the track behind them stay apart.
struct StudioBlockSurface<Fill: ShapeStyle>: View {
    let fill: Fill
    @Environment(\.studioBlockCornerRadius) private var cornerRadius

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape.fill(fill)
            .overlay {
                shape.strokeBorder(Color.black.opacity(0.16), lineWidth: 0.5)
            }
    }
}

/// Diagonal stripes across a block, clipped to it.
struct StudioBlockHatch: View {
    let color: Color
    var spacing: CGFloat = 6
    var lineWidth: CGFloat = 1

    var body: some View {
        Canvas { context, size in
            var path = Path()
            var x: CGFloat = -size.height
            while x < size.width {
                path.move(to: CGPoint(x: x, y: size.height))
                path.addLine(to: CGPoint(x: x + size.height, y: 0))
                x += spacing
            }
            context.stroke(path, with: .color(color), lineWidth: lineWidth)
        }
        .studioBlockClip()
    }
}

/// The one label every block uses: a glyph, its name, then a quieter
/// detail - usually how long the block runs, "Audio 00:56" style. As the
/// block narrows the detail goes first, then the name (a long one is
/// truncated while a few letters still show), then the glyph sits alone,
/// centred, so nothing is ever cut to a stub like "C…".
///
/// It always spans the whole block, so a surface put behind it covers the
/// block rather than just the line of text.
struct StudioBlockLabel: View {
    let systemImage: String
    let title: String
    var detail: String?
    let state: StudioBlockState
    let color: Color
    /// Where the line sits; audio keeps it along the top, over its waveform.
    var verticalAlignment: VerticalAlignment = .center

    var body: some View {
        line
            .frame(
                width: state.width,
                height: state.height,
                alignment: Alignment(horizontal: .leading, vertical: verticalAlignment)
            )
    }

    /// A folded handle covers the block's end, so the label starts past it,
    /// as far from its inner edge as the rim is from an untucked label.
    private func inset(isTucked: Bool) -> CGFloat {
        isTucked
            ? StudioBlockMetrics.handleWidth + StudioBlockMetrics.labelInset - StudioBlockMetrics.rimWidth
            : StudioBlockMetrics.labelInset
    }

    /// Collapses detail first, then the glyph - every block on a lane
    /// shares its glyph, while the title (a zoom's "1.5×") is what tells
    /// blocks apart - and only then the title.
    @ViewBuilder
    private var line: some View {
        let width = state.width
        if width >= StudioBlockMetrics.labelInset * 2 + 14 {
            ViewThatFits(in: .horizontal) {
                if let detail {
                    HStack(spacing: 5) {
                        glyph
                        HStack(spacing: 6) {
                            titleText
                            Text(detail)
                                .font(.system(size: 10.5).monospacedDigit())
                                .opacity(0.8)
                        }
                    }
                    .fixedSize()
                }
                HStack(spacing: 5) {
                    glyph
                    titleText
                }
                .fixedSize()
                if width >= 88 {
                    HStack(spacing: 5) {
                        glyph
                        titleText
                            .truncationMode(.tail)
                    }
                }
                titleText
                    .fixedSize()
                glyph
            }
            .lineLimit(1)
            .foregroundStyle(color)
            .padding(.leading, inset(isTucked: state.tuck.leading))
            .padding(.trailing, inset(isTucked: state.tuck.trailing))
            .frame(width: width, alignment: .leading)
            .allowsHitTesting(false)
        } else {
            glyph
                .foregroundStyle(color)
                .frame(width: width)
                .allowsHitTesting(false)
        }
    }

    private var glyph: some View {
        Image(systemName: systemImage)
            .font(.system(size: 10, weight: .medium))
    }

    /// Digits keep their width, so "1.5×" doesn't shuffle as it changes.
    private var titleText: Text {
        Text(title)
            .font(.system(size: 11, weight: .medium).monospacedDigit())
    }
}

/// Selection: a yellow rim around the block, widening past each end into a
/// handle marked with a line. The block itself is left exactly as it was.
struct StudioSelectionFrame: View {
    let blockWidth: CGFloat
    let blockHeight: CGFloat
    /// Handles folded inside the block's ends, against the timeline's ends.
    var tuck = StudioHandleTuck()

    var body: some View {
        let reach = StudioBlockMetrics.handleWidth
        StudioSelectionFrameShape()
            .fill(Color(nsColor: .systemYellow), style: FillStyle(eoFill: true))
            .overlay(alignment: .leading) { grip }
            .overlay(alignment: .trailing) { grip }
            .frame(
                width: blockWidth + (tuck.leading ? 0 : reach) + (tuck.trailing ? 0 : reach),
                height: blockHeight + StudioBlockMetrics.rimWidth * 2
            )
    }

    private var grip: some View {
        Capsule()
            .fill(Color.black.opacity(0.55))
            .frame(width: 1.5, height: 10)
            .frame(width: StudioBlockMetrics.handleWidth)
    }
}

/// The rim's outline: the frame's rounded rect with the selected block cut
/// out along its tightened corners, so the rim's two edges run parallel.
private struct StudioSelectionFrameShape: Shape {
    func path(in rect: CGRect) -> Path {
        let rim = StudioBlockMetrics.rimWidth
        var path = Path(roundedRect: rect, cornerRadius: StudioBlockMetrics.selectionCornerRadius, style: .continuous)
        // The frame is as wide as it is drawn: outside handles widen it, a
        // folded one sits over the block's end, so the opening always
        // starts a handle in from each side.
        var block = rect.insetBy(dx: 0, dy: rim)
        block.origin.x += StudioBlockMetrics.handleWidth
        block.size.width -= StudioBlockMetrics.handleWidth * 2
        if block.width > 0, block.height > 0 {
            path.addPath(Path(roundedRect: block, cornerRadius: StudioBlockMetrics.selectedCornerRadius, style: .continuous))
        }
        return path
    }
}

/// The mark inside an unselected block's end while the pointer would trim it.
struct StudioBlockGrip: View {
    var body: some View {
        Capsule()
            .fill(Color.white.opacity(0.9))
            .frame(width: 2, height: 10)
            .shadow(color: .black.opacity(0.25), radius: 0.5)
    }
}

/// The dashed block a drag across empty track will add. It sits in the
/// same frame the block will, minimum width included, so letting go never
/// makes it jump.
private struct StudioDraftBlock: View {
    let frame: StudioBlockFrame
    let height: CGFloat
    let tint: Color

    var body: some View {
        let shape = StudioBlockMetrics.shape
        shape
            .fill(tint.opacity(0.22))
            .overlay {
                shape.strokeBorder(tint.opacity(0.85), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            }
            .frame(width: frame.width, height: height)
            .offset(x: frame.minX, y: StudioBlockMetrics.inset)
            .allowsHitTesting(false)
    }
}
