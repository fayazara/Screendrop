//
//  RecordingMovieWriter.swift
//  Screendrop
//
//  Writes one live capture - the screen with its audio, or the camera - to a
//  fragmented QuickTime movie, stamped on the recording's own clock.
//
//  ScreenCaptureKit only sends a frame when the picture changes, so nothing
//  here may be inferred from frames arriving:
//  - pauses come from the shared ledger, never from the first sample seen;
//  - the newest picture is always written, if late, because no other frame
//    may follow to replace it;
//  - a still screen gets a repeated frame now and then, so a crash loses
//    seconds and not everything since the last change;
//  - the movie runs to the moment recording stopped, not to its last change.
//

import AVFoundation
@preconcurrency import CoreMedia

nonisolated enum ScreenRecordingAudioKind: Hashable, Sendable {
    case system
    case microphone
}

nonisolated struct RecordingMovieWriterResult: Sendable {
    let url: URL?
    let error: Error?
    /// Host-clock seconds of the first written video frame.
    let sessionStartUptime: TimeInterval?
    /// Duration of the written movie in seconds, pauses excluded.
    let duration: TimeInterval

    /// Whether there is a playable file worth keeping. Thanks to movie
    /// fragments, a writer that failed mid-recording still leaves usable
    /// footage once a fragment has been written.
    var fileIsUsable: Bool {
        url != nil && sessionStartUptime != nil && duration > 0.1
    }

    static let empty = RecordingMovieWriterResult(url: nil, error: nil, sessionStartUptime: nil, duration: 0)
}

