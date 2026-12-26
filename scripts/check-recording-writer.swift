// Drives the production movie writer in real time with synthetic samples,
// without launching Screendrop or touching a recording. Takes about 5 s.
//
// DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swiftc -parse-as-library \
//   -module-cache-path /tmp/screendrop-writer-module-cache \
//   Screendrop/RecordingPauseLedger.swift Screendrop/RecordingMovieWriter.swift \
//   scripts/check-recording-writer.swift -o /tmp/screendrop-writer-check && /tmp/screendrop-writer-check

import AVFoundation
import Foundation

func require(_ condition: Bool, _ message: @autoclosure () -> String) {
    guard !condition else { return }
    FileHandle.standardError.write(Data("FAIL: \(message())\n".utf8))
    exit(1)
}

func requireClose(_ value: Double, _ expected: Double, _ tolerance: Double, _ name: String) {
    require(abs(value - expected) <= tolerance, "\(name): got \(value), expected \(expected) ± \(tolerance)")
}

enum Synthetic {
    static let size = (width: 320, height: 200)

    static func frame(gray: UInt8, at uptime: TimeInterval) -> CMSampleBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(
            nil, size.width, size.height, kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer
        )
        CVPixelBufferLockBaseAddress(buffer!, [])
        memset(CVPixelBufferGetBaseAddress(buffer!)!, Int32(gray), CVPixelBufferGetDataSize(buffer!))
        CVPixelBufferUnlockBaseAddress(buffer!, [])
        let format = try! CMVideoFormatDescription(imageBuffer: buffer!)
        return try! CMSampleBuffer(
            imageBuffer: buffer!, formatDescription: format,
            sampleTiming: CMSampleTimingInfo(
                duration: .invalid,
                presentationTimeStamp: CMTime(seconds: uptime, preferredTimescale: 1_000_000_000),
                decodeTimeStamp: .invalid
            )
        )
    }

    /// 20 ms of 48 kHz mono, loud only inside `beep` (host clock).
    static func audio(at uptime: TimeInterval, beep: Range<TimeInterval>) -> CMSampleBuffer {
        let count = 960
        let samples: [Float] = (0..<count).map { index in
            let time = uptime + Double(index) / 48_000
            return beep.contains(time) ? Float(sin(time * 2 * .pi * 1_000)) * 0.8 : 0
        }
        var description = AudioStreamBasicDescription(
            mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
            mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0
        )
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: nil, asbd: &description, layoutSize: 0, layout: nil,
            magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format
        )
        var block: CMBlockBuffer?
        let length = count * 4
        CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: length, blockAllocator: nil,
            customBlockSource: nil, offsetToData: 0, dataLength: length, flags: 0, blockBufferOut: &block
        )
        samples.withUnsafeBytes { bytes in
            _ = CMBlockBufferReplaceDataBytes(
                with: bytes.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: length
            )
        }
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block!, formatDescription: format!, sampleCount: count,
            presentationTimeStamp: CMTime(seconds: uptime, preferredTimescale: 1_000_000_000),
            packetDescriptions: nil, sampleBufferOut: &sample
        )
        return sample!
    }
}

struct Movie {
    var duration: Double
    var videoEnd: Double
    var audioEnd: Double
    /// Time and gray level of each video frame.
    var frames: [(time: Double, gray: Int)]
    var beepStart: Double?

    static func read(_ url: URL) async throws -> Movie {
        let asset = AVURLAsset(url: url)
        let video = try await asset.loadTracks(withMediaType: .video).first!
        let audio = try await asset.loadTracks(withMediaType: .audio).first
        var movie = Movie(
            duration: try await asset.load(.duration).seconds,
            videoEnd: try await video.load(.timeRange).end.seconds,
            audioEnd: try await audio?.load(.timeRange).end.seconds ?? 0,
            frames: []
        )
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(
            track: video, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        )
        reader.add(output)
        var audioOutput: AVAssetReaderTrackOutput?
        if let audio {
            let output = AVAssetReaderTrackOutput(track: audio, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false
            ])
            reader.add(output)
            audioOutput = output
        }
        reader.startReading()
        while let sample = output.copyNextSampleBuffer() {
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            let gray = Int(CVPixelBufferGetBaseAddress(buffer)!.load(fromByteOffset: 4_000, as: UInt8.self))
            CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
            movie.frames.append((sample.presentationTimeStamp.seconds, gray))
        }
        while let sample = audioOutput?.copyNextSampleBuffer() {
            guard movie.beepStart == nil, let data = try? sample.dataBuffer?.dataBytes() else { continue }
            let index = data.withUnsafeBytes { $0.bindMemory(to: Float.self).firstIndex { abs($0) > 0.2 } }
            if let index { movie.beepStart = sample.presentationTimeStamp.seconds + Double(index) / 48_000 }
        }
        return movie
    }

    func gray(at time: Double) -> Int? { frames.last { $0.time <= time }?.gray }
}

struct Scenario: Sendable {
    var name: String
    var length: Double
    /// Seconds from the start, and the gray level the screen turns to.
    var frames: [(Double, UInt8)]
    var pauses: [ClosedRange<Double>] = []
    var beep: Range<Double>?
    var check: @Sendable (RecordingMovieWriterResult, Movie) -> Void

