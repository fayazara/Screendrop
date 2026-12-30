import Foundation
import Testing
@testable import Screendrop

/// How added sound answers a change to the video above it.
struct AudioConformTests {
    private func clip(_ start: Double, _ length: Double, linked: Bool = false, lane: Int = 0, file: Double? = nil) -> RecordingAudioClip {
        var clip = RecordingAudioClip(fileName: "a.m4a", displayName: "a", start: start, fileDuration: file ?? length)
        clip.trimEnd = length
        clip.isLinked = linked
        clip.lane = lane
        return clip
    }

    private func cut(_ clips: [RecordingAudioClip], _ old: RecordingClipTimeline, _ change: (RecordingClipTimeline) -> RecordingClipTimeline?) throws -> [RecordingAudioClip] {
        StudioAudioConform.conform(clips, from: old, to: try #require(change(old)))
    }

    @Test func linkedSoundIsCutWithTheVideo() throws {
        let result = try cut([clip(1, 6, linked: true)], .init("0-10")) { $0.removingSourceRanges([3...5]) }
        #expect(result.map(\.start) == [1, 3])
        #expect(result.map(\.trimStart) == [0, 4] && result.map(\.trimEnd) == [2, 6])
        #expect(result.allSatisfy { $0.isLinked } && result[0].id != result[1].id)
    }

    @Test func musicStaysWholeAndKeepsItsMoment() throws {
        let music = clip(6, 3)
        let result = try cut([music], .init("0-10")) { $0.removingSourceRanges([3...5]) }
        #expect(result.count == 1 && result[0].start == 4 && result[0].duration == 3)
        let under = try cut([clip(4, 3)], .init("0-10")) { $0.removingSourceRanges([3...5]) }
        #expect(under[0].start == 3, "sound that started in the cut starts at the cut")
    }

    @Test func splittingTheVideoAloneLeavesSoundInOnePiece() throws {
        let result = try cut([clip(1, 6, linked: true)], .init("0-10")) { $0.split(at: 4)?.timeline }
        #expect(result.count == 1 && result[0].duration == 6)
    }

    @Test func linkedSoundFollowsTheSpeed() throws {
        let result = try cut([clip(0, 10, linked: true)], .init("0-10")) { old in
            old.replacing({ var c = old.segments[0]; c.speed = 2; return c }())
        }
        #expect(result.count == 1 && result[0].speed == 2 && result[0].duration == 5)
    }

    @Test func fadesStayAtTheClipsOwnEnds() throws {
        var sound = clip(0, 10, linked: true)
        sound.fadeIn = 1
        sound.fadeOut = 2
        let result = try cut([sound], .init("0-10")) { $0.removingSourceRanges([4...6]) }
        #expect(result.map(\.fadeIn) == [1, 0] && result.map(\.fadeOut) == [0, 2])
    }

    @Test func reorderingCarriesLinkedSoundAlong() throws {
        let old = RecordingClipTimeline("0-4 4-10")
        let result = try cut([clip(4, 2, linked: true)], old) { $0.moving(segmentID: $0.segments[1].id, to: 0) }
        #expect(result.count == 1 && result[0].start == 0)
    }

    @Test func openingATrimBringsLinkedSoundBack() throws {
        let whole = RecordingClipTimeline("0-10")
        var short = whole
        short.segments[0].sourceEnd = 6
        let trimmed = StudioAudioConform.conform([clip(0, 10, linked: true)], from: whole, to: short)
        #expect(trimmed[0].duration == 6)
        let back = StudioAudioConform.conform(trimmed, from: short, to: whole)
        #expect(back.count == 1 && abs(back[0].duration - 10) < 1e-9)
    }

    @Test func clipsOnALaneNeverOverlap() {
        let a = clip(0, 4), b = clip(2, 4), c = clip(5, 2)
        #expect(StudioAudioConform.resolvingLanes([a, b, c]).map(\.lane) == [0, 1, 0])
        #expect(StudioAudioConform.resolvingLanes([a, b], first: b.id).map(\.lane) == [1, 0])
        #expect(StudioAudioConform.resolvingLanes([clip(0, 1, lane: 3), clip(0, 1, lane: 6)]).map(\.lane) == [0, 1], "no empty lanes between")
        let many = StudioAudioConform.resolvingLanes((0..<12).map { _ in clip(0, 5) })
        #expect(many.map(\.lane).max() == StudioAudioConform.maximumLanes - 1 && many.count == 12)
    }

    @Test func splittingSound() throws {
        var sound = clip(2, 8)
        sound.speed = 2
        sound.fadeIn = 1
        sound.fadeOut = 1
        let halves = try #require(StudioAudioConform.split(sound, at: 3))
        #expect(halves.leading.trimEnd == 2 && halves.trailing.trimStart == 2 && halves.trailing.start == 3)
        #expect(halves.leading.end == 3 && halves.trailing.end == sound.end)
        #expect(halves.leading.fadeOut == 0 && halves.trailing.fadeIn == 0)
        #expect(StudioAudioConform.split(sound, at: 2.05) == nil)
    }

    @Test func snapping() {
        let points = StudioAudioConform.snapPoints(timeline: .init("0-2 4-6"), clips: [clip(1, 0.5)], excluding: nil, playhead: 3.3)
        #expect(points == [0, 2, 4, 3.3, 1, 1.5])
        #expect(StudioAudioConform.snapped(2.04, to: points, tolerance: 0.1) == 2)
        #expect(StudioAudioConform.snapped(2.5, to: points, tolerance: 0.1) == 2.5)
    }

    @Test func aDamagedClipIsHeldToItsFile() {
        var sound = clip(-3, 90, file: 10)
        sound.speed = .nan
        sound.volume = 9
        sound.lane = -2
        sound.fadeIn = -1
        let fixed = sound.sanitized()
        #expect(fixed.start == 0 && fixed.trimEnd == 10 && fixed.speed == 1 && fixed.volume == 2 && fixed.lane == 0 && fixed.fadeIn == 0)
    }

    @Test func clipsFromOlderVersionsOpen() throws {
        let old = Data(#"{"fileName":"a.m4a","start":1,"trimEnd":4}"#.utf8)
        let clip = try JSONDecoder().decode(RecordingAudioClip.self, from: old)
        #expect(clip.source == .file && clip.displayName == "a.m4a" && clip.fileDuration == 4 && clip.speed == 1 && !clip.isLinked)
        #expect(try JSONValue(encoding: clip).decode(as: RecordingAudioClip.self) == clip)
    }

    // MARK: An imported soundtrack

    @Test func aSoundtrackCoversTheCutItWasMadeFor() {
        var sync = RecordingAudioSync.flat(over: .init("0-2 4-8@2"))
        #expect(sync.coveredFileDuration == 4)
        #expect(sync.pieces(from: 0, to: 10, fileDuration: 4) == [
            .init(sourceStart: 0, sourceEnd: 2, fileStart: 0, fileEnd: 2),
            .init(sourceStart: 4, sourceEnd: 8, fileStart: 2, fileEnd: 4),
        ])
        #expect(sync.pieces(from: 0, to: 10, fileDuration: 1).map(\.sourceEnd) == [1], "a file can be shorter than the cut")
        sync.offset = 0.5
        #expect(sync.pieces(from: 0, to: 2, fileDuration: 4) == [.init(sourceStart: 0.5, sourceEnd: 2, fileStart: 0, fileEnd: 1.5)])
    }