nonisolated final class RecordingMovieWriter: @unchecked Sendable {
    struct Configuration: Sendable {
        var width: Int
        var height: Int
        var bitRate: Int
        var expectedFrameRate: Int
        var maxKeyFrameInterval: Int?
        var audioKinds: [ScreenRecordingAudioKind] = []
    }

    /// A still picture is written again after this long without a change.
    private static let heartbeatInterval: TimeInterval = 1
    /// How far behind the present a repeated frame is stamped, leaving room
    /// for a real frame that is still on its way here.
    private static let heartbeatLag: TimeInterval = 0.25
    private static let minimumFrameStep = CMTime(value: 1, timescale: 600)
    private static let timescale: CMTimeScale = 1_000_000_000

    /// Everything below is only touched on this queue.
    private let queue: DispatchQueue
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInputs: [ScreenRecordingAudioKind: AVAssetWriterInput] = [:]
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var outputURL: URL?
    private var ledger = RecordingPauseLedger()
    private var sessionStart: TimeInterval?
    private var lastVideoTime: CMTime?
    private var lastAudioTimes: [ScreenRecordingAudioKind: CMTime] = [:]
    /// The newest picture, kept for repeats and for the movie's last frame.
    private var latestFrame: CVPixelBuffer?
    /// The newest picture still waiting to be written, and when it belongs.
    private var pendingFrame: (buffer: CVPixelBuffer, uptime: TimeInterval)?
    private var isRetryScheduled = false
    private var heartbeat: DispatchSourceTimer?
    private var failure: Error?

    /// Set and cleared from the main actor, called from the queue.
    private let failureHandlerLock = NSLock()
    private var _onFailure: (@Sendable (Error) -> Void)?
    var onFailure: (@Sendable (Error) -> Void)? {
        get { failureHandlerLock.withLock { _onFailure } }
        set { failureHandlerLock.withLock { _onFailure = newValue } }
    }

    init(label: String) {
        queue = DispatchQueue(label: label, qos: .userInitiated)
    }

    func start(outputURL: URL, configuration: Configuration) throws {
        try queue.sync {
            reset()
            try? FileManager.default.removeItem(at: outputURL)

            let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mov)
            writer.movieFragmentInterval = CMTime(seconds: 2, preferredTimescale: 600)

            var compression: [String: Any] = [
                AVVideoAverageBitRateKey: configuration.bitRate,
                AVVideoExpectedSourceFrameRateKey: configuration.expectedFrameRate
            ]
            compression[AVVideoMaxKeyFrameIntervalKey] = configuration.maxKeyFrameInterval
            let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.hevc,
                AVVideoWidthKey: configuration.width,
                AVVideoHeightKey: configuration.height,
                AVVideoCompressionPropertiesKey: compression
            ])
            videoInput.expectsMediaDataInRealTime = true
            writer.add(videoInput)
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: videoInput, sourcePixelBufferAttributes: nil
            )

            for kind in configuration.audioKinds {
                let input = AVAssetWriterInput(mediaType: .audio, outputSettings: Self.audioSettings(for: kind))
                input.expectsMediaDataInRealTime = true
                writer.add(input)
                audioInputs[kind] = input
            }

            guard writer.startWriting() else {
                let error = writer.error ?? CocoaError(.fileWriteUnknown)
                reset()
                throw error
            }
            self.writer = writer
            self.videoInput = videoInput
            self.adaptor = adaptor
            self.outputURL = outputURL
        }
    }

    private static func audioSettings(for kind: ScreenRecordingAudioKind) -> [String: Any] {
        let isSystem = kind == .system
        return [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: isSystem ? 2 : 1,
            AVEncoderBitRateKey: isSystem ? 192_000 : 96_000
        ]
    }

    func pause(at uptime: TimeInterval) {
        queue.async { [self] in
            // A frame waiting from before the pause still belongs before it.
            writePendingFrame()
            ledger.pause(at: uptime)
        }
    }

    func resume(at uptime: TimeInterval) {
        queue.async { [self] in
            guard ledger.isPaused else { return }
            ledger.resume(at: uptime)
            // The picture may have changed during the pause and be still
            // now, with no frame coming to show it.
            if sessionStart != nil, let latestFrame {
                pendingFrame = (latestFrame, uptime)
                writePendingFrame()
            }
        }
    }

    // MARK: - Samples

    /// Blocks the capture callback until the sample is handed over. An
    /// unbounded async hop would retain full-resolution surfaces whenever the
    /// encoder falls behind, and can end a long 4K recording through memory
    /// pressure; a capture stream drops frames instead.
    func appendVideo(_ sampleBuffer: CMSampleBuffer) {
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let uptime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        guard uptime.isFinite else { return }
        queue.sync {
            autoreleasepool {
                guard let writer, isHealthy else { return }
                latestFrame = buffer
                guard !ledger.isPaused(at: uptime) else { return }
                if sessionStart == nil {
                    sessionStart = uptime
                    writer.startSession(atSourceTime: .zero)
                    startHeartbeat()
                }
                pendingFrame = (buffer, uptime)
                writePendingFrame()
            }
        }
    }

    func appendAudio(_ sampleBuffer: CMSampleBuffer, kind: ScreenRecordingAudioKind) {
        let start = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        queue.sync {
            autoreleasepool {
                // Audio before the first video frame has no timeline home yet.
                guard let input = audioInputs[kind], isHealthy, start.isNumeric,
                      let time = movieTime(for: start.seconds), time >= .zero,
                      lastAudioTimes[kind].map({ time > $0 }) ?? true,
                      input.isReadyForMoreMediaData,
                      let retimed = Self.retime(sampleBuffer, by: time - start) else { return }
                if input.append(retimed) {
                    lastAudioTimes[kind] = time
                } else {
                    _ = isHealthy
                }
            }
        }
    }

    /// Nil during a pause or before the first frame.
    private func movieTime(for uptime: TimeInterval) -> CMTime? {
        guard let sessionStart, !ledger.isPaused(at: uptime) else { return nil }
        return CMTime(
            seconds: ledger.movieTime(for: uptime, sessionStart: sessionStart),
            preferredTimescale: Self.timescale
        )
    }

    /// Writes the waiting frame, or tries again shortly if the encoder is
    /// busy. A newer frame takes its place meanwhile; without one it must
    /// still get written, or the video shows the picture before it until the
    /// screen next changes.
    private func writePendingFrame() {
        guard let pending = pendingFrame else { return }
        guard let adaptor, let videoInput, isHealthy, var time = movieTime(for: pending.uptime) else {
            pendingFrame = nil
            return
        }
        guard videoInput.isReadyForMoreMediaData else {
            guard !isRetryScheduled else { return }
            isRetryScheduled = true
            queue.asyncAfter(deadline: .now() + .milliseconds(5)) { [weak self] in
                self?.isRetryScheduled = false
                self?.writePendingFrame()
            }
            return
        }
        if let lastVideoTime { time = max(time, lastVideoTime + Self.minimumFrameStep) }
        pendingFrame = nil
        if adaptor.append(pending.buffer, withPresentationTime: time) {
            lastVideoTime = time
        } else {
            _ = isHealthy
        }
    }

    private func startHeartbeat() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(
            deadline: .now() + Self.heartbeatInterval, repeating: Self.heartbeatInterval, leeway: .milliseconds(200)
        )
        timer.setEventHandler { [weak self] in self?.repeatStillFrame() }
        timer.resume()
        heartbeat = timer
    }

    private func repeatStillFrame() {
        let uptime = RecordingPauseLedger.now - Self.heartbeatLag
        guard pendingFrame == nil, let latestFrame, let lastVideoTime, let time = movieTime(for: uptime),
              (time - lastVideoTime).seconds >= Self.heartbeatInterval * 0.75 else { return }
        pendingFrame = (latestFrame, uptime)
        writePendingFrame()
    }

    /// False - reporting the failure exactly once - when the asset writer has
    /// silently entered the failed state (disk full, encoder error).
    private var isHealthy: Bool {
        guard let writer else { return false }
        guard writer.status == .failed else { return true }
        if failure == nil {
            let error = writer.error ?? CocoaError(.fileWriteUnknown)
            failure = error
            onFailure?(error)
        }
        return false
    }

    /// Host-clock seconds of the first written frame, once there is one.
    func firstFrameUptime() async -> TimeInterval? {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: sessionStart) }
        }
    }

    // MARK: - Finishing

    /// Closes the movie at the moment recording stopped. Samples stamped
    /// later, while the stream wound down, are cut off.
    func finish(at uptime: TimeInterval) async -> RecordingMovieWriterResult {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                heartbeat?.cancel()
                heartbeat = nil
                guard let writer, let url = outputURL else {
                    continuation.resume(returning: .empty)
                    return
                }
                guard let sessionStart else {
                    // No frame ever arrived: no session to close, nothing to keep.
                    if writer.status == .writing { writer.cancelWriting() }
                    let error = failure ?? writer.error
                    reset()
                    continuation.resume(returning: RecordingMovieWriterResult(
                        url: url, error: error, sessionStartUptime: nil, duration: 0
                    ))
                    return
                }

                let end = max(
                    CMTime(
                        seconds: ledger.movieTime(for: uptime, sessionStart: sessionStart),
                        preferredTimescale: Self.timescale
                    ),
                    (lastVideoTime ?? .zero) + Self.minimumFrameStep
                )
                writeLastFrame(before: end)

                guard writer.status == .writing else {
                    // Finishing a failed writer raises an exception; the
                    // fragments already on disk are what there is.
                    let result = RecordingMovieWriterResult(
                        url: url, error: failure ?? writer.error,
                        sessionStartUptime: sessionStart, duration: lastVideoTime?.seconds ?? 0
                    )
                    reset()
                    continuation.resume(returning: result)
                    return
                }

                writer.endSession(atSourceTime: end)
                videoInput?.markAsFinished()
                audioInputs.values.forEach { $0.markAsFinished() }
                let priorFailure = failure
                writer.finishWriting { [self] in
                    queue.async { [self] in
                        let error = priorFailure ?? (self.writer?.status == .completed ? nil : self.writer?.error)
                        reset()
                        continuation.resume(returning: RecordingMovieWriterResult(
                            url: url, error: error, sessionStartUptime: sessionStart, duration: end.seconds
                        ))
                    }
                }
            }
        }
    }

    /// Repeats the final picture just before the end, so the still tail of a
    /// recording is real footage in every player and not only an edit list.
    private func writeLastFrame(before end: CMTime) {
        guard let adaptor, let videoInput, isHealthy else { return }
        let step = CMTime(value: 1, timescale: 60)
        let buffer = pendingFrame?.buffer ?? (ledger.isPaused ? nil : latestFrame)
        let time = end - step
        let floor = (lastVideoTime ?? .zero) + step
        guard let buffer, time >= floor || pendingFrame != nil else { return }
        var attempts = 0
        while !videoInput.isReadyForMoreMediaData, attempts < 250, writer?.status == .writing {
            usleep(2_000)
            attempts += 1
        }
        guard videoInput.isReadyForMoreMediaData else { return }
        let stamp = min(max(time, (lastVideoTime ?? .zero) + Self.minimumFrameStep), end)
        if adaptor.append(buffer, withPresentationTime: stamp) { lastVideoTime = stamp }
    }

    /// Stops and deletes whatever was written.
    func cancel() async {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                if let writer, writer.status == .writing { writer.cancelWriting() }
                if let outputURL { try? FileManager.default.removeItem(at: outputURL) }
                reset()
                continuation.resume()
            }
        }
    }

    private func reset() {
        heartbeat?.cancel()
        heartbeat = nil
        writer = nil
        videoInput = nil
        audioInputs = [:]
        adaptor = nil
        outputURL = nil
        ledger = RecordingPauseLedger()
        sessionStart = nil
        lastVideoTime = nil
        lastAudioTimes = [:]
        latestFrame = nil
        pendingFrame = nil
        failure = nil
    }

    /// A copy moved by `offset`, keeping each sample's own duration.
    private static func retime(_ sampleBuffer: CMSampleBuffer, by offset: CMTime) -> CMSampleBuffer? {
        guard var timings = try? sampleBuffer.sampleTimingInfos() else { return nil }
        for index in timings.indices {
            timings[index].presentationTimeStamp = timings[index].presentationTimeStamp + offset
            timings[index].decodeTimeStamp = .invalid
        }
        return try? CMSampleBuffer(copying: sampleBuffer, withNewTiming: timings)
    }
}
