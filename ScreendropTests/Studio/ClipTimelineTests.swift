import Foundation
import Testing
@testable import Screendrop

/// The map from the recording to the edited video. Everything in Studio stands on it.
struct ClipTimelineTests {
    private func close(_ a: Double?, _ b: Double, _ within: Double = 1e-6) -> Bool { a.map { abs($0 - b) <= within } ?? false }

    // MARK: Clocks

    @Test func timesMapThroughCutsAndSpeed() {
        let cut = RecordingClipTimeline("0-2 4-8@2 9-10")
        #expect(cut.duration == 5)
        #expect(cut.sourceTime(at: 1) == 1)
        #expect(cut.sourceTime(at: 3) == 6)
        #expect(cut.sourceTime(at: 4.5) == 9.5)
        #expect(cut.editorTime(forSourceTime: 6) == 3)
        #expect(cut.editorTime(forSourceTime: 3) == nil, "cut footage plays nowhere")
        #expect(cut.sourceTime(at: -4) == 0 && cut.sourceTime(at: 99) == 10, "times outside are held to the ends")
        #expect(cut.editPoints == [0, 2, 4, 5])
    }

    @Test func aSeamBelongsToBothClips() {
        let cut = RecordingClipTimeline("0-2 4-6")
        #expect(cut.editorTime(forSourceTime: 2) == 2 && cut.editorTime(forSourceTime: 4) == 2)
        #expect(cut.sourceTime(at: 2) == 4, "the later clip is what plays there")
    }

    @Test(arguments: [0, -3, .nan, .infinity]) func anImpossibleSpeedPlaysNormally(speed: Double) {
        let clip = RecordingClipSegment(sourceStart: 0, sourceEnd: 4, speed: speed)
        #expect(clip.rate == 1 && clip.editorDuration == 4)
    }

    @Test func emptyAndBrokenLengths() {
        #expect(RecordingClipTimeline.full(sourceDuration: .nan).segments.isEmpty)
        #expect(RecordingClipTimeline.full(sourceDuration: 0).location(at: 0) == nil)
        #expect(RecordingClipTimeline.legacyTrim(start: 2, end: 5, sourceDuration: 10).summary == "2-5")
        #expect(RecordingClipTimeline.legacyTrim(start: 5, end: 5.01, sourceDuration: 10).summary == "0-10")
        #expect(RecordingClipTimeline.legacyTrim(start: -1, end: 50, sourceDuration: 10).summary == "0-10")
    }

    // MARK: Edits

    @Test func splittingKeepsTheClipAndItsSound() throws {
        var clip = RecordingClipSegment(sourceStart: 0, sourceEnd: 8, speed: 2)
        clip.volume = 0.5
        clip.isMuted = true
        let split = try #require(RecordingClipTimeline(segments: [clip]).split(at: 1))
        #expect(split.timeline.summary == "0-2@2 2-8@2")
        #expect(split.timeline.segments[0].id == clip.id && split.timeline.segments[1].id == split.selectedID)
        #expect(split.timeline.segments.allSatisfy { $0.volume == 0.5 && $0.isMuted })
        #expect(RecordingClipTimeline("0-8").split(at: 0.05) == nil, "too close to the start")
        #expect(RecordingClipTimeline("0-8").split(at: 7.95) == nil, "too close to the end")
    }

    @Test func theLastClipCannotBeDeleted() throws {
        let cut = RecordingClipTimeline("0-2 3-4")
        let one = try #require(cut.deleting(segmentID: cut.segments[0].id))
        #expect(one.summary == "3-4")
        #expect(one.deleting(segmentID: one.segments[0].id) == nil)
        #expect(cut.deleting(segmentID: UUID()) == nil)
    }