    /// Linked sound under a video cut at random is always the sound of the picture above it.
    @Test func linkedSoundStaysUnderItsPicture() {
        var random = Seeded(state: 21)
        for round in 0..<300 {
            // The recording's own sound, detached: file time is recording time.
            var video = RecordingClipTimeline.full(sourceDuration: 40)
            var sound = [clip(0, 40, linked: true)]
            for _ in 0..<8 {
                let from = Double.random(in: 0...36, using: &random)
                let id = video.segments.randomElement(using: &random)!.id
                let next: RecordingClipTimeline? = switch Int.random(in: 0..<3, using: &random) {
                case 0: video.removingSourceRanges([from...(from + .random(in: 0.5...4, using: &random))])
                case 1: video.split(at: .random(in: 0...video.duration, using: &random))?.timeline
                default: video.moving(segmentID: id, to: .random(in: 0..<video.segments.count, using: &random))
                }
                guard let next = next?.normalized(to: 40) else { continue }
                sound = StudioAudioConform.conform(sound, from: video, to: next)
                video = next
            }
            for piece in sound where piece.duration > 0.01 {
                let middle = piece.start + piece.duration / 2
                require(abs(video.sourceTime(at: middle) - (piece.trimStart + piece.fileSpan / 2)) < 0.01
                        || video.editPoints.contains { abs($0 - middle) < 0.01 },
                        "round \(round): sound from \(piece.trimStart) plays under \(video.sourceTime(at: middle))")
            }
            require(sound.reduce(0) { $0 + $1.duration } > video.duration - 1, "round \(round): sound was lost")
        }
    }
}
