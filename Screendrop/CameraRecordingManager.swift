//
//  CameraRecordingManager.swift
//  Screendrop
//
//  Captures the webcam alongside a screen recording. The camera is written
//  to its own camera.mov inside the recording session (never burned into
//  the screen video) so the studio editor can restyle, reposition, or drop
//  the bubble in post. A floating circular preview shows the user what the
//  camera sees while recording; the preview panel is excluded from capture.
//
//  Sync: AVCaptureSession stamps buffers with the same host clock
//  ScreenCaptureKit uses, so the first camera frame's PTS minus the screen
//  writer's session start gives an exact timeline offset for the editor.
//

import AppKit
@preconcurrency import AVFoundation
@preconcurrency import CoreMedia
import Observation

nonisolated struct CameraRecordingResult: Sendable {
    /// Host-clock seconds of the first written camera frame.
    let firstFrameUptime: TimeInterval
    let pixelWidth: Int
    let pixelHeight: Int
}

nonisolated enum RecordingDeviceCatalog {
    static func cameras() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video,
            position: .unspecified
        ).devices
    }

    static func microphones() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone],
            mediaType: .audio,
            position: .unspecified
        ).devices.filter { !hiddenMicrophoneNames.contains($0.localizedName) }
    }

    /// Virtual devices that are never a voice to record: Zoom's loopback
    /// carries the meeting's audio, not a microphone.
    private static let hiddenMicrophoneNames: Set<String> = ["ZoomAudioDevice", "Zoom Audio Device"]

    static func camera(withID uniqueID: String) -> AVCaptureDevice? {
        guard !uniqueID.isEmpty else { return nil }
        return cameras().first { $0.uniqueID == uniqueID }
    }

    static func microphone(withID uniqueID: String) -> AVCaptureDevice? {
        guard !uniqueID.isEmpty else { return nil }
        return microphones().first { $0.uniqueID == uniqueID }
    }
}

@MainActor
final class CameraRecordingManager {
    static let shared = CameraRecordingManager()

    private let engine = CameraCaptureEngine()
    private var previewPanel: NSPanel?
    private var activePreviewDisplayID: CGDirectDisplayID?
    private(set) var isRunning = false
    /// True once frames are actually being written to a `camera.mov`, as
    /// opposed to just warming the sensor for the floating preview.
    private(set) var isWriting = false
    private var activeDeviceID: String?
    /// The one in-flight session start. Overlapping `startPreview` calls wait
    /// for it instead of adding a second input to the same capture session.
    private var startTask: Task<Bool, Never>?
    /// Bumped whenever a stop or cancel must outrun an in-flight start; a
    /// start that finds it changed tears down whatever it brought up.
    private var generation = 0
    /// True while `start(outputURL:...)` is bringing the camera up for a
    /// recording, as opposed to a picker-owned warm preview.
    private var isStartingRecording = false

    private init() {}

    /// Starts the capture session and shows the floating preview, without
    /// writing anything to disk yet. Call this as soon as the camera is
    /// enabled in the pre-record picker (or whenever it's re-shown with the
    /// camera already on) so the sensor's exposure/white-balance ramp - the
    /// visible fade-in macOS shows whenever a capture session starts cold -
    /// finishes before "Start Recording", instead of showing up live and at
    /// the start of the recorded footage.
    @discardableResult
    func startPreview(deviceID: String, displayID: CGDirectDisplayID?) async -> Bool {
        while true {
            while let inflight = startTask {
                _ = await inflight.value
            }
            guard !isWriting else { return true }
            guard isRunning else { break }
            if activeDeviceID == deviceID {
                showPreview(displayID: displayID)
                return true
            }
            await teardownPreview()
        }
        guard RecordingDeviceCatalog.camera(withID: deviceID) != nil else { return false }

        let startGeneration = generation
        let task = Task { [self] () -> Bool in
            let started = await bringUpSession(
                deviceID: deviceID,
                displayID: displayID,
                generation: startGeneration
            )
            startTask = nil
            return started
        }
        startTask = task
        return await task.value
    }

    private func bringUpSession(
        deviceID: String,
        displayID: CGDirectDisplayID?,
        generation startGeneration: Int
    ) async -> Bool {
        let authorized = await AVCaptureDevice.requestAccess(for: .video)
        guard authorized, startGeneration == generation else { return false }

        do {
            try await engine.startSession(deviceID: deviceID)
        } catch {
            NSLog("[Screendrop] Camera preview failed to start: \(error)")
            return false
        }

        guard startGeneration == generation else {
            // Stopped or cancelled while the session was coming up.
            await engine.stopSessionOnly()
            return false
        }

        isRunning = true
        activeDeviceID = deviceID
        showPreview(displayID: displayID)
        return true
    }

