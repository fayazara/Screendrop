//
//  RecordingPointerTimeline.swift
//  Screendrop
//
//  Deterministic reconstruction of the pointer that was deliberately omitted
//  from the screen master. Raw pointer samples select an intentional target;
//  fixed-step, interaction-specific springs produce the displayed motion.
//  Source events are remapped through the clip edit before integration, so
//  preview and export interpolate the same immutable edited-time timeline.
//

import CoreGraphics
import Foundation

nonisolated struct PointerPressFrame: Sendable, Equatable {
    /// Exact recorded press coordinate. The smoothed cursor may still be
    /// settling when the click lands, but feedback must mark the real target.
    var location: CGPoint
    var progress: Double
}

nonisolated struct PointerFrame: Sendable, Equatable {
    /// Normalized recording coordinate, with a top-left origin.
    var location: CGPoint
    var artworkID: String?
    /// Interaction and visibility magnification, anchored at the pointer artwork's anchor point.
    var magnification: Double
    var tiltDegrees: Double
    var opacity: Double
    var blurRadius: Double
    var press: PointerPressFrame?
}

nonisolated struct PointerTimeline: Sendable {
    static let stepRate: Double = 120

    private static let anticipationWindow: TimeInterval = 0.5
    private static let interceptWindow: TimeInterval = 0.175
    private static let pressAnticipation: TimeInterval = 0.13
    /// A cursor that only says what's under the pointer (I-beam, resize)
    /// takes over this long before the click that uses it, as the pointer
    /// heads in.
    private static let intentLead: TimeInterval = anticipationWindow
    private static let orphanPressHold: TimeInterval = 0.15
    private static let pulseDuration = PointerPressEffectStyle.duration
    private static let tiltSampleWindow: TimeInterval = 0.4
    private static let tiltGain = 0.03
    private static let tiltWeight = 0.5
    /// A lean past this reads as the pointer wobbling, not being swung.
    private static let maxTiltDegrees = 8.0
    private static let revealLeadWindow: TimeInterval = 0.25
    /// Keys this close together are typing, not a lone key or shortcut.
    private static let typingRunGap: TimeInterval = 1
    /// The pointer starts leaving just before the first letter lands.
    private static let typingHideLead: TimeInterval = 0.15

    private let frames: [PointerFrame]
    private let duration: TimeInterval
    private let artworkByID: [String: PointerArtwork]
    private let fallbackArtwork: PointerArtwork?

    static let empty = PointerTimeline(
        frames: [],
        duration: 0,
        artworkByID: [:],
        fallbackArtwork: nil
    )

    private init(
        frames: [PointerFrame],
        duration: TimeInterval,
        artworkByID: [String: PointerArtwork],
        fallbackArtwork: PointerArtwork?
    ) {
        self.frames = frames
        self.duration = duration
        self.artworkByID = artworkByID
        self.fallbackArtwork = fallbackArtwork
    }

    func frame(at time: TimeInterval) -> PointerFrame? {
        guard !frames.isEmpty else { return nil }
        guard frames.count > 1, duration > 0 else { return frames.first }

        let position = min(max(time, 0), duration) * Self.stepRate
        let index = Int(position)
        guard index < frames.count - 1 else { return frames[frames.count - 1] }

        let fraction = position - Double(index)
        let a = frames[index]
        let b = frames[index + 1]
        return PointerFrame(
            location: CGPoint(
                x: a.location.x + (b.location.x - a.location.x) * fraction,
                y: a.location.y + (b.location.y - a.location.y) * fraction
            ),
            artworkID: fraction < 0.5 ? a.artworkID : b.artworkID,
            magnification: a.magnification + (b.magnification - a.magnification) * fraction,
            tiltDegrees: a.tiltDegrees
                + (b.tiltDegrees - a.tiltDegrees) * fraction,
            opacity: a.opacity + (b.opacity - a.opacity) * fraction,
            blurRadius: a.blurRadius + (b.blurRadius - a.blurRadius) * fraction,
            press: fraction < 0.5 ? a.press : b.press
        )
    }

    /// Compatibility helper retained for existing camera and preview callers.
    func location(at time: TimeInterval) -> CGPoint? {
        frame(at: time)?.location
    }

    func artwork(id: String?) -> PointerArtwork? {
        guard let id else { return fallbackArtwork }
        return artworkByID[id] ?? fallbackArtwork
    }

    /// The same motion with every artwork, the fallback included, replaced
    /// by `transform`.
    func mappingArtwork(_ transform: (PointerArtwork) -> PointerArtwork) -> PointerTimeline {
        PointerTimeline(
            frames: frames,
            duration: duration,
            artworkByID: artworkByID.mapValues(transform),
            fallbackArtwork: fallbackArtwork.map(transform)
        )
    }

    static func build(
        capture: PointerCaptureFile,
        duration: TimeInterval,
        recordingSizeInPoints: CGSize = CGSize(width: 1_000, height: 1_000),
        fallbackArtwork: PointerArtwork? = nil,
        steadyCursorImages: Set<Data> = [],
        hideAfterInactivity: TimeInterval? = nil,
        hidesWhileTyping: Bool = false,
        tilt: RecordingCursorTilt = .lean,
        clipTimeline: RecordingClipTimeline? = nil
    ) -> PointerTimeline {
        guard duration.isFinite, duration > 0 else { return .empty }
        let timelineDuration = clipTimeline?.duration ?? duration
        guard timelineDuration.isFinite, timelineDuration > 0 else { return .empty }
        // Frames that open footage from another moment, where the pointer
        // lands instead of gliding over from where it was.
        let hardCutFrames = Set((clipTimeline?.hardCuts ?? []).map { Int(($0 * stepRate).rounded(.up)) })

        let safeSize = CGSize(
            width: recordingSizeInPoints.width > 0 ? recordingSizeInPoints.width : 1_000,
            height: recordingSizeInPoints.height > 0 ? recordingSizeInPoints.height : 1_000
        )
        let stream = PointerStreamSanitizer.sanitize(
            capture,
            options: PointerSanitizeOptions(
                recordingSizeInPoints: safeSize
            )
        )
        let sourceSamples = stream.samples.filter {
            $0.time.isFinite && $0.x.isFinite && $0.y.isFinite
        }
        let samples = timelineSamples(
            from: sourceSamples,
            clipTimeline: clipTimeline
        )
        guard let firstSample = samples.first else { return .empty }

        let pressSamples = samples.filter { $0.kind == .press }
        let activitySamples = Self.activitySamples(in: samples)
        let typingTimes = hidesWhileTyping
            ? Self.typingTimes(in: capture, clipTimeline: clipTimeline)
            : []
        let intervals = pressIntervals(
            from: samples,
            duration: timelineDuration
        )

        var artworkByID: [String: PointerArtwork] = [:]
        for artwork in stream.artwork where artworkByID[artwork.artworkID] == nil {
            artworkByID[artwork.artworkID] = artwork
        }

        // Hovering text or a resize handle changes the macOS cursor, but on
        // video that reads as noise. Only the steady cursors (arrow, hand)
        // show on hover; any other shape shows from just before the press
        // that uses it, through the drag, until macOS changes it again.
        // An empty `steadyCursorImages` keeps the cursor as recorded.
        let shapesIntent = !steadyCursorImages.isEmpty
        let steadyArtworkIDs = Set(artworkByID.values.filter {
            steadyCursorImages.contains($0.imageData) || $0.isBrowserHand
        }.map(\.artworkID))
        func isIntentCursor(_ id: String?) -> Bool {
            guard shapesIntent, let id, artworkByID[id] != nil else { return false }
            return !steadyArtworkIDs.contains(id)
        }
        var restingArtworkID = samples.first { !isIntentCursor($0.artworkID) }?.artworkID
        var heldIntentID: String?

        let frameCount = max(2, Int((timelineDuration * stepRate).rounded(.up)) + 1)
        let dt = 1 / stepRate
        var xSpring = DampedSpring(position: firstSample.x)
        var ySpring = DampedSpring(position: firstSample.y)
        var magnificationSpring = DampedSpring(position: 1)
        var opacitySpring = DampedSpring(position: 1)
        var blurSpring = DampedSpring(position: 0)

        var sampleIndex = -1
        var activityIndex = -1
        var typingIndex = -1
        var latestPressIndex = -1
        var pressIntervalIndex = 0
        var currentArtworkID = firstSample.artworkID
        var frames: [PointerFrame] = []
        frames.reserveCapacity(frameCount)

        for frameIndex in 0..<frameCount {
            let time = min(Double(frameIndex) * dt, timelineDuration)

            while sampleIndex + 1 < samples.count,
                  samples[sampleIndex + 1].time <= time {
                sampleIndex += 1
                let sample = samples[sampleIndex]
                currentArtworkID = sample.artworkID
            }

            while activityIndex + 1 < activitySamples.count,
                  activitySamples[activityIndex + 1].time <= time {
                activityIndex += 1
            }
            while latestPressIndex + 1 < pressSamples.count,
                  pressSamples[latestPressIndex + 1].time <= time {
                latestPressIndex += 1
            }
            while pressIntervalIndex < intervals.count,
                  intervals[pressIntervalIndex].end < time {
                pressIntervalIndex += 1
            }

            let latest = sampleIndex >= 0 ? samples[sampleIndex] : firstSample
            var target = latest.location
            var approachingPress = false
            let upcomingPressIndex = latestPressIndex + 1
            if upcomingPressIndex < pressSamples.count {
                let press = pressSamples[upcomingPressIndex]
                let remaining = press.time - time
                if remaining >= 0, remaining <= anticipationWindow {
                    target = press.location
                    approachingPress = remaining <= interceptWindow
                }
            }

            let isPressed = pressIntervalIndex < intervals.count
                && intervals[pressIntervalIndex].contains(time)

            var shownArtworkID = currentArtworkID
            if shapesIntent {
                var leadIntentID: String?
                if upcomingPressIndex < pressSamples.count {
                    let press = pressSamples[upcomingPressIndex]
                    let remaining = press.time - time
                    if remaining >= 0, remaining <= intentLead, isIntentCursor(press.artworkID) {
                        leadIntentID = press.artworkID
                    }
                }
                if isIntentCursor(currentArtworkID) {
                    if isPressed {
                        heldIntentID = currentArtworkID
                    } else if heldIntentID != currentArtworkID {
                        heldIntentID = nil
                    }
                } else {
                    restingArtworkID = currentArtworkID
                    if !isPressed { heldIntentID = nil }
                }
                if let leadIntentID {
                    shownArtworkID = leadIntentID
                } else if isIntentCursor(currentArtworkID), heldIntentID != currentArtworkID {
                    shownArtworkID = restingArtworkID
                }
            }
            // A drag sample is authoritative even if a press sample was lost
            // to permissions or an interrupted capture. Release immediately
            // becomes the latest sample and returns to the ordinary spring.
            let isDragging = latest.kind == .drag
            let motion = isDragging
                ? PointerSpring.track
                : (approachingPress ? PointerSpring.intercept : PointerSpring.glide)
            if hardCutFrames.contains(frameIndex) {
                xSpring = DampedSpring(position: target.x)
                ySpring = DampedSpring(position: target.y)
            } else {
                xSpring.step(toward: target.x, using: motion, dt: dt)
                ySpring.step(toward: target.y, using: motion, dt: dt)
            }

            while typingIndex + 1 < typingTimes.count,
                  typingTimes[typingIndex + 1] <= time {
                typingIndex += 1
            }

            var isHidden = false
            if !isPressed {
                let nextActivity = activityIndex + 1 < activitySamples.count
                    ? activitySamples[activityIndex + 1]
                    : nil
                let willMoveSoon = nextActivity.map {
                    $0.time - time <= revealLeadWindow
                } ?? false
                let lastActivityTime = activityIndex >= 0
                    ? activitySamples[activityIndex].time
                    : -Double.infinity
                // Resting too long.
                if let hideAfterInactivity,
                   hideAfterInactivity > 0,
                   activityIndex >= 0,
                   time - lastActivityTime > hideAfterInactivity {
                    isHidden = !willMoveSoon
                }
                // Typing since the pointer last moved: it stays away until
                // the pointer is used again.
                if typingIndex >= 0, typingTimes[typingIndex] > lastActivityTime {
                    isHidden = isHidden || !willMoveSoon
                }
            }

            let targetMagnification = (isPressed ? 0.8 : 1) * (isHidden ? 0.8 : 1)
            magnificationSpring.step(toward: targetMagnification, using: PointerSpring.settle, dt: dt)
            opacitySpring.step(toward: isHidden ? 0 : 1, using: PointerSpring.settle, dt: dt)
            blurSpring.step(toward: isHidden ? 5 : 0, using: PointerSpring.settle, dt: dt)

            let press: PointerPressFrame?
            if latestPressIndex >= 0 {
                let event = pressSamples[latestPressIndex]
                let elapsed = time - event.time
                press = elapsed <= pulseDuration
                    ? PointerPressFrame(
                        location: event.location,
                        progress: min(max(elapsed / pulseDuration, 0), 1)
                    )
                    : nil
            } else {
                press = nil
            }

            frames.append(PointerFrame(
                location: CGPoint(x: xSpring.position, y: ySpring.position),
                artworkID: shownArtworkID,
                magnification: magnificationSpring.position,
                tiltDegrees: 0,
                opacity: min(max(opacitySpring.position, 0), 1),
                blurRadius: max(0, blurSpring.position),
                press: press
            ))
        }

        switch tilt {
        case .upright:
            break
        case .lean:
            applyLean(to: &frames, recordingSize: safeSize, hardCutFrames: hardCutFrames)
        case .follow:
            applyFollow(to: &frames, recordingSize: safeSize, hardCutFrames: hardCutFrames)
        }

        return PointerTimeline(
            frames: frames,
            duration: timelineDuration,
            artworkByID: artworkByID,
            fallbackArtwork: fallbackArtwork
        )
    }

    /// When typing starts and continues, on the timeline's clock, for
    /// hiding the pointer while text goes in. A key counts when another
    /// one lands within `typingRunGap` of it, so a lone key doesn't hide
    /// the pointer; shortcuts never count.
    private static func typingTimes(
        in capture: PointerCaptureFile,
        clipTimeline: RecordingClipTimeline?
    ) -> [TimeInterval] {
        let chordTimes = capture.keystrokes
            .filter { !$0.modifiers.isEmpty }
            .map(\.time)
            .sorted()
        let presses = capture.keyPresses
            .filter { $0.kind != .modifier && $0.time.isFinite }
            .map(\.time)
            .sorted()
        var keys: [TimeInterval] = []
        keys.reserveCapacity(presses.count)
        var chordIndex = 0
        for time in presses {
            while chordIndex < chordTimes.count, chordTimes[chordIndex] < time - 0.05 {
                chordIndex += 1
            }
            let isChord = chordIndex < chordTimes.count && chordTimes[chordIndex] <= time + 0.05
            if !isChord { keys.append(time) }
        }
        var result: [TimeInterval] = []
        for (index, time) in keys.enumerated() {
            let previousIsClose = index > 0 && time - keys[index - 1] <= typingRunGap
            let nextIsClose = index + 1 < keys.count && keys[index + 1] - time <= typingRunGap
            guard previousIsClose || nextIsClose else { continue }
            let mapped: TimeInterval?
            if let clipTimeline {
                mapped = editorTime(forSourceEventTime: time, in: clipTimeline)
            } else {
                mapped = time
            }
            if let mapped { result.append(max(0, mapped - typingHideLead)) }
        }
        return result.sorted()
    }

    /// The moments the pointer was in use, for hiding it at rest: a press,
    /// or a sample that actually moved it. Samples that only repeat where
    /// it already was (a seed at a cut, an idle report) don't count, so a
    /// resting pointer stays hidden across cuts.
    private static func activitySamples(in samples: [PointerStreamEvent]) -> [PointerStreamEvent] {
        let threshold = 0.000_5
        var result: [PointerStreamEvent] = []
        var last: CGPoint?
        for sample in samples {
            let location = sample.location
            defer { last = location }
            switch sample.kind {
            case .press, .release, .drag:
                result.append(sample)
            default:
                guard let last else { continue }
                if abs(location.x - last.x) > threshold || abs(location.y - last.y) > threshold {
                    result.append(sample)
                }
            }
        }
        return result
    }

    /// The lean follows its target through a soft spring, so a change of
    /// direction swings the pointer back gently instead of rocking it.
    private static func applyLean(
        to frames: inout [PointerFrame],
        recordingSize: CGSize,
        hardCutFrames: Set<Int>
    ) {
        let dt = 1 / stepRate
        let tiltOffset = max(1, Int((tiltSampleWindow * stepRate).rounded()))
        let recordingWidth = max(Double(recordingSize.width), 1)
        var tiltSpring = DampedSpring(position: 0)
        var latestHardCut = 0
        for index in frames.indices {
            if hardCutFrames.contains(index) { latestHardCut = index }
            let previous = frames[max(latestHardCut, index - tiltOffset)].location
            let current = frames[index].location
            let deltaInPoints = (current.x - previous.x) * recordingWidth
            let target = min(max(
                deltaInPoints * tiltGain * tiltWeight,
                -maxTiltDegrees
            ), maxTiltDegrees)
            tiltSpring.step(toward: target, using: PointerSpring.lean, dt: dt)
            frames[index].tiltDegrees = tiltSpring.position
        }
    }

    /// Where an arrow's tip points at rest, in degrees on screen (y down):
    /// up and a little left, like the macOS arrow and the upright vector ones.
    private static let followRestHeading = -120.0
    /// The furthest the tip turns toward its heading.
    private static let followMaxDegrees = 30.0
    /// Headings within this of the tip get the full turn; beyond it, toward
    /// travelling tail-first, the turn fades to nothing, so a heading
    /// straight behind the tip can never flip it from one side to the other.
    private static let followFullTurnSpan = 135.0
    /// Speeds below this, in points a second, are a hand resting on the
    /// mouse, not a move: no turn.
    private static let followDeadSpeed = 60.0
    /// How quickly the turn builds with speed. It grows with the square of
    /// speed at first, so slow, careful aiming barely turns the tip, reaches
    /// 63% of the most this many points a second past the dead zone, and
    /// eases toward the most beyond, never hitting a hard stop.
    private static let followSpeedScale = 900.0
    /// Velocity is read across this much time either side of a frame, so a
    /// single frame's wobble can't swing the tip, and the turn starts with
    /// the move instead of trailing it.
    private static let followVelocityWindow: TimeInterval = 0.05

    /// Turns the tip toward where the pointer is heading. Everything is read
    /// from the smoothed path, which has no overshoot, so the heading holds
    /// steady as a move lands and the tip eases back upright as it slows.
    private static func applyFollow(
        to frames: inout [PointerFrame],
        recordingSize: CGSize,
        hardCutFrames: Set<Int>
    ) {
        guard !frames.isEmpty else { return }
        let dt = 1 / stepRate
        let window = max(1, Int((followVelocityWindow * stepRate).rounded()))
        let width = max(Double(recordingSize.width), 1)
        let height = max(Double(recordingSize.height), 1)

        // Runs of frames between hard cuts; velocity never reads across one,
        // where the pointer jumps instead of moving.
        let cuts = hardCutFrames.filter { $0 > 0 && $0 < frames.count }.sorted()
        let runStarts = [0] + cuts
        let runEnds = cuts.map { $0 - 1 } + [frames.count - 1]

        var spring = DampedSpring(position: 0)
        for run in runStarts.indices {
            let start = runStarts[run]
            let end = runEnds[run]
            guard start <= end else { continue }
            for index in start...end {
                let lower = max(start, index - window)
                let upper = min(end, index + window)
                var target = 0.0
                if upper > lower {
                    let a = frames[lower].location
                    let b = frames[upper].location
                    let span = Double(upper - lower) * dt
                    let vx = Double(b.x - a.x) * width / span
                    let vy = Double(b.y - a.y) * height / span
                    if vx.isFinite, vy.isFinite {
                        target = followTarget(vx: vx, vy: vy)
                    }
                }
                // Footage from another moment starts with its own turn
                // rather than swinging over from the last clip's.
                if index == start, run > 0 {
                    spring.snap(to: target)
                } else {
                    spring.step(toward: target, using: PointerSpring.follow, dt: dt)
                }
                frames[index].tiltDegrees = spring.position
            }
        }
    }

    /// The turn, in degrees clockwise, for a velocity in points a second.
    private static func followTarget(vx: Double, vy: Double) -> Double {
        let speed = (vx * vx + vy * vy).squareRoot()
        let moving = max(0, speed - followDeadSpeed)
        guard moving > 0 else { return 0 }
        let ratio = moving / followSpeedScale
        let strength = 1 - exp(-ratio * ratio)

        let heading = atan2(vy, vx) * 180 / .pi
        var offset = (heading - followRestHeading).truncatingRemainder(dividingBy: 360)
        if offset > 180 { offset -= 360 }
        if offset <= -180 { offset += 360 }

        let magnitude = abs(offset)
        let turn: Double
        if magnitude <= followFullTurnSpan {
            turn = min(magnitude, followMaxDegrees)
        } else {
            let behind = (180 - magnitude) / (180 - followFullTurnSpan)
            turn = followMaxDegrees * behind
        }
        return (offset < 0 ? -turn : turn) * strength
    }

    /// Maps retained source events onto edited time before spring integration.
    /// Removed clicks can no longer attract the cursor through look-ahead, and
    /// a seed at every clip boundary lets the spring bridge cuts smoothly.
    private static func timelineSamples(
        from sourceSamples: [PointerStreamEvent],
        clipTimeline: RecordingClipTimeline?
    ) -> [PointerStreamEvent] {
        guard let clipTimeline else { return sourceSamples }
        guard !sourceSamples.isEmpty, !clipTimeline.segments.isEmpty else { return [] }

        var ranked: [EditedPointerEvent] = []
        ranked.reserveCapacity(sourceSamples.count + clipTimeline.segments.count)
        for (index, sample) in sourceSamples.enumerated() {
            guard let editorTime = editorTime(
                forSourceEventTime: sample.time,
                in: clipTimeline
            ) else {
                continue
            }
            var mapped = sample
            mapped.time = editorTime
            ranked.append(EditedPointerEvent(
                event: mapped,
                boundarySeed: false,
                order: index
            ))
        }

        var editorStart: TimeInterval = 0
        for (index, segment) in clipTimeline.segments.enumerated() {
            if var seed = sourceSample(at: segment.sourceStart, samples: sourceSamples) {
                seed.time = editorStart
                seed.kind = .travel
                seed.button = nil
                ranked.append(EditedPointerEvent(
                    event: seed,
                    boundarySeed: true,
                    order: index
                ))
            }
            editorStart += segment.editorDuration
        }

        ranked.sort { lhs, rhs in
            if lhs.event.time != rhs.event.time { return lhs.event.time < rhs.event.time }
            if lhs.boundarySeed != rhs.boundarySeed { return lhs.boundarySeed }
            return lhs.order < rhs.order
        }
        return ranked.map(\.event)
    }

    /// Events use half-open source ranges so an event at an outgoing clip's
    /// exact end cannot leak onto the first frame of the next clip. The public
    /// clip lookup is inclusive because it also serves playhead placement,
    /// which is a different boundary contract.
    private static func editorTime(
        forSourceEventTime sourceTime: TimeInterval,
        in clipTimeline: RecordingClipTimeline
    ) -> TimeInterval? {
        var editorStart: TimeInterval = 0
        for segment in clipTimeline.segments {
            if sourceTime >= segment.sourceStart,
               sourceTime < segment.sourceEnd {
                return editorStart
                    + (sourceTime - segment.sourceStart) / max(segment.speed, 1)
            }
            editorStart += segment.editorDuration
        }
        return nil
    }

    private static func sourceSample(
        at time: TimeInterval,
        samples: [PointerStreamEvent]
    ) -> PointerStreamEvent? {
        guard let first = samples.first else { return nil }
        var low = 0
        var high = samples.count
        while low < high {
            let middle = (low + high) / 2
            if samples[middle].time <= time {
                low = middle + 1
            } else {
                high = middle
            }
        }
        return low > 0 ? samples[low - 1] : first
    }

    private static func pressIntervals(
        from samples: [PointerStreamEvent],
        duration: TimeInterval
    ) -> [PressInterval] {
        let presses = samples.filter { $0.kind == .press || $0.kind == .release }
        var result: [PressInterval] = []
        var unmatchedPresses: [Int: [PointerStreamEvent]] = [:]

        for sample in presses {
            let button = sample.button ?? 0
            if sample.kind == .press {
                unmatchedPresses[button, default: []].append(sample)
            } else if var pending = unmatchedPresses[button], !pending.isEmpty {
                let press = pending.removeFirst()
                unmatchedPresses[button] = pending
                result.append(PressInterval(
                    start: max(0, press.time - pressAnticipation),
                    end: min(max(sample.time, press.time), duration)
                ))
            }
        }

        for pending in unmatchedPresses.values {
            for press in pending {
                result.append(PressInterval(
                    start: max(0, press.time - pressAnticipation),
                    end: min(press.time + orphanPressHold, duration)
                ))
            }
        }
        let sorted = result.sorted {
            if $0.start == $1.start { return $0.end < $1.end }
            return $0.start < $1.start
        }
        var merged: [PressInterval] = []
        for interval in sorted {
            if let lastIndex = merged.indices.last,
               interval.start <= merged[lastIndex].end {
                merged[lastIndex].end = max(merged[lastIndex].end, interval.end)
            } else {
                merged.append(interval)
            }
        }
        return merged
    }
}

