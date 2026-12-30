import Foundation
import Testing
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
