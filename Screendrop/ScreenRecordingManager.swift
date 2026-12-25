//
//  ScreenRecordingManager.swift
//  Screendrop
//
//  Created by Codex on 01/05/26.
//
//  Recording engine invariants:
//  - A recording that has started is never silently discarded. Stream errors
//    (display reconfig, sleep, window closed, GPU reset) finalize and KEEP
//    the footage captured so far.
//  - The writer produces fragmented QuickTime movies, so even a hard crash
//    leaves a playable file up to the last fragment.
//  - Writer failures (disk full, encoder death) are detected on the write
//    path and surface immediately instead of impersonating a live recording.
//

import AppKit
import AVFoundation
@preconcurrency import CoreMedia
import Observation
import ScreenCaptureKit

enum ScreenRecordingState: Equatable {
    case idle
    case starting
    case recording
    case paused
    case finishing
}

struct ScreenRecordingSource {
    enum Kind {
        case fullscreen(SCDisplay)
        case window(SCWindow)
        case area(display: SCDisplay, rect: CGRect)
    }

    let kind: Kind

    /// Whether the desktop shows in this recording, so the desktop-icons
    /// cover applies. A window recording shows only its window.
    var coversDesktop: Bool {
        if case .window = kind { return false }
        return true
    }

    /// A window recording knows its app outright; a display or area falls
    /// back to the frontmost app's window on that display.
    var captureSource: CaptureSource? {
        switch kind {
        case .window(let window):
            guard let app = window.owningApplication else { return nil }
            let title = window.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            return CaptureSource(
                bundleIdentifier: app.bundleIdentifier.isEmpty ? nil : app.bundleIdentifier,
                appName: app.applicationName,
                windowTitle: title?.isEmpty == false ? title : nil
            )
        case .fullscreen(let display), .area(let display, _):
            return CaptureSourceProbe(tracksPointer: false).finish(.display(display.displayID))
        }
    }

    var displayID: CGDirectDisplayID? {
        switch kind {
        case .fullscreen(let display):
            display.displayID
        case .window:
            nil
        case .area(let display, _):
            display.displayID
        }
    }
}

private enum ScreenRecordingFinishAction: Equatable {
    case preview
    case discard
    case restart
    case terminate
}

/// What gets captured besides screen pixels, resolved from preferences at start.
nonisolated struct ScreenRecordingCaptureOptions: Sendable {
    var capturesSystemAudio = false
    var microphoneDeviceID: String?
    var cameraDeviceID: String?

    @MainActor
    static func fromPreferences() -> ScreenRecordingCaptureOptions {
        var options = ScreenRecordingCaptureOptions()
        options.capturesSystemAudio = ScreendropPreferences.recordingSystemAudio
        let micID = ScreendropPreferences.recordingMicrophoneDeviceID
        options.microphoneDeviceID = micID.isEmpty ? nil : micID
        let cameraID = ScreendropPreferences.recordingCameraDeviceID
        options.cameraDeviceID = cameraID.isEmpty ? nil : cameraID
        return options
    }
}

@MainActor
@Observable
final class ScreenRecordingManager {
    static let shared = ScreenRecordingManager()

    var state: ScreenRecordingState = .idle {
        didSet {
            if state == .idle, holdsDesktopCover {
                holdsDesktopCover = false
                DesktopIconsCover.shared.release()
            }
        }
    }
    /// Set before the cover is raised, so a start torn down mid-raise still
    /// releases it.
    @ObservationIgnored private var holdsDesktopCover = false
    var elapsedTime: TimeInterval = 0
    var errorMessage: String?
    var onFinishRecording: ((RecordingSession, CGDirectDisplayID?) -> Void)?

    private let capture = ScreenRecordingCapture()
    private let writer = RecordingMovieWriter(label: "com.screendrop.screen-recording.writer")
    private let pointerActivityRecorder = PointerActivityRecorder()
    private let keystrokeRecorder = RecordingKeystrokeRecorder()
    private var displayID: CGDirectDisplayID?
    private var session: RecordingSession?
    var activeSessionDirectoryURL: URL? { isActive ? session?.directoryURL : nil }
    private var manifest = CaptureManifest()
    /// When recording began, on the host clock, and the pauses since.
    private var startedUptime: TimeInterval?
    private var ledger = RecordingPauseLedger()
    /// A writer that failed before the recording was live reports it once,
    /// so it is held until there is a recording to stop.
    private var earlyWriterFailure: Error?
    private var timer: Timer?
    @ObservationIgnored private var checkpointTask: Task<Void, Never>?
    private var finishAction: ScreenRecordingFinishAction = .preview
    private var isStopping = false
    private var currentSource: ScreenRecordingSource?
    private var activityToken: NSObjectProtocol?
    private var terminationCompletion: ((RecordingSession?) -> Void)?

    var isActive: Bool {
        state != .idle
    }

    var formattedElapsedTime: String {
        let totalSeconds = max(0, Int(elapsedTime.rounded(.down)))
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }

