import Foundation

/// A line drawn while a drag is held against something.
nonisolated struct SnapGuide: Equatable {
    var isVertical: Bool
    var position: Double
    var start: Double
    var end: Double
    /// Set for a spacing indicator: the gap it measures.
    var gap: Double?
}

/// Smart guides: lines a moving box up with the edges and middles of the shapes around it and of
/// the screenshot, and evens out the gaps in a row. What to line up with is collected once, when
/// the drag starts. After Designer's `Snapping.swift`.
nonisolated struct SnapEngine {
    /// Everything edges and middles line up with.
    var boxes: [Box] = []
    /// The shapes alone, for even spacing.
    var siblings: [Box] = []

    enum Axis { case x, y }

    struct Result {
        var delta = Vec(0, 0)
        var snappedX = false
        var snappedY = false
        var guides: [SnapGuide] = []
    }

    /// Lines up a moving box. The positions (0 its near edge, 0.5 its middle, 1 its far edge)
    /// choose which of its lines take part on each axis.
    func snap(_ box: Box, threshold: Double, xs: [Double] = [0, 0.5, 1], ys: [Double] = [0, 0.5, 1]) -> Result {
        var result = Result()
        let x = best(box, .x, xs, threshold)
        let y = best(box, .y, ys, threshold)
        result.delta = Vec(x?.offset ?? 0, y?.offset ?? 0)
        result.snappedX = x != nil
        result.snappedY = y != nil
        let snapped = Box(box.x + result.delta.x, box.y + result.delta.y, box.w, box.h)
        if let x { result.guides += x.isSpacing ? spacingGuides(snapped, .x) : guides(snapped, .x, xs) }
        if let y { result.guides += y.isSpacing ? spacingGuides(snapped, .y) : guides(snapped, .y, ys) }
        return result
    }

    func snap(_ point: Vec, threshold: Double, x: Bool = true, y: Bool = true) -> Result {
        snap(Box(point.x, point.y, 0, 0), threshold: threshold, xs: x ? [0] : [], ys: y ? [0] : [])
    }

    // MARK: - Alignment

    private func low(_ box: Box, _ axis: Axis) -> Double { axis == .x ? box.minX : box.minY }
    private func size(_ box: Box, _ axis: Axis) -> Double { axis == .x ? box.w : box.h }
    private func high(_ box: Box, _ axis: Axis) -> Double { low(box, axis) + size(box, axis) }
    private func across(_ axis: Axis) -> Axis { axis == .x ? .y : .x }

    private func best(
        _ box: Box, _ axis: Axis, _ positions: [Double], _ threshold: Double
    ) -> (offset: Double, isSpacing: Bool)? {
        guard !positions.isEmpty else { return nil }
        var best: Double?
        for other in boxes {
            for position in [0, 0.5, 1] {
                let line = low(other, axis) + size(other, axis) * position
                for own in positions {
                    let offset = line - (low(box, axis) + size(box, axis) * own)
                    if abs(offset) < threshold, abs(offset) < abs(best ?? .infinity) { best = offset }
                }
            }
        }
        // Even spacing only wins when it is the closer of the two.
        if box.w > 0, box.h > 0, let offset = spacing(box, axis, threshold),
           abs(offset) < abs(best ?? .infinity) - 0.01 {
            return (offset, true)
        }
        return best.map { ($0, false) }
    }

    private func guides(_ box: Box, _ axis: Axis, _ positions: [Double]) -> [SnapGuide] {
        let other = across(axis)
        let lines = positions.compactMap { position -> SnapGuide? in
            let line = low(box, axis) + size(box, axis) * position
            let matches = boxes.filter { target in
                [0, 0.5, 1].contains { abs(low(target, axis) + size(target, axis) * $0 - line) < 0.01 }
            }
            guard !matches.isEmpty else { return nil }
            return SnapGuide(
                isVertical: axis == .x,
                position: line,
                start: Swift.min(low(box, other), matches.map { low($0, other) }.min()!),
                end: Swift.max(high(box, other), matches.map { high($0, other) }.max()!)
            )
        }
        // With both edges lined up, a line through the middle says nothing more.
        return lines.count == 3 ? [lines[0], lines[2]] : lines
    }

    // MARK: - Even spacing

    /// The shapes in the same row (or column), clear of the box.
    private func row(_ box: Box, _ axis: Axis) -> [Box] {
        let other = across(axis)
        return siblings.filter {
            high($0, other) > low(box, other) && low($0, other) < high(box, other)
                && !$0.contains(box) && !box.contains($0)
        }
    }

    private func neighbours(_ box: Box, _ axis: Axis, in row: [Box], slack: Double) -> (before: Box?, after: Box?) {
        (
            row.filter { high($0, axis) <= low(box, axis) + slack }.max { high($0, axis) < high($1, axis) },
            row.filter { low($0, axis) >= high(box, axis) - slack }.min { low($0, axis) < low($1, axis) }
        )
    }

    private func gaps(_ row: [Box], _ axis: Axis) -> [(a: Box, b: Box, gap: Double)] {
        let sorted = row.sorted { low($0, axis) < low($1, axis) }
        return zip(sorted, sorted.dropFirst()).compactMap { a, b in
            let gap = low(b, axis) - high(a, axis)
            return gap > 0.01 ? (a, b, gap) : nil
        }
    }

    private func spacing(_ box: Box, _ axis: Axis, _ threshold: Double) -> Double? {
        let row = row(box, axis)
        let (before, after) = neighbours(box, axis, in: row, slack: threshold)
        var offsets: [Double] = []
        if let before, let after {
            let room = low(after, axis) - high(before, axis)
            if room > size(box, axis) {
                offsets.append(high(before, axis) + (room - size(box, axis)) / 2 - low(box, axis))
            }
        }
        for gap in gaps(row, axis) {
            if let before { offsets.append(high(before, axis) + gap.gap - low(box, axis)) }
            if let after { offsets.append(low(after, axis) - gap.gap - high(box, axis)) }
        }
        return offsets.filter { abs($0) < threshold }.min { abs($0) < abs($1) }
    }

    private func spacingGuides(_ box: Box, _ axis: Axis) -> [SnapGuide] {
        let row = row(box, axis), other = across(axis)
        let (before, after) = neighbours(box, axis, in: row, slack: 0.5)
        var own: [(a: Box, b: Box, gap: Double)] = []
        if let before { own.append((before, box, low(box, axis) - high(before, axis))) }
        if let after { own.append((box, after, low(after, axis) - high(box, axis))) }
        let others = gaps(row, axis).filter { gap in !(gap.a == before && gap.b == after) }
        // Only the gaps that came out the same are worth pointing at.
        let all = own + others
        let even = own.map(\.gap).first { gap in all.filter { abs($0.gap - gap) < 0.5 }.count > 1 }
        guard let even else { return [] }
        return all.filter { abs($0.gap - even) < 0.5 }.map { pair in
            let start = Swift.max(low(pair.a, other), low(pair.b, other))
            let end = Swift.min(high(pair.a, other), high(pair.b, other))
            return SnapGuide(
                isVertical: axis == .y,
                position: (start + end) / 2,
                start: high(pair.a, axis),
                end: low(pair.b, axis),
                gap: pair.gap
            )
        }
    }
}
