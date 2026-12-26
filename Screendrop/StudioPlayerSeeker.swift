//
//  StudioPlayerSeeker.swift
//  Screendrop
//
//  Exact seeks that keep up with a pointer. A new seek cancels the one in
//  flight, so sending every scrub move straight to the player means no frame
//  finishes decoding until the pointer rests. This lets the seek in flight
//  land, then goes to wherever the pointer is by then.
//

import AVFoundation

final class StudioPlayerSeeker {
    private let player: AVPlayer
    private var inFlight: (id: Int, item: AVPlayerItem, startedAt: TimeInterval)?
    private var next: CMTime?
    private var lastID = 0
    /// How long recent seeks took, so a seek made during playback can aim
    /// for where the video will be once it lands.
    private(set) var typicalLatency: TimeInterval = 0

    /// A seek that hasn't reported back after this long never will.
    private static let stuckAfter: TimeInterval = 1.5

    init(player: AVPlayer) {
        self.player = player
    }

    /// Whether the player is still on its way somewhere. Its clock can't be
    /// trusted meanwhile.
    var isSeeking: Bool {
        guard let inFlight, inFlight.item === player.currentItem else { return false }
        return Self.now - inFlight.startedAt < Self.stuckAfter
    }

    /// Shows the frame at `time`, after any seek already in flight.
    func scrub(to time: CMTime) {
        guard time.isValid else { return }
        if isSeeking {
            next = time
        } else {
            begin(time)
        }
    }

    /// Goes to `time` now, dropping whatever was in flight. `completion` runs
    /// only if this seek lands.
    func jump(to time: CMTime, completion: (() -> Void)? = nil) {
        guard time.isValid else { return }
        begin(time, completion: completion)
    }

    /// Goes to the last place asked for without waiting for the seek in
    /// flight, for when playback is about to start from there.
    func settle() {
        if let next { begin(next) }
    }

    private func begin(_ time: CMTime, completion: (() -> Void)? = nil) {
        next = nil
        guard let item = player.currentItem else { return }
        // An item still loading takes a place to start from but has no use
        // for a completion.
        guard item.status == .readyToPlay else {
            inFlight = nil
            player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
            completion?()
            return
        }
        lastID += 1
        let id = lastID
        let startedAt = Self.now
        inFlight = (id, item, startedAt)
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] landed in
            DispatchQueue.main.async {
                self?.finish(id: id, landed: landed, latency: Self.now - startedAt, completion: completion)
            }
        }
    }

    private func finish(id: Int, landed: Bool, latency: TimeInterval, completion: (() -> Void)?) {
        guard inFlight?.id == id else { return }
        inFlight = nil
        if landed {
            let sample = min(latency, 0.5)
            typicalLatency = typicalLatency == 0 ? sample : typicalLatency * 0.7 + sample * 0.3
            completion?()
        }
        if let next { begin(next) }
    }

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
}
