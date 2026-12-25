//
//  StudioDraftWriter.swift
//  Screendrop
//
//  Keeps a project's autosaved draft on disk. A long transcript takes long
//  enough to encode that doing it on the main thread after every edit would
//  drop frames, so it happens on a serial queue; edits that pile up behind a
//  write are saved once, as the newest.
//

import Foundation

nonisolated final class StudioDraftWriter: @unchecked Sendable {
    enum Change: Sendable {
        /// The working copy differs from the saved project.
        case write(RecordingEditDocument)
        /// Edited back to the saved project, which this is.
        case remove(saved: RecordingEditDocument)
    }

    private let session: RecordingSession
    private let queue = DispatchQueue(label: "com.fayazahmed.Screendrop.studio-draft", qos: .utility)
    private let lock = NSLock()
    private var pending: Change?
    /// Called on the main actor when a write fails, and again with nil once
    /// one succeeds.
    private let onResult: @MainActor @Sendable (Error?) -> Void

    init(session: RecordingSession, onResult: @escaping @MainActor @Sendable (Error?) -> Void) {
        self.session = session
        self.onResult = onResult
    }

    func submit(_ change: Change) {
        let needsWork = lock.withLock {
            defer { pending = change }
            return pending == nil
        }
        guard needsWork else { return }
        queue.async { self.writePending() }
    }

    /// Returns once everything submitted is on disk.
    func flush() {
        queue.sync { writePending() }
    }

    private func writePending() {
        guard let change = lock.withLock({ () -> Change? in
            defer { pending = nil }
            return pending
        }) else { return }

        var failure: Error?
        let document: RecordingEditDocument
        switch change {
        case .write(let draft):
            document = draft
            do { try session.writeDraftDocument(draft) } catch { failure = error }
        case .remove(let saved):
            document = saved
            session.removeDraftDocument()
        }
        session.dropStaleFinalVideo(for: document)
        Task { @MainActor [onResult, failure] in onResult(failure) }
    }
}
