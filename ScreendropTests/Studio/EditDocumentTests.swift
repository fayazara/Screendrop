import CoreGraphics
import Foundation
import Testing
@testable import Screendrop

/// Project files. People keep them for years, so an old one must always open.
struct EditDocumentTests {
    private func document(_ change: (inout [String: JSONValue]) -> Void = { _ in }) throws -> RecordingEditDocument {
        let full = try JSONValue(encoding: RecordingEditDocument(style: Fixture.plainStyle, zoomEnabled: true, zoomCues: []))
        var fields = full.objectValue ?? [:]
        change(&fields)
        return try JSONValue.object(fields).decode(as: RecordingEditDocument.self)
    }

    @Test func aFileWithOnlyAStyleOpens() throws {
        let old = try document { fields in fields = ["style": fields["style"]!] }
        #expect(old.formatVersion == 1 && old.zoomEnabled && old.zoomCues.isEmpty && old.clips == nil)
        #expect(old.exportAspectPreset == .original && old.exportAspectContentMode == .fill && old.audioExportFormatValue == .m4a)
        #expect(old.normalizedVideoCropRect == CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    @Test func valuesFromANewerVersionFallBack() throws {
        let newer = try document {
            $0["exportAspect"] = "hologram"
            $0["audioExportFormat"] = "telepathy"
            $0["somethingNew"] = [1, 2, 3]
        }
        #expect(newer.exportAspectPreset == .original && newer.audioExportFormatValue == .m4a)
    }

    @Test func aCropFromTheFirstVersionIsKept() throws {
        let rect: JSONValue = [[0.1, 0.2], [0.5, 0.5]]
        let old = try document { $0["videoCropRect"] = nil; $0["canvasCropRect"] = rect }
        let crop = old.normalizedVideoCropRect
        #expect(abs(crop.minX - 0.1) < 1e-9 && abs(crop.minY - 0.2) < 1e-9 && abs(crop.width - 0.5) < 1e-9 && abs(crop.height - 0.5) < 1e-9)
    }

    @Test func aCropWithNothingInItShowsEverything() throws {
        let broken = try document { $0["videoCropRect"] = [[2, 2], [1, 1]] }
        #expect(broken.normalizedVideoCropRect == CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    @Test func everythingSurvivesASave() throws {
        var music = RecordingAudioClip(fileName: "a.m4a", displayName: "Song", start: 1, fileDuration: 9)
        music.isLinked = true
        var clips = RecordingClipTimeline("0-2 3-6@2")
        clips.segments[0].isMuted = true
        let full = RecordingEditDocument(
            style: RecordingStudioStyle(), zoomEnabled: true, zoomCues: [ZoomCue(start: 1, end: 3, zoom: 2)],
            audioClips: [music], clipTimeline: clips, exportSettings: VideoCompressionSettings(),
            showsSubtitles: false, subtitleCues: [.init(start: 0, end: 1, text: "Hi")], subtitleWords: Fixture.words("Hi there"),
            exportAspect: .original, videoCropRect: CGRect(x: 0, y: 0, width: 0.5, height: 1), markers: [RecordingMarker(sourceTime: 2)],
            audioVolume: 0.4
        )
        let data = try CaptureManifest.encoder.encode(full)
        #expect(try CaptureManifest.decoder.decode(RecordingEditDocument.self, from: data) == full)
    }

    @Test func oneClipIsAlsoWrittenAsATrimForOlderVersions() {
        let trimmed = RecordingEditDocument(style: Fixture.plainStyle, zoomEnabled: true, zoomCues: [], clipTimeline: .init("2-5"))
        #expect(trimmed.trimStart == 2 && trimmed.trimEnd == 5)
    }

    @Test func inputTimelinesFromAnyVersionOpen() throws {
        let input = try JSONDecoder().decode(PointerCaptureFile.self, from: Data(#"""
        {"travel":[{"time":1,"x":0.5,"y":0.5}],"keyPresses":[{"time":1,"kind":"space"},{"time":2,"kind":"someday"}]}
        """#.utf8))
        #expect(input.travel.first?.kind == .move && input.presses.isEmpty)
        #expect(input.keyPresses.map(\.kind) == [.space, .key], "a kind added later is an ordinary key")
        let damaged = try JSONDecoder().decode(PointerCaptureFile.self, from: Data(#"{"travel":[],"keyPresses":[{"when":1}]}"#.utf8))
        #expect(damaged.keyPresses.isEmpty, "one unreadable press must not cost the timeline")
    }
}