    private init() {}

    func startRecording(source: ScreenRecordingSource) {
        guard state == .idle else { return }
        guard Self.ensureScreenCapturePermission() else { return }

        let targetDisplayID = source.displayID ?? ActiveDisplayResolver.activeDisplayID(preferPointer: true) ?? CGMainDisplayID()
        state = .starting
        errorMessage = nil
        displayID = targetDisplayID
        currentSource = source
        finishAction = .preview
        isStopping = false

        CaptureShelfPresenter.shared.setTargetDisplay(targetDisplayID)
        RecordingControlPresenter.shared.show(displayID: targetDisplayID)
        if case .area(let display, let rect) = source.kind {
            RecordingAreaHighlightPresenter.shared.show(display: display, rect: rect)
        }

        Task {
            var startedSession: RecordingSession?
            do {
                let requestedOptions = ScreenRecordingCaptureOptions.fromPreferences()
                let (options, inputWarnings) = await Self.resolveCaptureOptions(requestedOptions)
                guard state == .starting, !isStopping else { return }

                if !inputWarnings.isEmpty {
                    Self.presentInputWarnings(inputWarnings)
                }

                // The teleprompter session starts before the capture wires
                // its callbacks so the microphone tee below can capture the
                // engine once, without a main-actor hop per audio buffer.
                TeleprompterController.shared.beginRecordingSession(
                    displayID: targetDisplayID,
                    microphoneActive: options.microphoneDeviceID != nil
                )

                let session = try RecordingSessionStore.createSession()
                // Own the session as soon as it exists. Any failure after this
                // point must be able to remove or recover the directory.
                self.session = session
                startedSession = session
                // Up before the shareable content is read, so the filter can
                // keep the cover in a recording that leaves out Screendrop.
                if source.coversDesktop, !holdsDesktopCover {
                    holdsDesktopCover = true
                    await DesktopIconsCover.shared.raise()
                    guard isStarting(session: session) else { return }
                }
                let content = try await ScreenRecordingCapture.availableContent()
                guard isStarting(session: session) else { return }
                let target = try Self.captureTarget(for: source, content: content, options: options)

                var audioKinds: [ScreenRecordingAudioKind] = []
                if options.capturesSystemAudio { audioKinds.append(.system) }
                if options.microphoneDeviceID != nil { audioKinds.append(.microphone) }
                try writer.start(outputURL: session.screenURL, configuration: .init(
                    width: target.width,
                    height: target.height,
                    bitRate: max(20_000_000, target.width * target.height * 4),
                    expectedFrameRate: 60,
                    maxKeyFrameInterval: 60,
                    audioKinds: audioKinds
                ))

                capture.onVideoFrame = { [writer, pointerActivityRecorder] sampleBuffer in
                    pointerActivityRecorder.recordFrameGeometry(sampleBuffer)
                    writer.appendVideo(sampleBuffer)
                }
                let teleprompterEngine = TeleprompterController.shared.activeEngine
                capture.onAudioSample = { [writer] sampleBuffer, kind in
                    if kind == .microphone {
                        teleprompterEngine?.ingest(sampleBuffer)
                    }
                    writer.appendAudio(sampleBuffer, kind: kind)
                }
                capture.onError = { error in
                    Task { @MainActor in ScreenRecordingManager.shared.handleCaptureError(error) }
                }
                writer.onFailure = { error in
                    Task { @MainActor in ScreenRecordingManager.shared.handleWriterFailure(error) }
                }

                var cameraStarted = false
                if let cameraID = options.cameraDeviceID {
                    cameraStarted = await CameraRecordingManager.shared.start(
                        outputURL: session.cameraURL,
                        deviceID: cameraID,
                        displayID: targetDisplayID
                    )
                    guard isStarting(session: session) else {
                        await abandonSupersededStart(camera: cameraStarted)
                        return
                    }
                    if !cameraStarted {
                        Self.presentInputWarnings([
                            "The selected camera could not start. The screen and selected audio will still be recorded."
                        ])
                    }
                }

                // Input logging starts before the stream so the first frame's
                // ScreenCaptureKit geometry and the first pointer event share
                // one host-clock timeline. Pre-frame events are discarded when
                // the writer's first presentation timestamp becomes known.
                pointerActivityRecorder.start(
                    mapping: target.inputMapping,
                    tracksDynamicGeometry: target.tracksDynamicGeometry
                )
                keystrokeRecorder.start()

                // Camera setup and every permission prompt complete before the
                // screen stream begins, so setup UI is never baked into video.
                try await capture.startCapture(filter: target.filter, configuration: target.configuration)
                guard isStarting(session: session) else {
                    await abandonSupersededStart(camera: cameraStarted)
                    return
                }

                manifest = CaptureManifest()
                manifest.pixelWidth = target.width
                manifest.pixelHeight = target.height
                manifest.pixelScale = target.pointPixelScale
                manifest.sourceDisplayID = target.displayID
                manifest.pointerSynthesized = true
                manifest.pressEffectsBaked = false
                // Press feedback is a Studio-side choice now; the manifest
                // keeps the field so older builds still render the effects.
                manifest.pressEffectsEnabled = true
                manifest.includesSystemAudio = options.capturesSystemAudio
                manifest.includesMicrophone = options.microphoneDeviceID != nil
                manifest.source = source.captureSource
                if !cameraStarted {
                    manifest.cameraLeadIn = nil
                }

                startedUptime = RecordingPauseLedger.now
                ledger = RecordingPauseLedger()
                elapsedTime = 0
                state = .recording
                beginActivity()
                startTimer()
                startCheckpoints(for: session)
                if let earlyWriterFailure { handleWriterFailure(earlyWriterFailure) }
            } catch {
                // The user may have cancelled (and a new recording begun)
                // while this start was still in flight; that recording's
                // state is not ours to tear down.
                if let startedSession, !isStarting(session: startedSession) {
                    await abandonSupersededStart(camera: false)
                    return
                }
                await finishFailedStart(error: error)
            }
        }
    }

