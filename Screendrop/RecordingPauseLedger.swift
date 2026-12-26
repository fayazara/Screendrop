//
//  RecordingPauseLedger.swift
//  Screendrop
//
//  When a recording was paused, on the host clock every capture source stamps
//  its samples with. The screen, camera, audio, pointer and keyboard all map
//  through a copy of the same ledger, so they stay in step whatever each of
//  them happened to deliver around a pause.
//

import Foundation

nonisolated struct RecordingPauseLedger: Sendable, Equatable {
    private struct Pause: Sendable, Equatable {
        let start: TimeInterval
        /// Nil while the pause is still going on.
        var end: TimeInterval?
    }

    private var pauses: [Pause] = []

    /// The host clock's current time, in the seconds AVFoundation,
    /// ScreenCaptureKit and CGEvent timestamps use.
    static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    var isPaused: Bool { pauses.last.map { $0.end == nil } ?? false }

    mutating func pause(at uptime: TimeInterval) {
        guard !isPaused else { return }
        pauses.append(Pause(start: max(uptime, pauses.last?.end ?? uptime), end: nil))
    }

    mutating func resume(at uptime: TimeInterval) {
        guard isPaused, let start = pauses.last?.start else { return }
        pauses[pauses.count - 1].end = max(uptime, start)
    }

    /// Whether something stamped at `uptime` happened during a pause.
    func isPaused(at uptime: TimeInterval) -> Bool {
        for pause in pauses.reversed() where uptime >= pause.start {
            return pause.end.map { uptime < $0 } ?? true
        }
        return false
    }

    /// How much of the time before `uptime` was spent paused.
    func pausedDuration(before uptime: TimeInterval) -> TimeInterval {
        pauses.reduce(0) { total, pause in
            guard uptime > pause.start else { return total }
            return total + min(uptime, pause.end ?? uptime) - pause.start
        }
    }

    /// Where `uptime` falls in a movie whose first frame was at
    /// `sessionStart`, with the pauses cut out. A moment inside a pause maps
    /// to where the pause was cut; one before the first frame is negative.
    func movieTime(for uptime: TimeInterval, sessionStart: TimeInterval) -> TimeInterval {
        (uptime - pausedDuration(before: uptime)) - (sessionStart - pausedDuration(before: sessionStart))
    }
}