    func run() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("screendrop-writer-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = RecordingMovieWriter(label: "check.\(name)")
        try writer.start(outputURL: url, configuration: .init(
            width: Synthetic.size.width, height: Synthetic.size.height, bitRate: 2_000_000,
            expectedFrameRate: 60, audioKinds: beep == nil ? [] : [.microphone]
        ))
        let start = RecordingPauseLedger.now + 0.05
        // Every event in order, delivered at its own moment as a live capture would.
        var events: [(Double, () -> Void)] = frames.map { time, gray in
            (time, { writer.appendVideo(Synthetic.frame(gray: gray, at: start + time)) })
        }
        for pause in pauses {
            events.append((pause.lowerBound, { writer.pause(at: start + pause.lowerBound) }))
            events.append((pause.upperBound, { writer.resume(at: start + pause.upperBound) }))
        }
        if let beep {
            let range = (start + beep.lowerBound)..<(start + beep.upperBound)
            for time in stride(from: 0, to: length, by: 0.02) {
                events.append((time, { writer.appendAudio(Synthetic.audio(at: start + time, beep: range), kind: .microphone) }))
            }
        }
        for (time, action) in events.sorted(by: { $0.0 < $1.0 }) {
            let wait = start + time + 0.01 - RecordingPauseLedger.now
            if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
            action()
        }
        try await Task.sleep(for: .seconds(max(0, start + length - RecordingPauseLedger.now)))
        let result = await writer.finish(at: start + length)
        require(result.error == nil, "\(name): \(String(describing: result.error))")
        require(result.fileIsUsable, "\(name): the recording was judged unusable")
        check(result, try await Movie.read(url))
        print("PASS: \(name)")
    }
}

func checkLedger() {
    var ledger = RecordingPauseLedger()
    ledger.pause(at: 10); ledger.pause(at: 11); ledger.resume(at: 14); ledger.resume(at: 15)
    ledger.pause(at: 20)
    require(ledger.isPaused && ledger.isPaused(at: 12) && !ledger.isPaused(at: 14) && !ledger.isPaused(at: 9), "pause state")
    requireClose(ledger.movieTime(for: 9, sessionStart: 5), 4, 1e-9, "before any pause")
    requireClose(ledger.movieTime(for: 12, sessionStart: 5), 5, 1e-9, "inside a pause")
    requireClose(ledger.movieTime(for: 16, sessionStart: 5), 7, 1e-9, "after a pause")
    requireClose(ledger.movieTime(for: 90, sessionStart: 5), 11, 1e-9, "inside an open pause")
    requireClose(ledger.movieTime(for: 16, sessionStart: 12), 2, 1e-9, "first frame during a pause")
    requireClose(ledger.movieTime(for: 4, sessionStart: 5), -1, 1e-9, "before the first frame")
    print("PASS: pause ledger")
}

@main
struct Check {
    static func main() async throws {
        checkLedger()
        let scenarios = [
            // The screen never changes after the first frame.
            Scenario(name: "still screen", length: 3, frames: [(0, 80)]) { result, movie in
                requireClose(result.duration, 3, 0.01, "still screen result")
                requireClose(movie.duration, 3, 0.02, "still screen movie")
                require(movie.frames.count >= 3, "a still screen writes repeats, got \(movie.frames.count)")
                require(movie.frames.last!.time > 2.9, "the last frame reaches the end")
            },
            // Nothing arrives during or right after the pause but sound.
            Scenario(
                name: "pause on a still screen", length: 4, frames: [(0, 80), (3.6, 160)],
                pauses: [1...2.5], beep: 3.0..<3.2
            ) { _, movie in
                requireClose(movie.duration, 2.5, 0.03, "paused time is cut")
                requireClose(movie.videoEnd, 2.5, 0.03, "video end")
                requireClose(movie.audioEnd, 2.5, 0.05, "audio end")
                requireClose(movie.beepStart ?? -1, 1.5, 0.03, "sound after the pause")
                require(abs((movie.gray(at: 2.0) ?? 0) - 80) < 6, "picture before the change")
                require(abs((movie.gray(at: 2.2) ?? 0) - 160) < 6, "picture after the change")
            },
            // The picture changes only while paused.
            Scenario(
                name: "change during a pause", length: 3, frames: [(0, 80), (1.2, 200)], pauses: [1...2]
            ) { _, movie in
                requireClose(movie.duration, 2, 0.02, "duration")
                require(abs((movie.gray(at: 0.95) ?? 0) - 80) < 6, "picture before the pause")
                require(abs((movie.gray(at: 1.1) ?? 0) - 200) < 6, "picture after resuming")
            },
            Scenario(
                name: "stop while paused", length: 3, frames: [(0, 80), (0.5, 120)], pauses: [1.5...9]
            ) { result, movie in
                requireClose(result.duration, 1.5, 0.01, "result")
                requireClose(movie.duration, 1.5, 0.02, "movie")
            },
            // 60 fps with every frame a different level: none may be lost or reordered.
            Scenario(
                name: "steady motion", length: 2, frames: (0..<120).map { (Double($0) / 60, UInt8(20 + $0)) }
            ) { _, movie in
                requireClose(movie.duration, 2, 0.02, "duration")
                require(movie.frames.count >= 118, "frames kept: \(movie.frames.count)")
                require(zip(movie.frames, movie.frames.dropFirst()).allSatisfy { $0.time < $1.time }, "frames in order")
            }
        ]
        try await withThrowingTaskGroup(of: Void.self) { group in
            for scenario in scenarios { group.addTask { try await scenario.run() } }
            try await group.waitForAll()
        }
    }
}