    @Test func removingRangesOfTheRecording() {
        #expect(RecordingClipTimeline("0-10").removingSourceRanges([2...3, 2.5...4, 8...20])?.summary == "0-2 4-8")
        #expect(RecordingClipTimeline("0-4@2 6-10").removingSourceRanges([3...7])?.summary == "0-3@2 7-10")
        #expect(RecordingClipTimeline("0-10").removingSourceRanges([0...10]) == nil, "something has to be left")
        #expect(RecordingClipTimeline("0-10").removingSourceRanges([2...2.05, 2.1...3])?.summary == "0-2 3-10",
                "a sliver too short to be a clip goes with the cut")
        let cut = RecordingClipTimeline("0-2 4-6")
        #expect(cut.removingSourceRanges([2.5...3.5]) == cut, "cutting what is already gone changes nothing")
    }

    @Test func removingAStretchOfTheEdit() {
        #expect(RecordingClipTimeline("0-4@2 6-10").removingEditorRange(1...3)?.summary == "0-2@2 7-10")
        #expect(RecordingClipTimeline("0-10").removingEditorRange(4...5)?.summary == "0-4 5-10")
        #expect(RecordingClipTimeline("0-10").removingEditorRange(0...10) == nil)
        #expect(RecordingClipTimeline("0-4@2 6-10").sourceRanges(inEditorRange: 1...3) == [2...4, 6...7])
    }

    @Test func restoringUndoesACut() throws {
        let whole = RecordingClipTimeline("0-10")
        let cut = try #require(whole.removingSourceRanges([3...5]))
        #expect(cut.restoringSourceRange(3...5) == whole, "the two halves become one clip again")
        #expect(cut.restoringSourceRange(4...5).summary == "0-3 4-10")
        #expect(RecordingClipTimeline("0-2 8-10").restoringSourceRange(4...5).summary == "0-2 4-5 8-10")
        #expect(RecordingClipTimeline("0-3@2 5-10").restoringSourceRange(3...5).summary == "0-5@2 5-10",
                "clips of different speeds stay apart")
    }

    @Test func movingAClipMakesAHardCut() throws {
        let cut = RecordingClipTimeline("0-2 2-5 5-6")
        #expect(cut.hardCuts.isEmpty)
        let moved = try #require(cut.moving(segmentID: cut.segments[2].id, to: 0))
        #expect(moved.summary == "5-6 0-2 2-5" && moved.hardCuts == [1])
        #expect(cut.moving(segmentID: cut.segments[0].id, to: 0) == nil)
        #expect(moved.editorSpan(overlapping: 4, sourceEnd: 6) == 0..<1 || moved.editorSpan(overlapping: 4, sourceEnd: 6) == 5..<6)
        #expect(moved.editorSpan(overlapping: 1, sourceEnd: 5.5) == 2..<6, "the longest run that touches stands for it")
    }

    @Test func seamsSayWhatWasCutAndWhere() {
        let seams = RecordingClipTimeline("1-3 5-8@3").cutSeams(sourceDuration: 10)
        #expect(seams.map(\.source) == [0...1, 3...5, 8...10])
        #expect(seams.map(\.editorTime) == [0, 2, 3])
        #expect(RecordingClipTimeline("0-3 3.05-10").cutSeams(sourceDuration: 10).isEmpty, "slivers aren't cuts")
    }

    @Test func normalizingRepairsAnything() {
        let id = UUID()
        let broken = RecordingClipTimeline(segments: [
            RecordingClipSegment(id: id, sourceStart: -5, sourceEnd: 3, speed: 100),
            RecordingClipSegment(id: id, sourceStart: 2, sourceEnd: 6, speed: .nan),
            RecordingClipSegment(sourceStart: 7, sourceEnd: 7.01),
            RecordingClipSegment(sourceStart: 9, sourceEnd: 50),
        ])
        let fixed = broken.normalized(to: 10)
        #expect(fixed.summary == "0-3@8 3-6 9-10")
        #expect(Set(fixed.segments.map(\.id)).count == 3)
        #expect(RecordingClipTimeline(segments: []).normalized(to: 10).summary == "0-10")
        #expect(fixed.normalized(to: 10) == fixed)
    }

    // MARK: Saved files

    @Test func clipsFromOlderVersionsOpen() throws {
        let old = Data(#"[{"start":1,"end":4},{"sourceStart":5,"sourceEnd":6,"speed":2}]"#.utf8)
        let clips = try JSONDecoder().decode([RecordingClipSegment].self, from: old)
        #expect(RecordingClipTimeline(segments: clips).summary == "1-4 5-6@2")
        #expect(clips.allSatisfy { $0.volume == 1 && !$0.isMuted })
    }

    @Test func soundIsWrittenOnlyWhenChanged() throws {
        var clip = RecordingClipSegment(sourceStart: 0, sourceEnd: 1)
        #expect(try JSONValue(encoding: clip).objectValue?.keys.sorted() == ["id", "sourceEnd", "sourceStart", "speed"])
        clip.volume = 1.5
        clip.isMuted = true
        #expect(try JSONValue(encoding: clip).decode(as: RecordingClipSegment.self) == clip)
    }

    @Test(arguments: [(1.0, "1×"), (1.5, "1.5×"), (2.004, "2×"), (0.25, "0.25×")])
    func speedTitles(speed: Double, title: String) { #expect(RecordingClipSegment.speedTitle(speed) == title) }

    // MARK: At random

    /// Hundreds of edits on one cut. Whatever is done to it, no moment plays twice, no clip is a
    /// sliver, both clocks agree, and the prepared lookup answers like the plain one.
    @Test(arguments: 1...12) func randomEdits(seed: UInt64) {
        var random = Seeded(state: seed)
        let length = 60.0
        var cut = RecordingClipTimeline.full(sourceDuration: length)
        for step in 0..<150 {
            let from = Double.random(in: 0...length, using: &random)
            let to = min(length, from + .random(in: 0.05...6, using: &random))
            let clip = cut.segments.randomElement(using: &random)!
            let next: RecordingClipTimeline? = switch Int.random(in: 0..<7, using: &random) {
            case 0, 1: cut.split(at: .random(in: 0...cut.duration, using: &random))?.timeline
            case 2: from < to ? cut.removingSourceRanges([from...to]) : nil
            case 3: from < to ? cut.restoringSourceRange(from...to) : nil
            case 4: cut.moving(segmentID: clip.id, to: .random(in: 0..<cut.segments.count, using: &random))
            case 5: cut.deleting(segmentID: clip.id)
            default: cut.replacing({ var c = clip; c.speed = .random(in: 1...8, using: &random); return c }())
            }
            guard let next else { continue }
            cut = next.normalized(to: length)

            let order = cut.segments.sorted { $0.sourceStart < $1.sourceStart }
            require(zip(order, order.dropFirst()).allSatisfy { $0.sourceEnd <= $1.sourceStart }, "a moment plays twice (step \(step)): \(cut.summary)")
            require(cut.segments.allSatisfy { $0.duration >= RecordingClipSegment.minimumDuration }, "a sliver was left (step \(step)): \(cut.summary)")
            require(Set(cut.segments.map(\.id)).count == cut.segments.count, "two clips share an id (step \(step))")

            let lookup = RecordingClipLookup(cut)
            require(abs(lookup.duration - cut.duration) < 1e-9, "the lookup has another length")
            for _ in 0..<20 {
                let time = Double.random(in: 0...cut.duration, using: &random), source = cut.sourceTime(at: time)
                require(close(lookup.sourceTime(at: time), source), "the lookup's source time differs at \(time) (step \(step))")
                require(close(cut.editorTime(forSourceTime: source), time, 1e-4)
                        || cut.editPoints.contains { abs($0 - time) < 1e-4 }, "\(time) doesn't come back from \(source): \(cut.summary)")
                let any = Double.random(in: 0...length, using: &random)
                let plain = cut.editorTime(forSourceTime: any), quick = lookup.editorTime(forSourceTime: any)
                require(plain == nil ? quick == nil : close(quick, plain!), "the lookup's edited time differs at \(any) (step \(step))")
            }
        }
    }

    /// What is taken out and what is left add up to what there was.
    @Test func cutsAddUp() {
        var random = Seeded(state: 77)
        for _ in 0..<500 {
            let ranges = (0..<4).map { _ in
                let start = Double.random(in: 0...50, using: &random)
                return start...(start + .random(in: 0.5...8, using: &random))
            }
            guard let cut = RecordingClipTimeline("0-60").removingSourceRanges(ranges) else { continue }
            let removed = RecordingClipTimeline.mergedRanges(ranges).reduce(0) { $0 + $1.upperBound - $1.lowerBound }
            // Slivers between two cuts go too, each shorter than a clip may be.
            require(cut.duration <= 60 - removed + 1e-6 && cut.duration > 60 - removed - 5 * RecordingClipSegment.minimumDuration,
                    "\(ranges) left \(cut.duration)")
        }
    }
}