    /// Tears down a warm preview that never turned into a recording - the
    /// camera was toggled off, or the pre-record picker was dismissed
    /// without starting. No-op while an actual recording is using the camera.
    func stopPreview() async {
        if let inflight = startTask, !isWriting {
            generation += 1
            _ = await inflight.value
        }
        guard isRunning, !isWriting else { return }
        await teardownPreview()
    }

    private func teardownPreview() async {
        isRunning = false
        activeDeviceID = nil
        hidePreview()
        await engine.stopSessionOnly()
    }

    /// Starts writing camera frames to `outputURL`. Reuses an already-warm
    /// preview session for the same device when one is running - so
    /// recording never re-triggers the startup ramp - otherwise it starts a
    /// fresh session (e.g. a recording started without the picker bar).
    /// Returns false (without throwing) when the camera can't start -
    /// a missing device or denied permission should never abort the
    /// screen recording itself.
    func start(outputURL: URL, deviceID: String, displayID: CGDirectDisplayID?) async -> Bool {
        guard !isWriting else { return true }

        isStartingRecording = true
        defer { isStartingRecording = false }
        let startGeneration = generation

        if !isRunning || activeDeviceID != deviceID {
            guard await startPreview(deviceID: deviceID, displayID: displayID) else { return false }
        } else {
            showPreview(displayID: displayID)
        }
        // A stop or cancel that landed meanwhile has already torn the camera down.
        guard startGeneration == generation else { return false }

        do {
            try await engine.beginWriting(outputURL: outputURL)
        } catch {
            NSLog("[Screendrop] Camera recording failed to start: \(error)")
            await teardownPreview()
            return false
        }

        guard startGeneration == generation else {
            // Stopped while the writer was being set up; discard it unless a
            // newer owner has taken the engine over.
            if !isRunning, !isWriting, startTask == nil {
                await engine.cancel()
            }
            return false
        }

        isWriting = true
        return true
    }

    func pause(at uptime: TimeInterval) {
        guard isWriting else { return }
        engine.pause(at: uptime)
    }

    func resume(at uptime: TimeInterval) {
        guard isWriting else { return }
        engine.resume(at: uptime)
    }

    /// Host-clock seconds of the first written camera frame, while recording.
    func firstFrameUptime() async -> TimeInterval? {
        guard isWriting else { return nil }
        return await engine.firstFrameUptime()
    }

    func stop(at uptime: TimeInterval) async -> CameraRecordingResult? {
        guard isWriting else {
            // A stop that lands while the recording is still bringing the
            // camera up must not leave it running. A picker's warm preview
            // (no recording involved) is left alone.
            if isStartingRecording {
                await cancel()
            }
            return nil
        }
        isRunning = false
        isWriting = false
        activeDeviceID = nil
        hidePreview()
        return await engine.finish(at: uptime)
    }

    func cancel() async {
        if isStartingRecording {
            generation += 1
            if let inflight = startTask {
                _ = await inflight.value
            }
        }
        guard isRunning else { return }
        isRunning = false
        isWriting = false
        activeDeviceID = nil
        hidePreview()
        await engine.cancel()
    }

    private func showPreview(displayID: CGDirectDisplayID?) {
        // Already showing in the right place: the session (and its exposure)
        // is untouched, so recreating the panel here would only cost a
        // pointless layer swap.
        if previewPanel != nil, activePreviewDisplayID == displayID {
            return
        }
        hidePreview()

        let diameter: CGFloat = 160
        let screen = ActiveDisplayResolver.screen(for: displayID) ?? NSScreen.main
        let visibleFrame = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 800, height: 600)
        let origin = CGPoint(
            x: visibleFrame.maxX - diameter - 24,
            y: visibleFrame.minY + 24
        )

        let panel = NSPanel(
            contentRect: CGRect(origin: origin, size: CGSize(width: diameter, height: diameter)),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true
        PreviewWindowCaptureExclusion.shared.register(window: panel)

        let container = NSView(frame: CGRect(origin: .zero, size: CGSize(width: diameter, height: diameter)))
        container.wantsLayer = true
        container.layer?.cornerRadius = diameter / 2
        container.layer?.masksToBounds = true
        container.layer?.backgroundColor = NSColor.black.cgColor
        container.layer?.borderColor = NSColor.white.withAlphaComponent(0.35).cgColor
        container.layer?.borderWidth = 1

        let previewLayer = engine.makePreviewLayer()
        previewLayer.frame = container.bounds
        previewLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        previewLayer.videoGravity = .resizeAspectFill
        container.layer?.addSublayer(previewLayer)

        panel.contentView = container
        panel.orderFrontRegardless()
        previewPanel = panel
        activePreviewDisplayID = displayID
    }