    /// A stop (Delete, a stream error, termination) can land while a slow
    /// step of `startRecording` is still awaiting. The stop path has already
    /// finalized by the time that step returns, so anything it brought up
    /// afterwards - the stream, the camera - would otherwise stay running
    /// with nobody owning it.
    private func abandonSupersededStart(camera: Bool) async {
        // A newer recording that is already live owns the shared capture.
        guard state == .idle || state == .finishing else { return }
        try? await capture.stopCapture()
        if camera {
            await CameraRecordingManager.shared.cancel()
        }
    }

    func stopRecording() {
        guard state == .recording || state == .paused else { return }
        finishAction = .preview
        stopCaptureAndFinish()
    }

    func pauseRecording() {
        guard state == .recording else { return }

        let uptime = RecordingPauseLedger.now
        ledger.pause(at: uptime)
        writer.pause(at: uptime)
        pointerActivityRecorder.pause(at: uptime)
        keystrokeRecorder.pause(at: uptime)
        CameraRecordingManager.shared.pause(at: uptime)
        TeleprompterController.shared.setPaused(true)
        state = .paused
        updateElapsedTime()
    }

    func resumeRecording() {
        guard state == .paused else { return }

        let uptime = RecordingPauseLedger.now
        ledger.resume(at: uptime)
        writer.resume(at: uptime)
        pointerActivityRecorder.resume(at: uptime)
        keystrokeRecorder.resume(at: uptime)
        CameraRecordingManager.shared.resume(at: uptime)
        TeleprompterController.shared.setPaused(false)
        state = .recording
        updateElapsedTime()
    }

    func restartRecording() {
        guard state == .recording || state == .paused else { return }
        finishAction = .restart
        stopCaptureAndFinish()
    }

    func deleteRecording() {
        guard state != .idle else {
            RecordingControlPresenter.shared.hide()
            RecordingAreaHighlightPresenter.shared.hide()
            return
        }

        finishAction = .discard
        stopCaptureAndFinish()
    }

    /// Start over from the bar: asks first, since it throws away everything
    /// recorded so far.
    func confirmRestartRecording() {
        confirmDestructive(
            message: "Start the recording over?",
            detail: "Everything recorded so far will be discarded.",
            button: "Start Over",
            action: restartRecording
        )
    }

    /// Discard from the bar: asks first, since the footage is deleted.
    func confirmDeleteRecording() {
        guard state == .recording || state == .paused else {
            deleteRecording()
            return
        }
        confirmDestructive(
            message: "Discard this recording?",
            detail: "The recording will be deleted without saving.",
            button: "Discard",
            action: deleteRecording
        )
    }

    /// Pauses while the question is up, so the dialog and the time spent
    /// answering it stay out of the video. Cancelling resumes.
    private func confirmDestructive(message: String, detail: String, button: String, action: () -> Void) {
        guard state == .recording || state == .paused else { return }
        let wasRecording = state == .recording
        if wasRecording { pauseRecording() }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        alert.informativeText = detail
        alert.addButton(withTitle: button).hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        PreviewWindowCaptureExclusion.shared.register(window: alert.window)
        let confirmed = alert.runModal() == .alertFirstButtonReturn

        // The recording may have ended on its own while the alert was up.
        guard state == .recording || state == .paused else { return }
        if confirmed {
            action()
        } else if wasRecording {
            resumeRecording()
        }
    }

    /// Finishes the active writer before AppKit allows the process to exit.
    /// The completion receives the preserved session so the app delegate can
    /// import it into history before replying to the termination request.
    func finishForTermination(completion: @escaping (RecordingSession?) -> Void) {
        guard state != .idle else {
            completion(nil)
            return
        }

        terminationCompletion = completion
        finishAction = .terminate
        stopCaptureAndFinish()
    }

