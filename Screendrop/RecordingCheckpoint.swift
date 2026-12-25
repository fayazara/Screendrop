//
//  RecordingCheckpoint.swift
//  Screendrop
//
//  The movies of a recording survive a crash on their own: they are written
//  in fragments. Everything beside them (the pointer, clicks and keys, when
//  the camera started, when it was recorded) only exists in memory until the
//  recording finishes, so it is saved now and then while recording. A normal
//  finish removes the file; recovery after a crash builds the project from it.
//

import Foundation

nonisolated struct RecordingCheckpoint: Codable, Sendable {
    var manifest: CaptureManifest
    var input: PointerCaptureFile

    /// Input past the end of the movie that survived is left out.
    func input(endingAt duration: TimeInterval) -> PointerCaptureFile {
        var input = input
        input.travel.removeAll { $0.time > duration }
        input.presses.removeAll { $0.time > duration }
        input.keystrokes.removeAll { $0.time > duration }
        input.keyPresses.removeAll { $0.time > duration }
        return input
    }
}

nonisolated extension RecordingSession {
    private var checkpointURL: URL { directoryURL.appendingPathComponent("checkpoint.json") }

    func loadCheckpoint() -> RecordingCheckpoint? {
        guard let data = try? Data(contentsOf: checkpointURL) else { return nil }
        return try? CaptureManifest.decoder.decode(RecordingCheckpoint.self, from: data)
    }

    func writeCheckpoint(_ checkpoint: RecordingCheckpoint) throws {
        try CaptureManifest.encoder.encode(checkpoint).write(to: checkpointURL, options: .atomic)
    }

    func removeCheckpoint() {
        try? FileManager.default.removeItem(at: checkpointURL)
    }
}
