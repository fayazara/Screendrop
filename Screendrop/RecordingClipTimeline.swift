//
//  RecordingClipTimeline.swift
//  Screendrop
//
//  Non-destructive edit map for the recording Studio. The source movie is
//  never modified: each clip keeps a range on the original recording, while
//  the editor/export timeline is the concatenation of the surviving ranges.
//

import Foundation

nonisolated struct RecordingClipSegment: Identifiable, Codable, Equatable, Sendable {
    static let minimumDuration: TimeInterval = 0.12
    static let minimumSpeed: Double = 1
    static let maximumSpeed: Double = 8
    /// Rates offered wherever a clip's speed is picked - the inspector and
    /// the timeline's context menu - so both list the same choices.
    static let speedPresets: [Double] = [1, 1.5, 2, 3, 4, 8]

    var id: UUID
    var sourceStart: TimeInterval
    var sourceEnd: TimeInterval
    /// Playback speed multiplier applied only to this clip (1...8). Baked
    /// into the composition via `AVMutableComposition.scaleTimeRange`, so
    /// video and audio speed up together and stay in sync.
    var speed: Double
    /// Level of this clip's own sound (the recording's audio, or the
    /// soundtrack standing in for it), 0...2, on top of the project volume.
    var volume: Double = 1
    /// Silences this clip's own sound without touching its level.
    var isMuted = false

    static let volumeRange: ClosedRange<Double> = 0...2

    init(
        id: UUID = UUID(),
        sourceStart: TimeInterval,
        sourceEnd: TimeInterval,
        speed: Double = 1
    ) {
        self.id = id
        self.sourceStart = sourceStart
        self.sourceEnd = sourceEnd
        self.speed = speed
    }

    /// This clip over another source range, keeping its speed and sound.
    func covering(_ start: TimeInterval, _ end: TimeInterval, id: UUID? = nil) -> RecordingClipSegment {
        var copy = self
        copy.id = id ?? self.id
        copy.sourceStart = start
        copy.sourceEnd = end
        return copy
    }

    /// What its sound plays at before the project volume: 0 when muted.
    var audibleVolume: Double {
        isMuted ? 0 : min(max(volume, Self.volumeRange.lowerBound), Self.volumeRange.upperBound)
    }

    /// Raw duration of the source range this clip covers.
    var duration: TimeInterval {
        max(0, sourceEnd - sourceStart)
    }

    /// How long this clip occupies on the edited/output timeline once its
    /// speed is applied.
    var editorDuration: TimeInterval {
        duration / rate
    }

    /// `speed` floored at normal speed, so un-normalized input (a hand-edited
    /// project, an agent edit) can never divide by zero or run backwards.
    var rate: Double {
        speed.isFinite ? max(speed, Self.minimumSpeed) : 1
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case sourceStart
        case sourceEnd
        case speed
        case volume
        case isMuted
        // Accepted for migration from the first experimental split schema.
        case start
        case end
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        sourceStart = try container.decodeIfPresent(TimeInterval.self, forKey: .sourceStart)
            ?? container.decode(TimeInterval.self, forKey: .start)
        sourceEnd = try container.decodeIfPresent(TimeInterval.self, forKey: .sourceEnd)
            ?? container.decode(TimeInterval.self, forKey: .end)
        speed = try container.decodeIfPresent(Double.self, forKey: .speed) ?? 1
        volume = try container.decodeIfPresent(Double.self, forKey: .volume) ?? 1
        isMuted = try container.decodeIfPresent(Bool.self, forKey: .isMuted) ?? false
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(sourceStart, forKey: .sourceStart)
        try container.encode(sourceEnd, forKey: .sourceEnd)
        try container.encode(speed, forKey: .speed)
        // Written only when changed, so projects that never touch a clip's
        // sound stay byte-identical on disk.
        if volume != 1 { try container.encode(volume, forKey: .volume) }
        if isMuted { try container.encode(isMuted, forKey: .isMuted) }
    }
}

