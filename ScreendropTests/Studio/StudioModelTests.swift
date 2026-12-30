import AVFoundation
import Foundation
import Testing
@testable import Screendrop

/// Studio's model on a made-up recording, with no window: the edits a person makes, undone and
/// redone, saved and opened again.
@Suite(.serialized) struct StudioModelTests {
    @Test func openingAProject() async throws {
        try await Fixture.studio { model, _ in
            #expect(abs(model.duration - 6) < 0.05 && model.hasRecordedAudio && !model.hasCameraVideo)
            #expect(model.videoSize == CGSize(width: 320, height: 200) && abs(model.frameDuration - 1.0 / 30) < 0.001)
            #expect(model.recordedPressTimes.count == 1)
            #expect(!model.hasUnsavedChanges && !model.canUndo)
        }
    }

    /// Splits, deletes, cuts, moves, detaches, trims and marks; then all of it undone and redone.
    @Test func everyEditUndoesAndRedoes() async throws {
        try await Fixture.studio { model, _ in
            var states = [model.editDocument]
            @MainActor func step(_ name: String, _ expected: String? = nil, _ edit: () -> Void) {
                model.performAgentEdit(edit)
                #expect(model.editDocument != states.last, "\(name) did nothing")
                if let expected { #expect(model.clipTimeline.summary == expected, "\(name)") }
                #expect(abs(model.duration - model.clipTimeline.duration) < 1e-9)
                states.append(model.editDocument)
            }
            step("split", "0-2 2-6") { model.blade(at: 2) }
            step("cut", "0-2 2-3 4-6") { model.cutSourceRanges([3...4], actionName: "Cut") }
            step("speed", "0-2 2-3 4-6@2") { model.setClipSpeed(2, forClipID: model.clipTimeline.segments[2].id) }
            step("move", "4-6@2 0-2 2-3") { model.moveClip(id: model.clipTimeline.segments[2].id, to: 0) }
            step("delete", "4-6@2 0-2") {
                model.selectClip(id: model.clipTimeline.segments[2].id)
                model.deleteSelectedClip()
            }
            step("detach audio", "4-6@2 0-2") { model.detachAudio(fromClipID: model.clipTimeline.segments[1].id) }
            #expect(model.audioClips.count == 1 && model.audioClips[0].isLinked && model.clipTimeline.segments[1].isMuted)
            step("marker") {
                model.seek(to: 1.5)
                model.toggleMarker()
            }
            #expect(model.markers.count == 1 && abs(model.markers[0].sourceTime - 0.5) < 0.05)
            step("trim to the playhead") {
                model.clearTimelineSelection()
                model.seek(to: 2)
                model.trimToPlayhead(.end)
            }
            #expect(abs(model.audioClips[0].duration - 1) < 0.05, "linked sound is trimmed with its picture")
            step("restore") { model.restoreSeam(model.cutSeams[0]) }

            for state in states.dropLast().reversed() {
                model.undo()
                #expect(model.editDocument == state)
            }
            #expect(!model.canUndo)
            for state in states.dropFirst() {
                model.redo()
                #expect(model.editDocument == state)
            }
            #expect(!model.canRedo)
        }
    }

    @Test func whatPlaysIsTheCut() async throws {
        try await Fixture.studio { model, _ in
            model.performAgentEdit { model.cutSourceRanges([1...3], actionName: "Cut") }
            let item = try #require(model.screenPlayer.currentItem)
            let length = try await item.asset.load(.duration).seconds
            #expect(abs(length - 4) < 0.05)
        }
    }

    @Test func savingAndOpeningAgain() async throws {
        try await Fixture.studio { model, session in
            model.performAgentEdit { model.blade(at: 2) }
            model.flushDraft()
            #expect(model.hasUnsavedChanges && session.hasUnsavedDraft)
            #expect(session.loadEditDocument()?.clips?.count != 2, "only a save changes the saved project")
            #expect(model.saveProject())
            #expect(!model.hasUnsavedChanges && !session.hasUnsavedDraft)

            // Closed with an edit that was never saved.
            model.performAgentEdit { model.cutSourceRanges([4...5], actionName: "Cut") }
            model.flushDraft()
            let edited = model.clipTimeline.summary
            let reopened = RecordingStudioModel(url: session.directoryURL)
            reopened.isAgentSession = true
            await reopened.load()
            defer { reopened.teardown() }
            #expect(reopened.clipTimeline.summary == edited && reopened.hasUnsavedChanges)
            await reopened.discardChanges()
            #expect(reopened.clipTimeline.summary == "0-2 2-6")
        }
    }

    @Test func editsThatEndWhereTheyBeganLeaveNoDraft() async throws {
        try await Fixture.studio { model, session in
            model.performAgentEdit { model.blade(at: 2) }
            model.flushDraft()
            model.undo()
            model.flushDraft()
            #expect(!session.hasUnsavedDraft && !model.hasUnsavedChanges)
        }
    }

    @Test func cuttingWords() async throws {
        try await Fixture.studio(words: Fixture.words("um hello there uh friend of mine")) { model, _ in
            #expect(model.removableFillerWordCount == 2)
            model.performAgentEdit { model.removeFillerWords() }
            #expect(model.removableFillerWordCount == 0 && !model.transcriptWordSurvives(0) && model.transcriptWordSurvives(1))
            let length = model.duration
            model.performAgentEdit { model.cutTranscriptWords(in: 4...4) }
            #expect(model.duration < length && !model.transcriptWordSurvives(4))
            model.performAgentEdit { model.restoreTranscriptWords(in: 4...4) }
            #expect(abs(model.duration - length) < 0.001 && model.transcriptWordSurvives(4))
        }
    }

    @Test func correctingWords() async throws {
        try await Fixture.studio(words: Fixture.words("I love Cloud flare and cloud flare")) { model, _ in
            model.performAgentEdit { _ = model.replaceInTranscript("cloud flare", with: "Cloudflare") }
            #expect(model.transcriptWords.map(\.displayText) == ["I", "love", "Cloudflare", "and", "Cloudflare"])
            #expect(abs(model.transcriptWords[2].end - 2.3) < 1e-9, "the new word spans the old ones")
            model.undo()
            #expect(model.transcriptWords.count == 7)
        }
    }

    @Test func itemsStayOnTheirFootage() async throws {
        try await Fixture.studio { model, _ in
            model.performAgentEdit { model.addText(fromEditorTime: 4, toEditorTime: 5) }
            let text = try #require(model.textOverlays.first)
            #expect(abs(text.start - 4) < 0.01)
            model.performAgentEdit { model.cutSourceRanges([1...3], actionName: "Cut") }
            #expect(model.textOverlays.first == text)
            #expect(model.texts(atEditorTime: 2.5).count == 1 && model.texts(atEditorTime: 4.5).isEmpty)
        }
    }

    @Test func importedSoundIsCopiedIntoTheProject() async throws {
        try await Fixture.folder { folder in
            let sound = folder.appending(path: "Song.wav")
            let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 96_000)!
            buffer.frameLength = 96_000
            try AVAudioFile(forWriting: sound, settings: format.settings).write(from: buffer)

            try await Fixture.studio { model, session in
                #expect(await model.importMediaFile(sound, atEditorTime: 1))
                model.closeOpenUndoGroups()
                let clip = try #require(model.audioClips.first)
                #expect(clip.start == 1 && abs(clip.duration - 2) < 0.05 && !clip.isLinked)
                try FileManager.default.removeItem(at: sound)
                let copy = try #require(model.mediaDirectoryURL).appending(path: clip.fileName)
                #expect(copy.path.hasPrefix(session.directoryURL.path) && FileManager.default.fileExists(atPath: copy.path))
            }
        }
    }
}
