import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Screendrop

/// The tools agents edit with, called as the server calls them.
@Suite(.serialized) struct AgentToolTests {
    private func recording(words: String = "", _ body: @MainActor (String, RecordingSession) async throws -> Void) async throws {
        let session = try await Fixture.recording(words: words.isEmpty ? [] : Fixture.words(words))
        defer {
            AgentProjects.shared.releaseAgentModel(for: session.directoryURL)
            RecordingSessionStore.deleteSession(session)
        }
        try await body(AgentProjects.id(for: session), session)
    }

    /// A tool's answer, read back from the JSON text it sends.
    @discardableResult
    private func call(_ tool: String, _ arguments: [String: JSONValue]) async throws -> JSONValue {
        let content = try await AgentTools.call(tool, arguments: .object(arguments)) { _, _ in }
        let text = content.compactMap { $0["text"]?.stringValue }.joined()
        return (try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))) ?? .string(text)
    }

    private func clips(_ answer: JSONValue) -> String {
        RecordingClipTimeline(segments: (answer["clips"]?.arrayValue ?? []).map {
            RecordingClipSegment(sourceStart: $0["sourceStart"]?.doubleValue ?? -1, sourceEnd: $0["sourceEnd"]?.doubleValue ?? -1,
                                 speed: $0["speed"]?.doubleValue ?? 1)
        }).summary
    }

    @Test func everyToolIsDescribedAndAnswers() async throws {
        let names = AgentTools.definitions.compactMap { $0["name"]?.stringValue }
        #expect(Set(names).count == names.count && names.count > 15)
        for tool in AgentTools.definitions {
            let schema = tool["inputSchema"], properties = schema?["properties"]?.objectValue ?? [:]
            #expect(tool["description"]?.stringValue?.isEmpty == false)
            for key in schema?["required"]?.arrayValue ?? [] {
                #expect(properties[key.stringValue ?? ""] != nil, "\(tool["name"]!) requires \(key), which it doesn't describe")
            }
            // Known to the dispatch, whatever it makes of having no arguments.
            do { _ = try await AgentTools.call(tool["name"]!.stringValue!, arguments: [:]) { _, _ in } } catch {
                #expect(!error.localizedDescription.contains("Unknown tool"))
            }
        }
        await #expect(throws: AgentToolError.self) { try await call("make_coffee", [:]) }
    }

    @Test func recordingsAreListedAndFound() async throws {
        try await recording { id, session in
            let listed = try await call("list_recordings", ["query": .string(id)])
            #expect(listed["total"]?.intValue == 1 && listed["recordings"]?.arrayValue?.first?["id"]?.stringValue == id)
            for name in [id, id + ".screendroprec", session.directoryURL.path] {
                #expect(try AgentProjects.shared.session(for: name).directoryURL.lastPathComponent == session.directoryURL.lastPathComponent)
            }
            for wrong in ["", "nothing-like-it", "/tmp"] {
                #expect(throws: AgentToolError.self) { try AgentProjects.shared.session(for: wrong) }
            }
        }
    }

    @Test func cuttingOnEitherClock() async throws {
        try await recording { id, session in
            let first = try await call("cut", ["recording": .string(id), "clock": "source", "ranges": [["start": 1, "end": 2]]])
            #expect(clips(first) == "0-1 2-6" && first["secondsRemoved"]?.doubleValue == 1)
            let second = try await call("cut", ["recording": .string(id), "clock": "edited", "ranges": [["start": 1, "end": 2]]])
            #expect(clips(second) == "0-1 3-6")
            #expect(session.loadDraftDocument()?.clips?.count == 2, "an edit is on disk when the tool answers")
            #expect(session.loadEditDocument()?.clips == nil, "but not saved")

            let undone = try await call("undo", ["recording": .string(id), "steps": 2])
            #expect(undone["undone"]?.intValue == 2 && undone["canUndo"]?.boolValue == false, "each call is one step")
            #expect(undone["editedDuration"]?.doubleValue.map { abs($0 - 6) < 0.05 } == true)
            try await call("redo", ["recording": .string(id)])
            try await call("save_project", ["recording": .string(id)])
            #expect(session.loadEditDocument()?.clips?.count == 2)
        }
    }

    @Test func mistakesAreExplained() async throws {
        try await recording { id, _ in
            let range: JSONValue = [["start": 1, "end": 2]]
            let wrong: [(String, [String: JSONValue])] = [
                ("undo", ["recording": .string(id)]),
                ("cut", ["ranges": range, "clock": "source"]),
                ("cut", ["recording": .string(id), "ranges": range]),
                ("cut", ["recording": .string(id), "ranges": range, "clock": "lunar"]),
                ("cut", ["recording": .string(id), "ranges": [["start": 2, "end": 1]], "clock": "source"]),
                ("cut", ["recording": .string(id), "ranges": [["start": 0, "end": 6]], "clock": "source"]),
                ("edit_transcript", ["recording": .string(id), "action": "remove_filler_words"]),
                ("add_items", ["recording": .string(id), "kind": "audio", "clock": "source", "items": [[:]]]),
                ("add_items", ["recording": .string(id), "kind": "zoom", "clock": "source", "items": [["start": 3, "end": 2]]]),
                ("remove_items", ["recording": .string(id), "kind": "zoom", "ids": ["nope"]]),
                ("add_media", ["recording": .string(id), "path": "/no/such/file.png", "time": 0, "clock": "edited"]),
                ("update_project", ["recording": .string(id), "patch": ["style": "none"]]),
            ]
            for (tool, arguments) in wrong {
                await #expect(throws: AgentToolError.self, "\(tool) \(arguments)") { try await call(tool, arguments) }
            }
            let after = try await call("get_recording", ["recording": .string(id)])
            #expect(clips(after).hasPrefix("0-6"), "a refused edit changes nothing")
        }
    }

    @Test func aRefusedCutIsNotAnUndoStep() async throws {
        try await recording { id, _ in
            await #expect(throws: AgentToolError.self) {
                try await call("cut", ["recording": .string(id), "ranges": [["start": 0, "end": 6]], "clock": "source"])
            }
            let model = try await AgentProjects.shared.model(for: id)
            withKnownIssue("performAgentEdit keeps the empty undo group of an edit that changed nothing") {
                #expect(!model.canUndo)
            }
        }
    }

    @Test func itemsAreAddedChangedAndRemoved() async throws {
        try await recording { id, _ in
            try await call("cut", ["recording": .string(id), "clock": "source", "ranges": [["start": 0, "end": 2]]])
            let added = try await call("add_items", [
                "recording": .string(id), "kind": "text", "clock": "edited", "items": [["start": 1, "end": 2, "text": "Hello"]],
            ])
            let item = try #require(added["created"]?.arrayValue?.first), itemID = try #require(item["id"])
            #expect(item["start"]?.doubleValue == 3 && item["end"]?.doubleValue == 4, "stored on the recording's clock")
            #expect(added["timeline"]?.arrayValue?.first?["editedStart"]?.doubleValue == 1)

            let changed = try await call("update_items", [
                "recording": .string(id), "kind": "text", "clock": "source", "items": [["id": itemID, "text": "Bye"]],
            ])
            #expect(changed["updated"]?.arrayValue?.first?["text"] == "Bye" && changed["updated"]?.arrayValue?.first?["start"]?.doubleValue == 3)
            let removed = try await call("remove_items", ["recording": .string(id), "kind": "text", "ids": [itemID]])
            #expect(removed["remaining"]?.intValue == 0)
        }
    }

    @Test func editingByTranscript() async throws {
        try await recording(words: "um hello there uh friend") { id, _ in
            let transcript = try await call("get_transcript", ["recording": .string(id)])
            #expect("\(transcript)".contains("hello"))
            try await call("edit_transcript", ["recording": .string(id), "action": "remove_filler_words"])
            await #expect(throws: AgentToolError.self) {
                try await call("edit_transcript", ["recording": .string(id), "action": "remove_filler_words"])
            }
            try await call("edit_transcript", ["recording": .string(id), "action": "cut_words", "from_index": 1, "to_index": 2])
        }
    }

    @Test func aFrameIsAPicture() async throws {
        try await recording { id, _ in
            let content = try await AgentTools.call("get_frame", arguments: ["recording": .string(id), "time": 1, "clock": "source"]) { _, _ in }
            let image = content.first { $0["type"] == "image" }
            #expect(image?["data"]?.stringValue.flatMap { Data(base64Encoded: $0) }?.prefix(2) == Data([0xFF, 0xD8]))
        }
    }

    @Test func speedKeepsTheClipsSound() async throws {
        try await recording { id, _ in
            let model = try await AgentProjects.shared.model(for: id)
            model.toggleClipMuted(id: model.clipTimeline.segments[0].id)
            let answer = try await call("set_speed", ["recording": .string(id), "start": 2, "end": 4, "clock": "source", "speed": 2])
            #expect(clips(answer).hasPrefix("0-2 2-4@2 4-6"))
            withKnownIssue("setSpeed rebuilds the clips it touches without their volume and mute") {
                #expect(model.clipTimeline.segments.allSatisfy { $0.isMuted })
            }
        }
    }

    private func writeSound(to url: URL) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000)!
        buffer.frameLength = 48_000
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
    }

    private func writePNG(to url: URL) throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
                                space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }

    private func drainMainRunLoop() {
        let deadline = Date().addingTimeInterval(0.05)
        while Date() < deadline {
            RunLoop.main.run(mode: .default, before: deadline)
        }
    }

    @Test func addMediaAcrossTicksCreatesSeparateUndoSteps() async throws {
        try await Fixture.folder { folder in
            let first = folder.appending(path: "one.wav")
            let second = folder.appending(path: "two.wav")
            let image = folder.appending(path: "still.png")
            try writeSound(to: first)
            try writeSound(to: second)
            try writePNG(to: image)

            try await recording { id, _ in
                for (path, time) in [(first.path, 0.0), (image.path, 1.0), (second.path, 2.0)] {
                    try await call("add_media", [
                        "recording": .string(id), "path": .string(path), "time": .number(time), "clock": "edited",
                    ])
                    drainMainRunLoop()
                }
                let model = try await AgentProjects.shared.model(for: id)
                #expect(model.audioClips.count == 2 && model.imageOverlays.count == 1)

                try await call("undo", ["recording": .string(id)])
                #expect(model.audioClips.count == 1 && model.imageOverlays.count == 1)
                try await call("undo", ["recording": .string(id)])
                #expect(model.audioClips.count == 1 && model.imageOverlays.isEmpty)
                try await call("undo", ["recording": .string(id)])
                #expect(model.audioClips.isEmpty && model.imageOverlays.isEmpty && !model.canUndo)

                try await call("redo", ["recording": .string(id), "steps": 3])
                #expect(model.audioClips.count == 2 && model.imageOverlays.count == 1 && !model.canRedo)
                drainMainRunLoop()
            }
        }
    }

    @Test func addMediaAfterUIEditInSameTurn() async throws {
        try await Fixture.folder { folder in
            let sound = folder.appending(path: "one.wav")
            try writeSound(to: sound)

            try await recording { id, _ in
                let model = try await AgentProjects.shared.model(for: id)
                // Opens an implicit event-managed undo group while groupsByEvent is true.
                model.toggleMarker()
                try await call("add_media", [
                    "recording": .string(id), "path": .string(sound.path), "time": 0, "clock": "edited",
                ])
                drainMainRunLoop()
                #expect(model.markers.count == 1 && model.audioClips.count == 1)
                // The await inside add_media does not drain the main run loop, so
                // performInUndoGroup intentionally nests inside toggleMarker()'s open
                // event group rather than closing it manually (which crashes NSUndoManager).
                // One undo therefore cleanly reverts both edits with no exception.
                model.undo()
                #expect(model.audioClips.isEmpty && model.markers.isEmpty && !model.canUndo)
                drainMainRunLoop()
            }
        }
    }

    @Test func performAgentEditAfterPendingEdit() async throws {
        try await recording { id, _ in
            let model = try await AgentProjects.shared.model(for: id)
            model.performAgentEdit { model.addText(fromEditorTime: 1, toEditorTime: 2) }
            drainMainRunLoop()
            var overlay = try #require(model.textOverlays.first)
            let originalText = overlay.text
            overlay.text = "Updated"
            // Schedules a coalesced edit whose flushPendingEdits() registers undo while groupsByEvent is true.
            model.editText(overlay, actionName: "Edit Text")
            try await call("cut", ["recording": .string(id), "clock": "source", "ranges": [["start": 3, "end": 4]]])
            drainMainRunLoop()
            #expect(model.textOverlays.first?.text == "Updated")
            #expect(abs(model.duration - 5) < 0.05)

            model.undo()
            drainMainRunLoop()
            #expect(abs(model.duration - 6) < 0.05)
            #expect(model.textOverlays.first?.text == "Updated")

            model.undo()
            drainMainRunLoop()
            #expect(model.textOverlays.first?.text == originalText)

            // A no-op pending edit must not leave an empty undo step before the agent edit.
            model.beginTextEdit()
            try await call("cut", ["recording": .string(id), "clock": "source", "ranges": [["start": 3, "end": 4]]])
            drainMainRunLoop()
            #expect(abs(model.duration - 5) < 0.05)
            model.undo()
            #expect(abs(model.duration - 6) < 0.05 && model.textOverlays.count == 1)
            model.undo()
            #expect(model.textOverlays.isEmpty && !model.canUndo)
            drainMainRunLoop()
        }
    }

    @Test func undoRedoAfterUIEditInSameTurn() async throws {
        try await recording { id, _ in
            let model = try await AgentProjects.shared.model(for: id)
            // Opens an implicit event-managed undo group while groupsByEvent is true.
            model.toggleMarker()
            let undone = try await call("undo", ["recording": .string(id)])
            drainMainRunLoop()
            #expect(undone["undone"]?.intValue == 1 && undone["canRedo"]?.boolValue == true)
            #expect(model.markers.isEmpty)
            let redone = try await call("redo", ["recording": .string(id)])
            drainMainRunLoop()
            #expect(redone["redone"]?.intValue == 1 && model.markers.count == 1)
        }
    }

    @Test func addMediaInvalidFileLeavesNoUndoStep() async throws {
        try await Fixture.folder { folder in
            let bad = folder.appending(path: "corrupt.png")
            try Data().write(to: bad)

            try await recording { id, _ in
                let model = try await AgentProjects.shared.model(for: id)
                await #expect(throws: AgentToolError.self) {
                    try await call("add_media", [
                        "recording": .string(id), "path": .string(bad.path), "time": 0, "clock": "edited",
                    ])
                }
                drainMainRunLoop()
                #expect(!model.canUndo && model.imageOverlays.isEmpty && model.audioClips.isEmpty)
            }
        }
    }

    @Test func anAudioClipsEndFollowsItsSpeed() async throws {
        try await recording { id, _ in
            let model = try await AgentProjects.shared.model(for: id)
            model.performAgentEdit { model.setClipSpeed(2, forClipID: model.clipTimeline.segments[0].id) }
            model.performAgentEdit { model.detachAudio(fromClipID: model.clipTimeline.segments[0].id) }
            let clip = try #require(model.audioClips.first)
            let answer = try await call("get_recording", ["recording": .string(id)])
            let entry = answer["items"]?.arrayValue?.first { $0["kind"] == "audio" }
            let end = try #require(entry?["editedEnd"]?.doubleValue)
            withKnownIssue("timelineEntry leaves out an audio clip's speed") {
                #expect(abs(end - clip.end) < 0.01, "says it ends at \(end), but it ends at \(clip.end)")
            }
        }
    }
}