    private func stopCaptureAndFinish() {
        guard !isStopping else { return }

        // Everything ends here: what the stream delivers while it winds down
        // (the Stop click's own animation, say) is not part of the video.
        let stoppedAt = RecordingPauseLedger.now
        isStopping = true
        state = .finishing
        timer?.invalidate()
        checkpointTask?.cancel()
        pointerActivityRecorder.stop()
        keystrokeRecorder.stop()

        let checkpoints = checkpointTask
        Task {
            do {
                try await capture.stopCapture()
            } catch {
                NSLog("[Screendrop] Stopping the screen capture failed: \(error)")
            }
            // One still being written would come back after it is removed.
            await checkpoints?.value

            let cameraResult = await CameraRecordingManager.shared.stop(at: stoppedAt)
            let result = await writer.finish(at: stoppedAt)
            finalizeSession(result: result, cameraResult: cameraResult)
        }
    }

    private func finalizeSession(result: RecordingMovieWriterResult, cameraResult: CameraRecordingResult?) {
        let action = finishAction
        let restartSource = currentSource
        let restartDisplayID = displayID
        let session = session
        let terminationCompletion = terminationCompletion
        var metadataWarnings: [String] = []

        if let session, result.fileIsUsable {
            manifest.duration = result.duration
            if let cameraResult, let sessionStart = result.sessionStartUptime {
                manifest.cameraLeadIn = ledger.movieTime(
                    for: cameraResult.firstFrameUptime, sessionStart: sessionStart
                )
                manifest.cameraWidth = cameraResult.pixelWidth
                manifest.cameraHeight = cameraResult.pixelHeight
            }
            if let sessionStart = result.sessionStartUptime {
                var capture = pointerActivityRecorder.finish(sessionStartUptime: sessionStart, duration: result.duration)
                (capture.keystrokes, capture.keyPresses) = keystrokeRecorder.finish(
                    sessionStartUptime: sessionStart,
                    duration: result.duration
                )
                do {
                    try session.writePointerCapture(capture)
                } catch {
                    NSLog("[Screendrop] Failed to save recording input timeline: \(error)")
                    metadataWarnings.append(
                        "The screen footage was saved, but its cursor and click data could not be saved."
                    )
                }
            } else {
                metadataWarnings.append(
                    "The screen footage was saved, but its cursor timeline could not be aligned to the video."
                )
            }
            do {
                try session.writeCaptureManifest(manifest)
                session.removeCheckpoint()
            } catch {
                NSLog("[Screendrop] Failed to save recording manifest: \(error)")
                metadataWarnings.append(
                    "The screen footage was saved, but some Studio metadata could not be saved."
                )
            }
        }

        cleanupAfterRecording()

        guard let session, result.fileIsUsable else {
            if let session {
                RecordingSessionStore.deleteSession(session)
            }
            // Started over before a frame arrived: nothing was lost.
            if action == .restart, let restartSource {
                startRecording(source: restartSource)
                return
            }
            RecordingControlPresenter.shared.hide()
            RecordingAreaHighlightPresenter.shared.hide()
            switch action {
            case .terminate:
                terminationCompletion?(nil)
            case .discard where errorMessage == nil:
                // Thrown away on purpose, so there is nothing to report.
                break
            case .preview, .discard, .restart:
                let message = result.error.map { "Recording failed: \($0.localizedDescription)" }
                    ?? errorMessage
                    ?? "Failed to finish recording."
                errorMessage = message
                Self.presentRecordingResultAlert(message: message, footageWasSaved: false)
            }
            return
        }

        if !metadataWarnings.isEmpty {
            let warning = metadataWarnings.joined(separator: "\n\n")
            errorMessage = [errorMessage, warning]
                .compactMap { $0 }
                .joined(separator: "\n\n")
        }

        if let error = result.error {
            // The writer hit trouble mid-flight but the fragmented file is
            // playable up to that point - deliver it instead of losing it.
            let warning = "Recording ended early (\(error.localizedDescription)). Everything captured so far was saved."
            errorMessage = [errorMessage, warning]
                .compactMap { $0 }
                .joined(separator: "\n\n")
        }

        switch action {
        case .preview:
            RecordingControlPresenter.shared.hide()
            RecordingAreaHighlightPresenter.shared.hide()
            if let errorMessage {
                Self.presentRecordingResultAlert(message: errorMessage, footageWasSaved: true)
            }
            onFinishRecording?(session, restartDisplayID)
        case .discard:
            RecordingSessionStore.deleteSession(session)
            RecordingControlPresenter.shared.hide()
            RecordingAreaHighlightPresenter.shared.hide()
        case .restart:
            RecordingSessionStore.deleteSession(session)
            if let restartSource {
                startRecording(source: restartSource)
            }
        case .terminate:
            RecordingControlPresenter.shared.hide()
            RecordingAreaHighlightPresenter.shared.hide()
            terminationCompletion?(session)
        }
    }

