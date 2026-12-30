import AVFoundation
import Foundation
@testable import Screendrop

/// Made-up recordings and folders. Everything lands in the test run's own home folder or the
/// temporary folder, never among real captures.
enum Fixture {
    static let size = (width: 320, height: 200)

    /// The gray level of the made-up screen during each second of a recording, so a frame of an
    /// export says which moment of the recording it shows.
    nonisolated static func gray(second: Int) -> UInt8 { UInt8(40 + second * 30) }

    /// A folder that is gone when `body` returns.
    static func folder<T>(_ body: @MainActor (URL) async throws -> T) async throws -> T {
        let url = FileManager.default.temporaryDirectory.appending(path: "screendrop-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }
        return try await body(url)
    }

    /// Thirty frames a second, each second another gray, and a steady tone.
    @discardableResult
    static func movie(seconds: Double, hasSound: Bool = true, at destination: URL? = nil) async throws -> URL {
        let url = destination ?? FileManager.default.temporaryDirectory.appending(path: "screendrop-tests-\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: size.width, AVVideoHeightKey: size.height,
        ])
        video.expectsMediaDataInRealTime = false
        writer.add(video)
        var audio: AVAssetWriterInput?
        if hasSound {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1,
            ])
            input.expectsMediaDataInRealTime = false
            writer.add(input)
            audio = input
        }
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)

        // Whichever track the writer has room for: it holds one back while it waits for the other.
        let frames = Int((seconds * 30).rounded()), sounds = hasSound ? Int((seconds * 50).rounded()) : 0
        var frame = 0, sound = 0
        let deadline = ContinuousClock.now + .seconds(20)
        while frame < frames || sound < sounds {
            var isWaiting = true
            if frame < frames, video.isReadyForMoreMediaData {
                let time = Double(frame) / 30
                video.append(try Synthetic.frame(gray: gray(second: Int(time)), at: time))
                frame += 1
                isWaiting = false
                if frame == frames { video.markAsFinished() }
            }
            if let audio, sound < sounds, audio.isReadyForMoreMediaData {
                audio.append(try Synthetic.audio(at: Double(sound) / 50, beep: 0..<seconds))
                sound += 1
                isWaiting = false
                if sound == sounds { audio.markAsFinished() }
            }
            guard writer.status == .writing, ContinuousClock.now < deadline else {
                throw writer.error ?? CocoaError(.fileWriteUnknown)
            }
            if isWaiting { try await Task.sleep(for: .milliseconds(1)) }
        }
        writer.endSession(atSourceTime: CMTime(seconds: seconds, preferredTimescale: 600))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        return url
    }

    /// The picture alone, filling the canvas, so an export's pixels are the recording's.
    static var plainStyle: RecordingStudioStyle {
        RecordingStudioStyle(
            background: .none, padding: 0, cornerRadius: 0, shadow: 0,
            camera: RecordingCameraBubbleSettings(isVisible: false)
        )
    }

    /// One word every half second from 0.5 s, each 0.3 s long.
    static func words(_ text: String, from start: Double = 0.5) -> [RecordingTranscriptWord] {
        text.split(separator: " ").enumerated().map { index, word in
            let begin = start + Double(index) * 0.5
            return RecordingTranscriptWord(text: " \(word)", start: begin, end: begin + 0.3)
        }
    }

    /// A saved recording project as the app keeps them, with a click at 1.5 s.
    static func recording(
        seconds: Double = 6, hasSound: Bool = true, words: [RecordingTranscriptWord] = [], isSaved: Bool = true
    ) async throws -> RecordingSession {
        let session = try RecordingSessionStore.createSession()
        try await movie(seconds: seconds, hasSound: hasSound, at: session.screenURL)
        var manifest = CaptureManifest()
        manifest.duration = seconds
        manifest.pixelWidth = size.width
        manifest.pixelHeight = size.height
        manifest.includesMicrophone = hasSound
        try session.writeCaptureManifest(manifest)
        var input = PointerCaptureFile()
        input.travel = [PointerTravelSample(time: 0, x: 0.2, y: 0.2), PointerTravelSample(time: 1.4, x: 0.6, y: 0.5)]
        input.presses = [
            PointerPressEvent(time: 1.5, x: 0.6, y: 0.5, button: 0, phase: .down),
            PointerPressEvent(time: 1.6, x: 0.6, y: 0.5, button: 0, phase: .up),
        ]
        try session.writePointerCapture(input)
        if isSaved {
            try session.writeEditDocument(RecordingEditDocument(
                style: plainStyle, zoomEnabled: false, zoomCues: [], subtitleWords: words.isEmpty ? nil : words
            ))
        }
        return session
    }

    /// A project open in Studio's model, with no window. Closed and deleted afterwards.
    static func studio(
        seconds: Double = 6, hasSound: Bool = true, words: [RecordingTranscriptWord] = [],
        _ body: @MainActor (RecordingStudioModel, RecordingSession) async throws -> Void
    ) async throws {
        let session = try await recording(seconds: seconds, hasSound: hasSound, words: words)
        let model = RecordingStudioModel(url: session.directoryURL)
        model.isAgentSession = true
        await model.load()
        defer {
            model.teardown()
            RecordingSessionStore.deleteSession(session)
        }
        guard model.isLoaded else { throw CocoaError(.fileReadCorruptFile) }
        try await body(model, session)
    }
}

/// Clips as "start-end" with "@speed" when sped up: short enough to compare whole cuts by eye.
extension RecordingClipTimeline {
    init(_ description: String) {
        self.init(segments: description.split(separator: " ").map { clip in
            let parts = clip.split(separator: "@"), range = parts[0].split(separator: "-")
            return RecordingClipSegment(
                sourceStart: Double(range[0])!, sourceEnd: Double(range[1])!, speed: parts.count > 1 ? Double(parts[1])! : 1
            )
        })
    }

    var summary: String {
        func number(_ value: Double) -> String { String(format: "%g", (value * 1000).rounded() / 1000) }
        return segments.map { clip in
            "\(number(clip.sourceStart))-\(number(clip.sourceEnd))" + (clip.speed == 1 ? "" : "@\(number(clip.speed))")
        }.joined(separator: " ")
    }
}
