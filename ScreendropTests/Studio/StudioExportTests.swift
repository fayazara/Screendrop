import AVFoundation
import Foundation
import Testing
@testable import Screendrop

/// The rendered file, read back: the right moments, for the right time, with sound where there
/// should be sound.
@Suite(.serialized) struct StudioExportTests {
    private func export(_ session: RecordingSession, _ body: @MainActor (Movie, URL) async throws -> Void) async throws {
        var configuration = try await RecordingSessionRenderer.makeConfiguration(for: session)
        configuration.exportSettings.frameRate = .fps30
        configuration.exportSettings.motionBlurEnabled = false
        configuration.exportSettings.codec = .h264
        let url = try await RecordingStudioExporter().export(configuration) { _ in }
        defer { try? FileManager.default.removeItem(at: url) }
        try await body(try await Movie.read(url), url)
    }

    private func write(_ clips: RecordingClipTimeline, to session: RecordingSession) throws {
        try session.writeEditDocument(RecordingEditDocument(
            style: Fixture.plainStyle, zoomEnabled: false, zoomCues: [], clipTimeline: clips
        ))
    }

    @Test func cutsReorderingAndSpeedAreInTheFile() async throws {
        let session = try await Fixture.recording()
        defer { RecordingSessionStore.deleteSession(session) }
        // Second 4 first, then 0, then 2 and 3 at double speed.
        try write(RecordingClipTimeline("4-5 0-1 2-4@2"), to: session)
        try await export(session) { movie, _ in
            requireClose(movie.videoEnd, 3, 0.02, "the length of the cut")
            requireClose(movie.audioEnd, 3, 0.25, "the sound's end")
            withKnownIssue("the sound of a sped-up clip runs up to 130 ms past the picture", isIntermittent: true) {
                #expect(abs(movie.audioEnd - 3) < 0.015, "the sound ends at \(movie.audioEnd)")
            }
            #expect(movie.beepStart.map { $0 < 0.1 } == true)
            #expect(abs(movie.frames.count - 90) <= 1)
            for (time, second) in [(0.5, 4), (1.5, 0), (2.25, 2), (2.75, 3)] {
                let gray = movie.gray(at: time) ?? 0
                #expect(abs(gray - Int(Fixture.gray(second: second))) < 10, "at \(time) s the picture should be from second \(second), got \(gray)")
            }
        }
    }

    @Test func aMutedClipIsSilent() async throws {
        let session = try await Fixture.recording()
        defer { RecordingSessionStore.deleteSession(session) }
        var clips = RecordingClipTimeline("0-2 2-4")
        clips.segments[0].isMuted = true
        try write(clips, to: session)
        try await export(session) { movie, _ in
            requireClose(movie.beepStart ?? -1, 2, 0.06, "the sound should start with the second clip")
            requireClose(movie.audioEnd, 4, 0.015, "the sound should end with the picture")
        }
    }

    @Test func aRecordingWithoutSound() async throws {
        let session = try await Fixture.recording(seconds: 2, hasSound: false)
        defer { RecordingSessionStore.deleteSession(session) }
        try await export(session) { movie, url in
            requireClose(movie.duration, 2, 0.05, "the length")
            let sound = try await AVURLAsset(url: url).loadTracks(withMediaType: .audio)
            #expect(sound.isEmpty)
        }
    }

    @Test func aStillShowsTheFrameUnderThePlayhead() async throws {
        try await Fixture.studio { model, _ in
            model.performAgentEdit { model.cutSourceRanges([0...3], actionName: "Cut") }
            let still = try await model.previewStill(at: 0.5)
            let pixel = AnnotationEngineTests.bitmap(1, 1)
            pixel.draw(still, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            #expect(abs(Int(AnnotationEngineTests.pixels(pixel)[0]) - Int(Fixture.gray(second: 3))) < 12)
        }
    }
}