    private func hidePreview() {
        previewPanel?.orderOut(nil)
        previewPanel = nil
        activePreviewDisplayID = nil
    }
}

// MARK: - Capture engine

nonisolated private final class CameraCaptureEngine: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.screendrop.camera.session", qos: .userInitiated)
    private let videoQueue = DispatchQueue(label: "com.screendrop.camera.video", qos: .userInitiated)
    private let writer = RecordingMovieWriter(label: "com.screendrop.camera.writer")
    /// The size being written, for the manifest. Touched on `sessionQueue`.
    private var writtenSize: (width: Int, height: Int) = (0, 0)
    private var input: AVCaptureDeviceInput?
    private var output: AVCaptureVideoDataOutput?
    private var activeDevice: AVCaptureDevice?

    /// Starts the capture session only - no movie is written yet. Frames
    /// reach `captureOutput` immediately (for the live preview layer), but
    /// the movie writer ignores them until `beginWriting` has run.
    func startSession(deviceID: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            sessionQueue.async { [self] in
                do {
                    guard let device = RecordingDeviceCatalog.camera(withID: deviceID) else {
                        throw CocoaError(.featureUnsupported)
                    }
                    try configureSession(device: device)
                    activeDevice = device
                    session.startRunning()
                    continuation.resume()
                } catch {
                    teardownSession()
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Sets up the movie writer for the already-running session so its
    /// frames start landing on disk.
    func beginWriting(outputURL: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            sessionQueue.async { [self] in
                guard let activeDevice else {
                    continuation.resume(throwing: CocoaError(.fileWriteUnknown))
                    return
                }
                do {
                    let dimensions = CMVideoFormatDescriptionGetDimensions(activeDevice.activeFormat.formatDescription)
                    let (width, height) = (Int(dimensions.width), Int(dimensions.height))
                    try writer.start(outputURL: outputURL, configuration: .init(
                        width: width,
                        height: height,
                        bitRate: max(6_000_000, width * height * 6),
                        expectedFrameRate: 30
                    ))
                    writtenSize = (width, height)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func pause(at uptime: TimeInterval) {
        writer.pause(at: uptime)
    }

    func resume(at uptime: TimeInterval) {
        writer.resume(at: uptime)
    }

    func firstFrameUptime() async -> TimeInterval? {
        await writer.firstFrameUptime()
    }

    /// Nil, with no movie left behind, when the camera never produced
    /// anything playable. One that failed partway keeps what it wrote.
    func finish(at uptime: TimeInterval) async -> CameraRecordingResult? {
        await stopSession()
        let size = sessionQueue.sync { writtenSize }
        let result = await writer.finish(at: uptime)
        if let error = result.error {
            NSLog("[Screendrop] Camera recording stopped writing: \(error)")
        }
        guard result.fileIsUsable, let firstFrame = result.sessionStartUptime else {
            if let url = result.url { try? FileManager.default.removeItem(at: url) }
            return nil
        }
        return CameraRecordingResult(firstFrameUptime: firstFrame, pixelWidth: size.width, pixelHeight: size.height)
    }

    func cancel() async {
        await stopSession()
        await writer.cancel()
    }

    /// Tears the session down without ever having written a movie - the
    /// warm preview was toggled off or dismissed before recording began.
    func stopSessionOnly() async {
        await stopSession()
    }

    func makePreviewLayer() -> AVCaptureVideoPreviewLayer {
        let layer = AVCaptureVideoPreviewLayer(session: session)
        if let connection = layer.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = true
        }
        return layer
    }

    private func configureSession(device: AVCaptureDevice) throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }

        if session.canSetSessionPreset(.hd1280x720) {
            session.sessionPreset = .hd1280x720
        } else {
            session.sessionPreset = .high
        }

        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else {
            throw CocoaError(.featureUnsupported)
        }
        session.addInput(input)
        self.input = input

        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: videoQueue)
        guard session.canAddOutput(output) else {
            throw CocoaError(.featureUnsupported)
        }
        session.addOutput(output)
        self.output = output

        // Mirror the recorded video so it matches the on-screen preview -
        // the FaceTime convention users expect from a talking-head bubble.
        if let connection = output.connection(with: .video), connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = true
        }
    }

    private func stopSession() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            sessionQueue.async { [self] in
                teardownSession()
                continuation.resume()
            }
        }
    }

    private func teardownSession() {
        if session.isRunning {
            session.stopRunning()
        }
        session.beginConfiguration()
        if let input {
            session.removeInput(input)
        }
        if let output {
            session.removeOutput(output)
        }
        session.commitConfiguration()
        input = nil
        output = nil
        activeDevice = nil
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        writer.appendVideo(sampleBuffer)
    }
}