    /// The stream died underneath us (display reconfiguration, sleep, the
    /// captured window closing, permission revocation...). Whatever the
    /// cause, the footage already on disk is the user's work: finalize and
    /// keep it. Discarding here is how recordings used to vanish.
    private func handleCaptureError(_ error: Error) {
        guard state == .recording || state == .paused || state == .starting else { return }

        if state == .starting {
            errorMessage = "Screen recording failed to start: \(error.localizedDescription)"
            finishAction = .discard
        } else {
            errorMessage = "Recording stopped (\(error.localizedDescription)). Everything captured so far was saved."
            finishAction = .preview
        }
        stopCaptureAndFinish()
    }

    private func handleWriterFailure(_ error: Error) {
        if state == .starting, !isStopping { earlyWriterFailure = error }
        guard state == .recording || state == .paused else { return }

        errorMessage = "Recording stopped (\(error.localizedDescription)). Everything captured so far was saved."
        finishAction = .preview
        terminationCompletion = nil
        stopCaptureAndFinish()
    }

    private func finishFailedStart(error: Error) async {
        guard !isStopping else { return }
        isStopping = true
        try? await capture.stopCapture()
        await writer.cancel()
        await CameraRecordingManager.shared.cancel()
        pointerActivityRecorder.stop()
        if let session {
            RecordingSessionStore.deleteSession(session)
        }
        cleanupAfterRecording()
        errorMessage = "Failed to start screen recording: \(error.localizedDescription)"
        RecordingControlPresenter.shared.hide()
        RecordingAreaHighlightPresenter.shared.hide()
        Self.presentStartFailureAlert(error: error)
    }

    private func isStarting(session: RecordingSession) -> Bool {
        state == .starting && !isStopping && self.session == session
    }

    /// Resolves stale devices and TCC before creating writers or starting any
    /// stream. Optional inputs downgrade visibly instead of poisoning the
    /// irreplaceable screen recording when access is denied.
    private static func resolveCaptureOptions(
        _ requested: ScreenRecordingCaptureOptions
    ) async -> (ScreenRecordingCaptureOptions, [String]) {
        var resolved = requested
        var warnings: [String] = []

        if let microphoneID = requested.microphoneDeviceID {
            if RecordingDeviceCatalog.microphone(withID: microphoneID) == nil {
                resolved.microphoneDeviceID = nil
                ScreendropPreferences.recordingMicrophoneDeviceID = ""
                warnings.append("The selected microphone is no longer available, so it was turned off.")
            } else if !(await RecordingInputAuthorization.requestAccess(for: .microphone)) {
                resolved.microphoneDeviceID = nil
                ScreendropPreferences.recordingMicrophoneDeviceID = ""
                warnings.append("Microphone access is not allowed, so this recording will not include narration.")
            }
        }

        if let cameraID = requested.cameraDeviceID {
            if RecordingDeviceCatalog.camera(withID: cameraID) == nil {
                resolved.cameraDeviceID = nil
                ScreendropPreferences.recordingCameraDeviceID = ""
                warnings.append("The selected camera is no longer available, so it was turned off.")
            } else if !(await RecordingInputAuthorization.requestAccess(for: .camera)) {
                resolved.cameraDeviceID = nil
                ScreendropPreferences.recordingCameraDeviceID = ""
                warnings.append("Camera access is not allowed, so this recording will not include a camera bubble.")
            }
        }

        return (resolved, warnings)
    }

    private static func presentInputWarnings(_ warnings: [String]) {
        guard !warnings.isEmpty else { return }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Some recording inputs are unavailable"
        alert.informativeText = warnings.joined(separator: "\n\n")
        alert.addButton(withTitle: "Continue")
        alert.runModal()
    }

    private static func presentRecordingResultAlert(message: String, footageWasSaved: Bool) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = footageWasSaved ? .informational : .critical
        alert.messageText = footageWasSaved
            ? "The recording ended early, but your footage was saved"
            : "The recording could not be saved"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    /// Screen-recording TCC must be granted before SCStream will start; a
    /// missing grant otherwise fails with a silent -3801. Trigger the system
    /// prompt on first use and route the user to System Settings after that
    /// (macOS only shows the prompt once per app).
    private static func ensureScreenCapturePermission() -> Bool {
        if CGPreflightScreenCaptureAccess() {
            return true
        }
        if CGRequestScreenCaptureAccess() {
            return true
        }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Screen Recording permission needed"
        alert.informativeText = """
        Screendrop can't record until it's allowed under Privacy & Security > \
        Screen & System Audio Recording. After turning it on, quit and reopen \
        Screendrop - macOS applies the permission on relaunch.
        """
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
        return false
    }

