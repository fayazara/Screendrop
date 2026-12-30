import Foundation
import Testing
@testable import Screendrop

/// A recording's folder: what is kept, what is replaced and what survives damage.
struct RecordingSessionTests {
    private func session(_ body: @MainActor (RecordingSession) async throws -> Void) async throws {
        try await Fixture.folder { folder in
            let package = folder.appending(path: "Take.screendroprec")
            try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
            try await body(RecordingSession(directoryURL: package))
        }
    }

    private func document(_ clips: String = "0-5", container: VideoExportContainer? = nil) -> RecordingEditDocument {
        var settings = VideoCompressionSettings()
        settings.container = container
        return RecordingEditDocument(style: Fixture.plainStyle, zoomEnabled: true, zoomCues: [],
                                     clipTimeline: .init(clips), exportSettings: settings)
    }

    /// Ids are made afresh by the text form, so keep one document per cut.
    @Test func aDraftIsOpenedBeforeTheSavedProject() async throws {
        try await session { session in
            let saved = document(), draft = document("1-3")
            #expect(session.effectiveEditDocument() == nil && !session.hasSavedProject)
            try session.writeEditDocument(saved)
            #expect(session.effectiveEditDocument() == saved && !session.hasUnsavedDraft)
            try session.writeDraftDocument(saved)
            #expect(!session.hasUnsavedDraft, "a draft like the saved project is a leftover")
            try session.writeDraftDocument(draft)
            #expect(session.effectiveEditDocument() == draft && session.hasUnsavedDraft)
            session.removeDraftDocument()
            #expect(session.effectiveEditDocument() == saved)
        }
    }

    @Test func aDamagedProjectIsKeptAside() async throws {
        try await session { session in
            let damaged = Data("{ not json".utf8)
            try damaged.write(to: session.editDocumentURL)
            #expect(session.loadEditDocument() == nil)
            try session.writeEditDocument(document())
            let copy = session.editDocumentURL.appendingPathExtension("corrupt")
            #expect(try Data(contentsOf: copy) == damaged)
        }
    }

    @Test func aRenderIsReusedOnlyForTheEditItShows() async throws {
        try await session { session in
            let edit = document(), other = document("1-3")
            func render(_ name: String) throws -> URL {
                let url = session.directoryURL.appending(path: name)
                try Data(name.utf8).write(to: url)
                return url
            }
            let first = try session.installFinalVideo(movingFrom: render("a.mov"), renderedFrom: edit)
            #expect(session.freshFinalURL(matching: edit) == first && session.freshFinalURL(matching: other) == nil)
            var asMP4 = edit
            asMP4.exportSettings?.container = .mp4
            #expect(session.freshFinalURL(matching: asMP4) == first, "another container needs no new render")

            let second = try session.installFinalVideo(movingFrom: render("b.mp4"), renderedFrom: other)
            #expect(second.pathExtension == "mp4" && !FileManager.default.fileExists(atPath: first.path), "the older render goes")
            #expect(session.isFinalVideo(second) && !session.isFinalVideo(session.screenURL))

            session.dropStaleFinalVideo(for: other)
            #expect(session.existingFinalURL != nil)
            session.dropStaleFinalVideo(for: edit)
            #expect(session.existingFinalURL == nil && session.deliverableURL == session.screenURL)
        }
    }

    @Test func aProjectsNameAndDatesDontTouchEachOther() async throws {
        try await session { session in
            #expect(session.displayName == "Take")
            session.updateProjectMetadata { $0.displayName = "  Demo " }
            session.updateProjectMetadata { $0.savedAt = Date(timeIntervalSince1970: 5) }
            #expect(session.displayName == "Demo" && session.loadProjectMetadata()?.savedAt == Date(timeIntervalSince1970: 5))
            session.updateProjectMetadata { $0.displayName = " " }
            #expect(session.displayName == "Take")
        }
    }

    @Test func onlyAFolderWithAScreenMovieIsARecording() async throws {
        try await session { session in
            #expect(!RecordingSession.isSessionDirectory(session.directoryURL))
            try Data().write(to: session.screenURL)
            #expect(RecordingSession.isSessionDirectory(session.directoryURL))
        }
    }

    @Test func aCheckpointEndsWhereTheMovieDoes() async throws {
        try await session { session in
            var input = PointerCaptureFile()
            input.travel = [.init(time: 1, x: 0, y: 0), .init(time: 9, x: 0, y: 0)]
            input.keyPresses = [.init(time: 2), .init(time: 8)]
            var manifest = CaptureManifest()
            manifest.createdAt = Date(timeIntervalSince1970: 1000)
            try session.writeCheckpoint(RecordingCheckpoint(manifest: manifest, input: input))
            let checkpoint = try #require(session.loadCheckpoint())
            #expect(checkpoint.manifest == manifest)
            let kept = checkpoint.input(endingAt: 5)
            #expect(kept.travel.map(\.time) == [1] && kept.keyPresses.map(\.time) == [2])
            session.removeCheckpoint()
            #expect(session.loadCheckpoint() == nil)
        }
    }

    @Test func theLastDraftSubmittedIsTheOneOnDisk() async throws {
        try await session { session in
            let writer = StudioDraftWriter(session: session) { _ in }
            let drafts = (1...40).map { document("0-\($0)") }
            for draft in drafts { writer.submit(.write(draft)) }
            writer.flush()
            #expect(session.loadDraftDocument() == drafts.last)
            writer.submit(.write(drafts[0]))
            writer.submit(.remove(saved: drafts[1]))
            writer.flush()
            #expect(session.loadDraftDocument() == nil)
        }
    }
}