nonisolated struct RecordingClipTimeline: Codable, Equatable, Sendable {
    struct Location: Equatable, Sendable {
        var segmentIndex: Int
        var segmentID: UUID
        var editorStart: TimeInterval
        var offset: TimeInterval
        var sourceTime: TimeInterval
    }

    struct Slice: Identifiable, Equatable, Sendable {
        struct ID: Hashable, Sendable {
            var segmentID: UUID
            var sourceStart: TimeInterval
            var sourceEnd: TimeInterval
        }

        var segmentID: UUID
        var sourceStart: TimeInterval
        var sourceEnd: TimeInterval
        var editorStart: TimeInterval
        var editorEnd: TimeInterval

        var id: ID {
            ID(
                segmentID: segmentID,
                sourceStart: sourceStart,
                sourceEnd: sourceEnd
            )
        }
    }

    var segments: [RecordingClipSegment]

    init(segments: [RecordingClipSegment]) {
        self.segments = segments
    }

    static func full(sourceDuration: TimeInterval) -> RecordingClipTimeline {
        let safeDuration = max(0, sourceDuration.isFinite ? sourceDuration : 0)
        guard safeDuration > 0 else { return RecordingClipTimeline(segments: []) }
        return RecordingClipTimeline(segments: [
            RecordingClipSegment(sourceStart: 0, sourceEnd: safeDuration)
        ])
    }

    static func legacyTrim(
        start: TimeInterval?,
        end: TimeInterval?,
        sourceDuration: TimeInterval
    ) -> RecordingClipTimeline {
        let safeDuration = max(0, sourceDuration.isFinite ? sourceDuration : 0)
        let safeStart = min(max(start ?? 0, 0), safeDuration)
        let safeEnd = min(max(end ?? safeDuration, safeStart), safeDuration)
        guard safeEnd - safeStart >= RecordingClipSegment.minimumDuration else {
            return full(sourceDuration: safeDuration)
        }
        return RecordingClipTimeline(segments: [
            RecordingClipSegment(sourceStart: safeStart, sourceEnd: safeEnd)
        ])
    }

    /// Total length of the edited/output timeline, honoring per-clip speed.
    var duration: TimeInterval {
        segments.reduce(0) { $0 + $1.editorDuration }
    }

    func normalized(to sourceDuration: TimeInterval) -> RecordingClipTimeline {
        let safeDuration = max(0, sourceDuration.isFinite ? sourceDuration : 0)
        var seenIDs = Set<UUID>()
        var normalized = segments.compactMap { segment -> RecordingClipSegment? in
            let start = min(max(segment.sourceStart, 0), safeDuration)
            let end = min(max(segment.sourceEnd, start), safeDuration)
            guard end - start >= RecordingClipSegment.minimumDuration else { return nil }
            let id = seenIDs.insert(segment.id).inserted ? segment.id : UUID()
            let speed = min(
                max(segment.speed.isFinite ? segment.speed : 1, RecordingClipSegment.minimumSpeed),
                RecordingClipSegment.maximumSpeed
            )
            var clip = segment.covering(start, end, id: id)
            clip.speed = speed
            clip.volume = min(
                max(segment.volume.isFinite ? segment.volume : 1, RecordingClipSegment.volumeRange.lowerBound),
                RecordingClipSegment.volumeRange.upperBound
            )
            return clip
        }

        // Clips can play in any order, but no moment of the recording
        // plays twice: a clip that overlaps one before it in the list keeps
        // the part that doesn't (its leading part, if the overlap is in
        // its middle), and keeps its identity. `taken` stays in recording
        // order.
        var taken: [ClosedRange<TimeInterval>] = []
        normalized = normalized.compactMap { segment in
            var segment = segment
            for range in taken where range.upperBound > segment.sourceStart && range.lowerBound < segment.sourceEnd {
                if range.lowerBound <= segment.sourceStart {
                    segment.sourceStart = range.upperBound
                } else {
                    segment.sourceEnd = range.lowerBound
                }
            }
            guard segment.duration >= RecordingClipSegment.minimumDuration else { return nil }
            let position = taken.lastIndex { $0.lowerBound <= segment.sourceStart }.map { $0 + 1 } ?? 0
            taken.insert(segment.sourceStart...segment.sourceEnd, at: position)
            return segment
        }

        if normalized.isEmpty, safeDuration > 0 {
            return .full(sourceDuration: safeDuration)
        }
        return RecordingClipTimeline(segments: normalized)
    }

    func location(at editorTime: TimeInterval) -> Location? {
        guard !segments.isEmpty, duration > 0 else { return nil }
        let clamped = min(max(editorTime, 0), duration)
        var editorStart: TimeInterval = 0

        for (index, segment) in segments.enumerated() {
            let editorEnd = editorStart + segment.editorDuration
            if clamped < editorEnd || index == segments.index(before: segments.endIndex) {
                // `offset` is in editor-space; a sped-up segment covers more
                // source seconds per editor second, so the source offset
                // scales up by the clip's speed.
                let offset = min(max(clamped - editorStart, 0), segment.editorDuration)
                let sourceOffset = min(offset * segment.rate, segment.duration)
                return Location(
                    segmentIndex: index,
                    segmentID: segment.id,
                    editorStart: editorStart,
                    offset: offset,
                    sourceTime: segment.sourceStart + sourceOffset
                )
            }
            editorStart = editorEnd
        }
        return nil
    }

    func sourceTime(at editorTime: TimeInterval) -> TimeInterval {
        location(at: editorTime)?.sourceTime ?? 0
    }

    func editorTime(forSourceTime sourceTime: TimeInterval) -> TimeInterval? {
        var editorStart: TimeInterval = 0
        for segment in segments {
            if sourceTime >= segment.sourceStart - 0.000_001,
               sourceTime <= segment.sourceEnd + 0.000_001 {
                let sourceOffset = min(max(sourceTime - segment.sourceStart, 0), segment.duration)
                return editorStart + sourceOffset / segment.rate
            }
            editorStart += segment.editorDuration
        }
        return nil
    }

    func editorRange(for segmentID: UUID) -> Range<TimeInterval>? {
        var editorStart: TimeInterval = 0
        for segment in segments {
            let editorEnd = editorStart + segment.editorDuration
            if segment.id == segmentID {
                return editorStart..<editorEnd
            }
            editorStart = editorEnd
        }
        return nil
    }

    func split(at editorTime: TimeInterval) -> (timeline: RecordingClipTimeline, selectedID: UUID)? {
        guard let location = location(at: editorTime) else { return nil }
        let segment = segments[location.segmentIndex]
        let sourceTime = location.sourceTime
        guard sourceTime - segment.sourceStart >= RecordingClipSegment.minimumDuration,
              segment.sourceEnd - sourceTime >= RecordingClipSegment.minimumDuration else {
            return nil
        }

        let trailingID = UUID()
        let leading = segment.covering(segment.sourceStart, sourceTime)
        let trailing = segment.covering(sourceTime, segment.sourceEnd, id: trailingID)
        var next = segments
        next.replaceSubrange(location.segmentIndex...location.segmentIndex, with: [leading, trailing])
        return (RecordingClipTimeline(segments: next), trailingID)
    }

    func deleting(segmentID: UUID) -> RecordingClipTimeline? {
        guard segments.count > 1, segments.contains(where: { $0.id == segmentID }) else {
            return nil
        }
        let next = segments.filter { $0.id != segmentID }
        guard next.reduce(0, { $0 + $1.duration }) >= RecordingClipSegment.minimumDuration else {
            return nil
        }
        return RecordingClipTimeline(segments: next)
    }

    func replacing(_ replacement: RecordingClipSegment) -> RecordingClipTimeline {
        guard let index = segments.firstIndex(where: { $0.id == replacement.id }) else {
            return self
        }
        var next = segments
        next[index] = replacement
        return RecordingClipTimeline(segments: next)
    }

    /// Cuts source-time ranges out of the timeline, splitting segments where
    /// a range lands inside one. Ranges may overlap segments partially, span
    /// several, or fall entirely in already-cut gaps (a no-op). Returns nil
    /// when nothing playable would survive.
    func removingSourceRanges(_ ranges: [ClosedRange<TimeInterval>]) -> RecordingClipTimeline? {
        let cuts = Self.mergedRanges(ranges)
        guard !cuts.isEmpty else { return self }

        var next: [RecordingClipSegment] = []
        for segment in segments {
            // Subtract every cut from this segment, keeping the surviving
            // sub-ranges in order. The leading survivor keeps the segment's
            // identity so selection and undo stay anchored.
            var pieces: [(start: TimeInterval, end: TimeInterval)] = []
            var cursor = segment.sourceStart
            for cut in cuts where cut.upperBound > segment.sourceStart && cut.lowerBound < segment.sourceEnd {
                if cut.lowerBound > cursor {
                    pieces.append((cursor, min(cut.lowerBound, segment.sourceEnd)))
                }
                cursor = max(cursor, cut.upperBound)
            }
            if cursor < segment.sourceEnd {
                pieces.append((cursor, segment.sourceEnd))
            }

            var keptSegmentID = false
            for piece in pieces where piece.end - piece.start >= RecordingClipSegment.minimumDuration {
                next.append(segment.covering(piece.start, piece.end, id: keptSegmentID ? UUID() : segment.id))
                keptSegmentID = true
            }
        }

        guard !next.isEmpty else { return nil }
        return RecordingClipTimeline(segments: next)
    }

    /// Puts a source range back into the edit: the reverse of
    /// `removingSourceRanges`. Parts already playing are left alone. A part
    /// that touches a clip grows that clip; when it closes the gap between
    /// two clips that play one after the other with the same speed and
    /// sound, they become one clip again, so cutting and restoring a passage
    /// returns the timeline it started from. A part touching nothing becomes
    /// a clip of its own, after the last clip that ends before it.
    func restoringSourceRange(_ range: ClosedRange<TimeInterval>) -> RecordingClipTimeline {
        guard range.lowerBound.isFinite, range.upperBound.isFinite,
              range.upperBound > range.lowerBound else { return self }
        let tolerance = 0.0005

        var missing = [range]
        for segment in segments {
            missing = missing.flatMap { piece -> [ClosedRange<TimeInterval>] in
                guard segment.sourceEnd > piece.lowerBound, segment.sourceStart < piece.upperBound else {
                    return [piece]
                }
                var pieces: [ClosedRange<TimeInterval>] = []
                if segment.sourceStart > piece.lowerBound {
                    pieces.append(piece.lowerBound...segment.sourceStart)
                }
                if segment.sourceEnd < piece.upperBound {
                    pieces.append(segment.sourceEnd...piece.upperBound)
                }
                return pieces
            }
        }

        var next = segments
        for piece in missing where piece.upperBound - piece.lowerBound > tolerance {
            let before = next.firstIndex { abs($0.sourceEnd - piece.lowerBound) < tolerance }
            let after = next.firstIndex { abs($0.sourceStart - piece.upperBound) < tolerance }
            if let before {
                next[before].sourceEnd = piece.upperBound
                if let after, after == before + 1, Self.soundsAlike(next[before], next[after]) {
                    next[before].sourceEnd = next[after].sourceEnd
                    next.remove(at: after)
                }
            } else if let after {
                next[after].sourceStart = piece.lowerBound
            } else {
                let anchor = next.indices
                    .filter { next[$0].sourceEnd <= piece.lowerBound }
                    .max { next[$0].sourceEnd < next[$1].sourceEnd }
                let restored = (anchor.map { next[$0] } ?? next.first)?
                    .covering(piece.lowerBound, piece.upperBound, id: UUID())
                    ?? RecordingClipSegment(sourceStart: piece.lowerBound, sourceEnd: piece.upperBound)
                next.insert(restored, at: anchor.map { $0 + 1 } ?? 0)
            }
        }
        return RecordingClipTimeline(segments: next)
    }

    /// Two clips that would play as one: same speed, level and mute.
    private static func soundsAlike(_ a: RecordingClipSegment, _ b: RecordingClipSegment) -> Bool {
        a.speed == b.speed && a.volume == b.volume && a.isMuted == b.isMuted
    }

    /// Overlapping/touching ranges collapsed into disjoint sorted ranges;
    /// empty and non-finite ranges are dropped.
    static func mergedRanges(_ ranges: [ClosedRange<TimeInterval>]) -> [ClosedRange<TimeInterval>] {
        let sorted = ranges
            .filter { $0.lowerBound.isFinite && $0.upperBound.isFinite && $0.upperBound > $0.lowerBound }
            .sorted { $0.lowerBound < $1.lowerBound }
        var merged: [ClosedRange<TimeInterval>] = []
        for range in sorted {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    func slices(overlapping sourceStart: TimeInterval, sourceEnd: TimeInterval) -> [Slice] {
        guard sourceEnd > sourceStart else { return [] }
        var result: [Slice] = []
        var editorOffset: TimeInterval = 0

        for segment in segments {
            let overlapStart = max(sourceStart, segment.sourceStart)
            let overlapEnd = min(sourceEnd, segment.sourceEnd)
            if overlapEnd > overlapStart {
                let editorStart = editorOffset + (overlapStart - segment.sourceStart) / segment.rate
                let editorEnd = editorOffset + (overlapEnd - segment.sourceStart) / segment.rate
                result.append(Slice(
                    segmentID: segment.id,
                    sourceStart: overlapStart,
                    sourceEnd: overlapEnd,
                    editorStart: editorStart,
                    editorEnd: editorEnd
                ))
            }
            editorOffset += segment.editorDuration
        }
        return result
    }

    /// Where a stretch of the recording shows as one block on the edited
    /// timeline. In recording order its pieces always touch (a cut removes
    /// the time between them), so this is first to last. Once clips are
    /// reordered they may not, and the longest run that touches stands for
    /// it.
    func editorSpan(overlapping sourceStart: TimeInterval, sourceEnd: TimeInterval) -> Range<TimeInterval>? {
        var best: Range<TimeInterval>?
        var run: Range<TimeInterval>?
        for slice in slices(overlapping: sourceStart, sourceEnd: sourceEnd) {
            if let current = run, abs(current.upperBound - slice.editorStart) < 0.000_5 {
                run = current.lowerBound..<slice.editorEnd
            } else {
                run = slice.editorStart..<slice.editorEnd
            }
            if let run, run.upperBound - run.lowerBound > (best.map { $0.upperBound - $0.lowerBound } ?? -1) {
                best = run
            }
        }
        return best
    }

    func isUnedited(sourceDuration: TimeInterval) -> Bool {
        guard segments.count == 1, let only = segments.first else { return false }
        return abs(only.sourceStart) < 0.000_001
            && abs(only.sourceEnd - sourceDuration) < 0.000_001
            && abs(only.speed - 1) < 0.000_001
            && only.volume == 1 && !only.isMuted
    }

    /// Every cut on the edited timeline: where each clip starts, and the end.
    var editPoints: [TimeInterval] {
        var points: [TimeInterval] = []
        var cursor: TimeInterval = 0
        for segment in segments {
            points.append(cursor)
            cursor += segment.editorDuration
        }
        points.append(cursor)
        return points
    }

    /// The cut with a stretch of the edited video taken out, everything
    /// after closing up. Clips the stretch only partly covers are trimmed
    /// or split; the leading piece keeps the clip's identity. Nil when
    /// nothing would be left.
    func removingEditorRange(_ range: ClosedRange<TimeInterval>) -> RecordingClipTimeline? {
        var next: [RecordingClipSegment] = []
        var editorStart: TimeInterval = 0
        for segment in segments {
            let editorEnd = editorStart + segment.editorDuration
            defer { editorStart = editorEnd }
            let cutLow = max(range.lowerBound, editorStart)
            let cutHigh = min(range.upperBound, editorEnd)
            guard cutHigh > cutLow else {
                next.append(segment)
                continue
            }
            func source(_ editor: TimeInterval) -> TimeInterval {
                min(segment.sourceStart + (editor - editorStart) * segment.rate, segment.sourceEnd)
            }
            var keptID = false
            if cutLow - editorStart > 0.000_5 {
                next.append(segment.covering(segment.sourceStart, source(cutLow)))
                keptID = true
            }
            if editorEnd - cutHigh > 0.000_5 {
                next.append(segment.covering(source(cutHigh), segment.sourceEnd, id: keptID ? UUID() : segment.id))
            }
        }
        let kept = next.filter { $0.duration >= RecordingClipSegment.minimumDuration }
        guard !kept.isEmpty else { return nil }
        return RecordingClipTimeline(segments: kept)
    }

    /// The stretches of the recording that play inside an edited range.
    func sourceRanges(inEditorRange range: ClosedRange<TimeInterval>) -> [ClosedRange<TimeInterval>] {
        var ranges: [ClosedRange<TimeInterval>] = []
        var editorStart: TimeInterval = 0
        for segment in segments {
            let editorEnd = editorStart + segment.editorDuration
            defer { editorStart = editorEnd }
            let low = max(range.lowerBound, editorStart)
            let high = min(range.upperBound, editorEnd)
            guard high > low else { continue }
            let start = segment.sourceStart + (low - editorStart) * segment.rate
            let end = min(segment.sourceStart + (high - editorStart) * segment.rate, segment.sourceEnd)
            if end > start { ranges.append(start...end) }
        }
        return ranges
    }

    /// Every stretch of the recording no clip plays, at the cut it was taken
    /// out of. Slivers shorter than a couple of frames are left out: they
    /// come from trims landing between frames, not from a cut.
    func cutSeams(sourceDuration: TimeInterval) -> [RecordingCutSeam] {
        guard sourceDuration > 0, !segments.isEmpty else { return [] }
        let tolerance = 0.001
        var seams: [RecordingCutSeam] = []

        func add(_ start: TimeInterval, _ end: TimeInterval) {
            guard end - start > 0.08 else { return }
            var editorStart: TimeInterval = 0
            var following: TimeInterval?
            for segment in segments {
                let editorEnd = editorStart + segment.editorDuration
                if abs(segment.sourceEnd - start) < tolerance {
                    seams.append(RecordingCutSeam(source: start...end, editorTime: editorEnd))
                    return
                }
                if following == nil, abs(segment.sourceStart - end) < tolerance { following = editorStart }
                editorStart = editorEnd
            }
            if let following { seams.append(RecordingCutSeam(source: start...end, editorTime: following)) }
        }

        var cursor: TimeInterval = 0
        for used in Self.mergedRanges(segments.map { $0.sourceStart...max($0.sourceStart, $0.sourceEnd) }) {
            add(cursor, used.lowerBound)
            cursor = max(cursor, used.upperBound)
        }
        add(cursor, sourceDuration)
        return seams
    }

    /// Editor times of cuts that jump back in the recording, where the
    /// clips have been put in a new order. Motion (zoom, the pointer) lands
    /// on these instead of easing across from another moment. Ordinary
    /// forward cuts keep their easing.
    var hardCuts: [TimeInterval] {
        var cuts: [TimeInterval] = []
        var editorStart: TimeInterval = 0
        var previous: RecordingClipSegment?
        for segment in segments {
            if let previous, segment.sourceStart < previous.sourceEnd - 0.000_5 {
                cuts.append(editorStart)
            }
            editorStart += segment.editorDuration
            previous = segment
        }
        return cuts
    }

    /// The cut with one clip moved to a new position in the list.
    func moving(segmentID: UUID, to destination: Int) -> RecordingClipTimeline? {
        guard let index = segments.firstIndex(where: { $0.id == segmentID }) else { return nil }
        let target = min(max(destination, 0), segments.count - 1)
        guard target != index else { return nil }
        var next = segments
        let segment = next.remove(at: index)
        next.insert(segment, at: target)
        return RecordingClipTimeline(segments: next)
    }

    /// The clip playing at an editor time.
    func segment(at editorTime: TimeInterval) -> RecordingClipSegment? {
        location(at: editorTime).map { segments[$0.segmentIndex] }
    }
}

nonisolated extension RecordingClipSegment {
    /// "1.5×", "2×": trailing zeros dropped.
    static func speedTitle(_ speed: Double) -> String {
        let rounded = (speed * 100).rounded() / 100
        let text = rounded == rounded.rounded()
            ? String(Int(rounded))
            : String(format: "%g", rounded)
        return "\(text)×"
    }
}

/// Footage cut out of the video, and the place on the edited timeline it was
/// cut from.
nonisolated struct RecordingCutSeam: Identifiable, Equatable, Sendable {
    let source: ClosedRange<TimeInterval>
    let editorTime: TimeInterval

    var id: Int { Int((source.lowerBound * 1000).rounded()) }
    var length: TimeInterval { source.upperBound - source.lowerBound }
}

// MARK: - Bulk lookups

/// The same time mapping as `RecordingClipTimeline`, prepared once so each
/// lookup is a binary search. For work that maps thousands of times over a
/// cut with hundreds of clips: motion timelines, transcripts, clicks.
nonisolated struct RecordingClipLookup: Sendable {
    let duration: TimeInterval
    private let segments: [RecordingClipSegment]
    private let editorStarts: [TimeInterval]
    private let editorEnds: [TimeInterval]
    /// Clip indices in recording order. Nil when clips overlap in the
    /// recording (never after `normalized`), where only a scan in list order
    /// gives the first match.
    private let recordingOrder: [Int]?

    private static let tolerance = 0.000_001

    init(_ timeline: RecordingClipTimeline) {
        segments = timeline.segments
        var starts: [TimeInterval] = []
        var ends: [TimeInterval] = []
        starts.reserveCapacity(segments.count)
        ends.reserveCapacity(segments.count)
        var cursor: TimeInterval = 0
        for segment in segments {
            starts.append(cursor)
            cursor += segment.editorDuration
            ends.append(cursor)
        }
        editorStarts = starts
        editorEnds = ends
        duration = cursor

        let clips = timeline.segments
        let order = clips.indices.sorted { clips[$0].sourceStart < clips[$1].sourceStart }
        let isDisjoint = zip(order, order.dropFirst()).allSatisfy { a, b in
            clips[a].duration > 3 * Self.tolerance && clips[a].sourceEnd <= clips[b].sourceStart
        }
        recordingOrder = isDisjoint ? order : nil
    }

    func sourceTime(at editorTime: TimeInterval) -> TimeInterval {
        guard !segments.isEmpty, duration > 0 else { return 0 }
        let clamped = min(max(editorTime, 0), duration)
        var low = 0
        var high = segments.count - 1
        while low < high {
            let middle = (low + high) / 2
            if clamped < editorEnds[middle] { high = middle } else { low = middle + 1 }
        }
        let segment = segments[low]
        let offset = min(max(clamped - editorStarts[low], 0), segment.editorDuration)
        return segment.sourceStart + min(offset * segment.rate, segment.duration)
    }

    /// Where a moment of the recording plays, or nil when it was cut. A
    /// moment on the seam between two clips belongs to both ends, so a
    /// playhead placed there never falls in a gap.
    func editorTime(forSourceTime time: TimeInterval) -> TimeInterval? {
        guard let index = firstClip(near: time, where: {
            time >= $0.sourceStart - Self.tolerance && time <= $0.sourceEnd + Self.tolerance
        }) else { return nil }
        let segment = segments[index]
        return editorStarts[index]
            + min(max(time - segment.sourceStart, 0), segment.duration) / segment.rate
    }

    /// Where a recorded event plays, or nil when it was cut. Half-open: an
    /// event exactly on a clip's end doesn't leak into the cut's far side.
    func editorTime(forSourceEvent time: TimeInterval) -> TimeInterval? {
        guard let index = clipIndex(forSourceEvent: time) else { return nil }
        let segment = segments[index]
        return editorStarts[index] + (time - segment.sourceStart) / segment.rate
    }

    func keepsSourceEvent(at time: TimeInterval) -> Bool {
        clipIndex(forSourceEvent: time) != nil
    }

    private func clipIndex(forSourceEvent time: TimeInterval) -> Int? {
        firstClip(near: time) { time >= $0.sourceStart && time < $0.sourceEnd }
    }

    /// The first clip, in playing order, that `matches`.
    private func firstClip(
        near time: TimeInterval,
        where matches: (RecordingClipSegment) -> Bool
    ) -> Int? {
        guard let recordingOrder else { return segments.firstIndex(where: matches) }
        var low = 0
        var high = recordingOrder.count
        while low < high {
            let middle = (low + high) / 2
            if segments[recordingOrder[middle]].sourceStart - Self.tolerance <= time {
                low = middle + 1
            } else {
                high = middle
            }
        }
        // Clips don't overlap, so only the last one starting before `time`
        // and its neighbor across a seam can hold it.
        var best: Int?
        for position in max(0, low - 2)..<low {
            let index = recordingOrder[position]
            if matches(segments[index]) { best = min(best ?? index, index) }
        }
        return best
    }
}