    /// A recording that never started produced no file, so silence here reads
    /// as "the button does nothing" - say what went wrong instead.
    private static func presentStartFailureAlert(error: Error) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Couldn't start the recording"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    /// Keeps App Nap, automatic termination, and idle sleep from stalling or
    /// killing a long recording running from an accessory (menu bar) app.
    private func beginActivity() {
        endActivity()
        activityToken = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled],
            reason: "Screen recording in progress"
        )
    }

    private func endActivity() {
        if let activityToken {
            ProcessInfo.processInfo.endActivity(activityToken)
        }
        activityToken = nil
    }

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in
            Task { @MainActor in
                ScreenRecordingManager.shared.updateElapsedTime()
            }
        }
    }

    /// Saves what only exists in memory every so often, so an interrupted
    /// recording comes back with its pointer, clicks and camera timing.
    private func startCheckpoints(for session: RecordingSession) {
        checkpointTask?.cancel()
        checkpointTask = Task { [weak self] in
            var pause = Duration.seconds(5)
            while !Task.isCancelled {
                try? await Task.sleep(for: pause)
                guard !Task.isCancelled, let self, self.session == session else { return }
                let clock = ContinuousClock()
                let start = clock.now
                await self.writeCheckpoint(for: session)
                // A long recording has more to save; keep it a small share of the work.
                pause = max(.seconds(10), (clock.now - start) * 50)
            }
        }
    }

    private func writeCheckpoint(for session: RecordingSession) async {
        guard let sessionStart = await writer.firstFrameUptime() else { return }
        let cameraStart = await CameraRecordingManager.shared.firstFrameUptime()
        guard !Task.isCancelled, self.session == session else { return }

        let duration = max(0, ledger.movieTime(for: RecordingPauseLedger.now, sessionStart: sessionStart))
        var manifest = manifest
        manifest.duration = duration
        manifest.cameraLeadIn = cameraStart.map { ledger.movieTime(for: $0, sessionStart: sessionStart) }
        let activity = pointerActivityRecorder.snapshot()
        let keys = keystrokeRecorder.captured(sessionStartUptime: sessionStart, duration: duration)

        await Task.detached(priority: .utility) { [manifest] in
            var input = activity.capture(sessionStartUptime: sessionStart, duration: duration)
            (input.keystrokes, input.keyPresses) = keys
            do {
                try session.writeCheckpoint(RecordingCheckpoint(manifest: manifest, input: input))
            } catch {
                NSLog("[Screendrop] Could not save a recording checkpoint: \(error)")
            }
        }.value
    }

    private func updateElapsedTime() {
        elapsedTime = startedUptime.map {
            max(0, ledger.movieTime(for: RecordingPauseLedger.now, sessionStart: $0))
        } ?? 0
    }

    private func cleanupAfterRecording() {
        timer?.invalidate()
        timer = nil
        checkpointTask?.cancel()
        checkpointTask = nil
        capture.onVideoFrame = nil
        capture.onAudioSample = nil
        capture.onError = nil
        writer.onFailure = nil
        pointerActivityRecorder.stop()
        keystrokeRecorder.stop()
        TeleprompterController.shared.endRecordingSession()
        endActivity()
        session = nil
        displayID = nil
        currentSource = nil
        startedUptime = nil
        ledger = RecordingPauseLedger()
        earlyWriterFailure = nil
        finishAction = .preview
        isStopping = false
        state = .idle
    }

    private static func captureTarget(
        for source: ScreenRecordingSource,
        content: SCShareableContent,
        options: ScreenRecordingCaptureOptions
    ) throws -> ScreenRecordingCaptureTarget {
        let filter: SCContentFilter
        let sourceSize: CGSize
        var sourceRect: CGRect?
        let captureRect: CGRect
        let displayID: CGDirectDisplayID?
        let tracksDynamicGeometry: Bool
        let includesAppWindows = PreviewWindowCaptureExclusion.includesAppWindowsInCaptures

        switch source.kind {
        case .fullscreen(let display):
            let freshDisplay = content.displays.first(where: { $0.displayID == display.displayID }) ?? display
            filter = ScreenRecordingCapture.displayFilter(
                display: freshDisplay,
                content: content,
                includesAppWindows: includesAppWindows,
                keepingWindowIDs: DesktopIconsCover.shared.windowIDs
            )
            sourceSize = CGSize(width: freshDisplay.width, height: freshDisplay.height)
            // Input mapping rects are always Quartz top-left, the space
            // SCDisplay.frame, SCWindow.frame, and CGEvent locations already
            // share. Only the area selection, which arrives from AppKit, is
            // converted - and exactly once, here rather than at normalization.
            let bounds = CGDisplayBounds(freshDisplay.displayID)
            captureRect = bounds.isEmpty ? freshDisplay.frame : bounds
            displayID = freshDisplay.displayID
            tracksDynamicGeometry = false
        case .window(let window):
            let freshWindow = content.windows.first(where: { $0.windowID == window.windowID }) ?? window
            filter = SCContentFilter(desktopIndependentWindow: freshWindow)
            sourceSize = freshWindow.frame.size
            // Already Quartz top-left. Per-frame `screenRect` supersedes this
            // as soon as the first frame lands; it only covers events that
            // beat the stream's first frame.
            captureRect = freshWindow.frame
            displayID = nil
            tracksDynamicGeometry = true
        case .area(let display, let rect):
            let freshDisplay = content.displays.first(where: { $0.displayID == display.displayID }) ?? display
            filter = ScreenRecordingCapture.displayFilter(
                display: freshDisplay,
                content: content,
                includesAppWindows: includesAppWindows,
                keepingWindowIDs: DesktopIconsCover.shared.windowIDs
            )
            let mappedSourceRect = Self.sourceRect(
                forAppKitSelectionRect: rect,
                screenFrame: ActiveDisplayResolver.screen(for: freshDisplay.displayID)?.frame,
                contentRect: filter.contentRect
            )
            sourceRect = mappedSourceRect
            sourceSize = mappedSourceRect.size
            captureRect = Self.quartzRect(fromAppKitRect: rect)
            displayID = freshDisplay.displayID
            tracksDynamicGeometry = false
        }

        let scaleFactor = max(1, CGFloat(filter.pointPixelScale))
        let width = max(2, Int((sourceSize.width * scaleFactor).rounded(.toNearestOrAwayFromZero)))
        let height = max(2, Int((sourceSize.height * scaleFactor).rounded(.toNearestOrAwayFromZero)))
        let configuration = ScreenRecordingCapture.buildConfiguration(
            width: width,
            height: height,
            sourceRect: sourceRect,
            options: options
        )
        let inputMapping = RecordingInputMapping(
            captureRect: captureRect,
            pixelWidth: width,
            pixelHeight: height
        )
        return ScreenRecordingCaptureTarget(
            filter: filter,
            configuration: configuration,
            width: width,
            height: height,
            displayID: displayID,
            pointPixelScale: Double(scaleFactor),
            tracksDynamicGeometry: tracksDynamicGeometry,
            inputMapping: inputMapping
        )
    }

    /// AppKit's global space has its origin at the main display's bottom-left
    /// with Y growing upward; Quartz's has it at the top-left growing downward.
    /// Flipping about the main display's height converts between them, and
    /// stays correct for displays placed above or beside the main one.
    private static func quartzRect(fromAppKitRect rect: CGRect) -> CGRect {
        let mainDisplayHeight = CGDisplayBounds(CGMainDisplayID()).height
        return CGRect(
            x: rect.minX,
            y: mainDisplayHeight - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }

    private static func sourceRect(
        forAppKitSelectionRect selectionRect: CGRect,
        screenFrame: CGRect?,
        contentRect: CGRect
    ) -> CGRect {
        guard let screenFrame,
              screenFrame.width > 0,
              screenFrame.height > 0,
              contentRect.width > 0,
              contentRect.height > 0 else {
            return clamped(selectionRect, to: contentRect)
        }

        let minLocalX = min(max(selectionRect.minX - screenFrame.minX, 0), screenFrame.width)
        let maxLocalX = min(max(selectionRect.maxX - screenFrame.minX, 0), screenFrame.width)
        let minLocalY = min(max(selectionRect.minY - screenFrame.minY, 0), screenFrame.height)
        let maxLocalY = min(max(selectionRect.maxY - screenFrame.minY, 0), screenFrame.height)

        let scaleX = contentRect.width / screenFrame.width
        let scaleY = contentRect.height / screenFrame.height
        let sourceX = contentRect.minX + minLocalX * scaleX
        let sourceY = contentRect.minY + (screenFrame.height - maxLocalY) * scaleY
        let sourceWidth = max(1, (maxLocalX - minLocalX) * scaleX)
        let sourceHeight = max(1, (maxLocalY - minLocalY) * scaleY)

        return clamped(
            CGRect(x: sourceX, y: sourceY, width: sourceWidth, height: sourceHeight),
            to: contentRect
        )
    }

    private static func clamped(_ rect: CGRect, to bounds: CGRect) -> CGRect {
        guard bounds.width > 0, bounds.height > 0 else {
            return .zero
        }

        let width = min(max(rect.width, 1), bounds.width)
        let height = min(max(rect.height, 1), bounds.height)
        let minX = min(max(rect.minX, bounds.minX), bounds.maxX - width)
        let minY = min(max(rect.minY, bounds.minY), bounds.maxY - height)
        let maxX = minX + width
        let maxY = minY + height

        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

private struct ScreenRecordingCaptureTarget {
    let filter: SCContentFilter
    let configuration: SCStreamConfiguration
    let width: Int
    let height: Int
    let displayID: CGDirectDisplayID?
    let pointPixelScale: Double
    let tracksDynamicGeometry: Bool
    let inputMapping: RecordingInputMapping
}

nonisolated final class ScreenRecordingCapture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let videoQueue = DispatchQueue(label: "com.screendrop.screen-recording.video", qos: .userInteractive)
    private let audioQueue = DispatchQueue(label: "com.screendrop.screen-recording.audio", qos: .userInteractive)

    /// The stream and callbacks are set from the main actor but read on the
    /// stream's sample queues, so every access goes through this lock.
    private struct State {
        /// The only stream whose samples count, from before it starts.
        var stream: SCStream?
        var onVideoFrame: ((CMSampleBuffer) -> Void)?
        var onAudioSample: ((CMSampleBuffer, ScreenRecordingAudioKind) -> Void)?
        var onError: (@Sendable (Error) -> Void)?
    }
    private let lock = NSLock()
    private var state = State()

    var onVideoFrame: ((CMSampleBuffer) -> Void)? {
        get { lock.withLock { state.onVideoFrame } }
        set { lock.withLock { state.onVideoFrame = newValue } }
    }

    var onAudioSample: ((CMSampleBuffer, ScreenRecordingAudioKind) -> Void)? {
        get { lock.withLock { state.onAudioSample } }
        set { lock.withLock { state.onAudioSample = newValue } }
    }

    var onError: (@Sendable (Error) -> Void)? {
        get { lock.withLock { state.onError } }
        set { lock.withLock { state.onError = newValue } }
    }

    static func availableContent() async throws -> SCShareableContent {
        try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    }

    /// Throws `CancellationError`, leaving nothing running, when a stop or
    /// another start landed while this stream was still coming up.
    func startCapture(filter: SCContentFilter, configuration: SCStreamConfiguration) async throws {
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: videoQueue)
        if configuration.capturesAudio {
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
        }
        if configuration.captureMicrophone {
            try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: audioQueue)
        }
        lock.withLock { state.stream = stream }
        do {
            try await stream.startCapture()
        } catch {
            lock.withLock { if state.stream === stream { state.stream = nil } }
            throw error
        }
        guard isCurrent(stream) else {
            try? await stream.stopCapture()
            throw CancellationError()
        }
    }

    func stopCapture() async throws {
        let stream = lock.withLock {
            defer { state.stream = nil }
            return state.stream
        }
        try await stream?.stopCapture()
    }

    private func isCurrent(_ stream: SCStream) -> Bool {
        lock.withLock { state.stream === stream }
    }

    static func displayFilter(
        display: SCDisplay,
        content: SCShareableContent,
        includesAppWindows: Bool,
        keepingWindowIDs coverIDs: Set<CGWindowID> = []
    ) -> SCContentFilter {
        let excludedApps = includesAppWindows
            ? []
            : content.applications.filter { application in
                application.bundleIdentifier == Bundle.main.bundleIdentifier
            }
        // The desktop-icons cover is Screendrop's, but it stands in for the
        // desktop, so it stays in when Screendrop's windows are left out.
        let keptWindows = excludedApps.isEmpty || coverIDs.isEmpty
            ? []
            : content.windows.filter { coverIDs.contains($0.windowID) }

        return SCContentFilter(
            display: display,
            excludingApplications: excludedApps,
            exceptingWindows: keptWindows
        )
    }

    static func buildConfiguration(
        width: Int,
        height: Int,
        sourceRect: CGRect?,
        options: ScreenRecordingCaptureOptions
    ) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.width = width
        configuration.height = height
        if let sourceRect {
            configuration.sourceRect = sourceRect
        }
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        // The writer holds on to the newest frame, and the encoder to a few
        // more; the stream needs three free to keep its rate.
        configuration.queueDepth = 6
        // The OS cursor stays out of the pixels; its position is logged to
        // input.json and Studio/exports draw a synthetic, smoothed pointer
        // instead (see RecordingPointerTimeline).
        configuration.showsCursor = false
        configuration.showMouseClicks = false
        configuration.capturesAudio = options.capturesSystemAudio
        if options.capturesSystemAudio {
            configuration.excludesCurrentProcessAudio = true
        }
        configuration.captureMicrophone = options.microphoneDeviceID != nil
        if let microphoneDeviceID = options.microphoneDeviceID {
            configuration.microphoneCaptureDeviceID = microphoneDeviceID
        }
        return configuration
    }

    nonisolated func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard CMSampleBufferDataIsReady(sampleBuffer), isCurrent(stream) else { return }

        switch type {
        case .screen:
            if let status = Self.frameStatus(for: sampleBuffer),
               status == .blank || status == .suspended || status == .stopped {
                return
            }
            onVideoFrame?(sampleBuffer)
        case .audio:
            onAudioSample?(sampleBuffer, .system)
        case .microphone:
            onAudioSample?(sampleBuffer, .microphone)
        @unknown default:
            break
        }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        // A stream that was already let go has nothing left to report.
        guard isCurrent(stream) else { return }
        onError?(error)
    }

    private static func frameStatus(for sampleBuffer: CMSampleBuffer) -> SCFrameStatus? {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(
            sampleBuffer,
            createIfNecessary: false
        ) as? [[SCStreamFrameInfo: Any]],
              let rawValue = attachments.first?[SCStreamFrameInfo.status] as? Int else {
            return nil
        }

        return SCFrameStatus(rawValue: rawValue)
    }
}