// MARK: - Pointer artwork metrics

extension PointerArtwork {
    var normalizedAnchor: CGPoint {
        let width = max(referenceSize.width, 1)
        let height = max(referenceSize.height, 1)
        return CGPoint(
            x: min(max(anchorPoint.x / width, 0), 1),
            y: min(max(anchorPoint.y / height, 0), 1)
        )
    }

    var aspectRatio: CGFloat {
        guard referenceSize.width > 0, referenceSize.height > 0 else {
            return 1
        }
        return CGFloat(referenceSize.width / referenceSize.height)
    }

    /// Preserve relative system-cursor sizes without allowing drag artwork or
    /// malformed metadata to dominate the composition.
    var intrinsicScale: CGFloat {
        guard referenceSize.height > 0 else { return 1 }
        return min(max(CGFloat(referenceSize.height / 16), 0.75), 2.5)
    }
}

/// Shared sizing for pointer artwork embedded in the recording sidecar.
nonisolated enum PointerArtworkMetrics {
    static let heightRatio: CGFloat = 0.032
}

// MARK: - Motion helpers

nonisolated private struct PressInterval {
    var start: TimeInterval
    var end: TimeInterval

    func contains(_ time: TimeInterval) -> Bool {
        time >= start && time <= end
    }
}

nonisolated private struct EditedPointerEvent {
    var event: PointerStreamEvent
    var boundarySeed: Bool
    var order: Int
}

nonisolated private enum PointerSpring {
    static let glide = SpringConstant(tension: 470, friction: 70, inertia: 3, clampsOvershoot: true)
    static let intercept = SpringConstant(tension: 538, friction: 40, inertia: 1, clampsOvershoot: true)
    static let track = SpringConstant(tension: 1_000, friction: 40, inertia: 1, clampsOvershoot: true)
    static let settle = SpringConstant(tension: 300, friction: 30, inertia: 0.3)
    static let lean = SpringConstant(tension: 60, friction: 14, inertia: 1)
    /// Critically damped and quick: the tip turns with the move, is back
    /// upright about 150 ms after it lands, and never wobbles past.
    static let follow = SpringConstant(tension: 400, friction: 40, inertia: 1)
}
