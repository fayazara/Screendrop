//
//  CaptureCoordinator.swift
//  Screendrop
//
//  Created by Fayaz Ahmed Aralikatti on 26/04/26.
//

import AppKit
import OSLog
import ScreenCaptureKit
import SwiftUI

/// What a Capture Text run produced. `cancelled` and `noTextFound` look the
/// same to a caller handed a plain optional, but a Shortcut needs to tell the
/// user which one happened.
enum CaptureTextOutcome {
    case cancelled
    case noTextFound
    case copied(String)
}

/// Single long-lived coordinator that manages the capture → preview flow.
@Observable
final class CaptureCoordinator {
    
    static let shared = CaptureCoordinator()
    private static let logger = Logger(subsystem: "com.fayazahmed.Screendrop", category: "Capture")
    
    /// Set by the App to open the preview window. Returns the URL the
    /// capture was imported to in history, so awaitable capture callers
    /// (App Intents) can hand the finished file to their result.
    var onShowPreview: ((URL, CGDirectDisplayID?, CaptureSource?, CapturedPointer?) -> URL)?
    
    private init() {}
    
    // MARK: - Capture Actions

    func captureFullscreen() {
        Task { await performCaptureFullscreen() }
    }

    func captureWindow() {
        Task { await performCaptureWindow() }
    }

    func captureArea() {
        Task { await performCaptureArea() }
    }

    func captureText() {
        Task { await performCaptureText() }
    }

    func capturePreviousArea() {
        Task { await performCapturePreviousArea() }
    }

    // MARK: - Awaitable Capture Actions

    /// Awaitable variants for callers (App Intents / Shortcuts) that need the
    /// resulting file back to hand off to a following action. Both routes
    /// funnel through the same finish-capture path as the hotkey/menu bar
    /// triggers, so history import, sound, and preview behavior stay
    /// identical either way.
    @discardableResult
    func captureFullscreenAwaiting() async -> URL? {
        await performCaptureFullscreen()
    }

    @discardableResult
    func captureWindowAwaiting() async -> URL? {
        await performCaptureWindow()
    }

    @discardableResult
    func captureAreaAwaiting() async -> URL? {
        await performCaptureArea()
    }

    @discardableResult
    func capturePreviousAreaAwaiting() async -> URL? {
        await performCapturePreviousArea()
    }

    /// Returns the recognized text rather than a URL - Capture Text produces
    /// no file, and a Shortcuts action that hands back a string is what makes
    /// it composable with the rest of a workflow. The outcome distinguishes a
    /// cancelled selection from a region that simply had no text in it, which
    /// a Shortcut needs to report accurately.
    @discardableResult
    func captureTextAwaiting() async -> CaptureTextOutcome {
        await performCaptureText()
    }

    @discardableResult
    private func performCaptureFullscreen() async -> URL? {
        let displayID = ActiveDisplayResolver.activeDisplayID(preferPointer: true)
        CaptureShelfPresenter.shared.setTargetDisplay(displayID)

        guard await CaptureCountdownPresenter.shared.runIfNeeded(
            seconds: ScreendropPreferences.captureDelaySeconds,
            displayID: displayID
        ) else { return nil }
        await DesktopIconsCover.shared.raise()
        defer { DesktopIconsCover.shared.release() }
        let probe = CaptureSourceProbe(tracksPointer: false)
        let source = probe.finish(.display(displayID))
        guard let url = await ScreenshotManager.shared.captureFullscreen(displayID: displayID) else { return nil }
        let pointer = await CapturedPointerLocator.locate(
            PointerSnapshot.current(),
            capturedRect: CGDisplayBounds(displayID ?? CGMainDisplayID()),
            imageURL: url
        )
        return finishCapture(url: url, displayID: displayID, source: source, pointer: pointer)
    }

    @discardableResult
    private func performCaptureWindow() async -> URL? {
        // The self-timer is handled by screencapture's `-T` so the delay
        // happens *after* the window is picked, not before.
        let probe = CaptureSourceProbe(tracksPointer: true)
        let captured = await ScreenshotManager.shared.captureWindow(
            includeShadow: ScreendropPreferences.captureWindowShadow,
            delaySeconds: ScreendropPreferences.captureDelaySeconds
        )
        let snapshot = PointerSnapshot.current()
        let source = probe.finish(.window)
        guard let url = captured else { return nil }
        var pointer: CapturedPointer?
        if let window = probe.pickedWindowBounds() {
            pointer = await CapturedPointerLocator.locate(snapshot, capturedRect: window, imageURL: url)
        }
        let displayID = ActiveDisplayResolver.activeDisplayID(preferPointer: true)
        return finishCapture(url: url, displayID: displayID, source: source, pointer: pointer)
    }

    @discardableResult
    private func performCaptureArea() async -> URL? {
        // The self-timer is handled by screencapture's `-T` so the delay
        // happens *after* the area is drawn, not before.
        await DesktopIconsCover.shared.raise()
        defer { DesktopIconsCover.shared.release() }
        let probe = CaptureSourceProbe(tracksPointer: true)
        let captured = await ScreenshotManager.shared.captureArea(
            includeShadow: ScreendropPreferences.captureWindowShadow,
            delaySeconds: ScreendropPreferences.captureDelaySeconds
        )
        let snapshot = PointerSnapshot.current()
        let source = probe.finish(.area)
        guard let url = captured else { return nil }
        let drawnArea = ScreenshotImageLoader.imageSize(at: url).flatMap { probe.drawnArea(imagePixelSize: $0) }
        if let area = drawnArea {
            ScreendropPreferences.screenshotLastArea = area
            Self.logger.debug("Saved previous area \(area.debugDescription, privacy: .public)")
        } else {
            Self.logger.notice("Couldn't work out the drawn area; Capture Previous Area keeps the last one")
        }
        // No drawn area means Space switched the pick to a window.
        var pointer: CapturedPointer?
        if let rect = drawnArea ?? probe.pickedWindowBounds() {
            pointer = await CapturedPointerLocator.locate(snapshot, capturedRect: rect, imageURL: url)
        }
        let displayID = ActiveDisplayResolver.activeDisplayID(preferPointer: true)
        return finishCapture(url: url, displayID: displayID, source: source, pointer: pointer)
    }

    /// Captures the area last drawn with Capture Area again, with no
    /// selection: for a series of shots of the same spot. Before any area
    /// has been drawn, or once it's off every display, it falls back to
    /// drawing one.
    @discardableResult
    private func performCapturePreviousArea() async -> URL? {
        guard let area = ScreendropPreferences.screenshotLastArea,
              let displayID = Self.display(containing: area) else {
            return await performCaptureArea()
        }
        CaptureShelfPresenter.shared.setTargetDisplay(displayID)

        // Nothing to pick, so the self-timer counts down first, like
        // Fullscreen.
        guard await CaptureCountdownPresenter.shared.runIfNeeded(
            seconds: ScreendropPreferences.captureDelaySeconds,
            displayID: displayID
        ) else { return nil }
        await DesktopIconsCover.shared.raise()
        defer { DesktopIconsCover.shared.release() }
        let probe = CaptureSourceProbe(tracksPointer: false)
        let source = probe.finish(.region(area))
        guard let url = await ScreenshotManager.shared.captureRect(area) else { return nil }
        let pointer = await CapturedPointerLocator.locate(
            PointerSnapshot.current(),
            capturedRect: area.integral,
            imageURL: url
        )
        return finishCapture(url: url, displayID: displayID, source: source, pointer: pointer)
    }

    /// The display under the middle of a global Quartz rect, if any.
    private static func display(containing rect: CGRect) -> CGDirectDisplayID? {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return nil }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displays, &count) == .success else { return nil }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        return displays.prefix(Int(count)).first { CGDisplayBounds($0).contains(center) }
    }

    /// Capture Text is the odd one out: it recognizes the text inside the drawn
    /// area, puts it on the clipboard, and throws the image away. It
    /// deliberately skips `finishCapture` - there is no file to import into
    /// history, no preview card to raise, and no after-capture action to run -
    /// so the toast and the capture sound are its only feedback.
    ///
    /// The self-timer is handled by screencapture's `-T`, so the delay happens
    /// after the area is drawn, matching Capture Area.
    @discardableResult
    private func performCaptureText() async -> CaptureTextOutcome {
        guard let url = await ScreenshotManager.shared.captureArea(
            delaySeconds: ScreendropPreferences.captureDelaySeconds
        ) else { return .cancelled }
        defer { try? FileManager.default.removeItem(at: url) }

        // Resolved before recognition runs, so the toast lands on the display
        // the user was just drawing on rather than wherever the pointer
        // drifted to while Vision worked.
        let displayID = ActiveDisplayResolver.activeDisplayID(preferPointer: true)
        let text = await ImageTextRecognizer.recognizeText(at: url)

        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            CaptureTextFeedbackPresenter.shared.showNoTextFound(displayID: displayID)
            if ScreendropPreferences.playSounds {
                NSSound.beep()
            }
            return .noTextFound
        }

        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        CaptureTextFeedbackPresenter.shared.showCopied(text: text, displayID: displayID)
        if ScreendropPreferences.playSounds {
            CaptureFeedbackSound.play()
        }
        return .copied(text)
    }

    func recordFullscreen(_ display: SCDisplay) {
        Task {
            guard await CaptureCountdownPresenter.shared.runIfNeeded(
                seconds: ScreendropPreferences.recordingStartDelaySeconds,
                displayID: display.displayID
            ) else { return }
            ScreenRecordingManager.shared.startRecording(source: ScreenRecordingSource(kind: .fullscreen(display)))
        }
    }

    func recordWindow(_ window: SCWindow) {
        Task {
            let displayID = ActiveDisplayResolver.activeDisplayID(preferPointer: true)
            guard await CaptureCountdownPresenter.shared.runIfNeeded(
                seconds: ScreendropPreferences.recordingStartDelaySeconds,
                displayID: displayID
            ) else { return }
            ScreenRecordingManager.shared.startRecording(source: ScreenRecordingSource(kind: .window(window)))
        }
    }

    /// - Parameter rect: global AppKit coordinates, picked with
    ///   RecordingAreaSelectionPresenter.
    func recordArea(_ display: SCDisplay, rect: CGRect) {
        Task {
            guard await CaptureCountdownPresenter.shared.runIfNeeded(
                seconds: ScreendropPreferences.recordingStartDelaySeconds,
                displayID: display.displayID
            ) else { return }
            ScreenRecordingManager.shared.startRecording(
                source: ScreenRecordingSource(kind: .area(display: display, rect: rect))
            )
        }
    }
    
    // MARK: - Preview

    @discardableResult
    @MainActor
    private func finishCapture(
        url: URL,
        displayID: CGDirectDisplayID?,
        source: CaptureSource?,
        pointer: CapturedPointer?
    ) -> URL {
        if ScreendropPreferences.playSounds {
            CaptureFeedbackSound.play()
        }
        return showPreview(url: url, displayID: displayID, source: source, pointer: pointer)
    }

    @discardableResult
    private func showPreview(
        url: URL,
        displayID: CGDirectDisplayID?,
        source: CaptureSource?,
        pointer: CapturedPointer?
    ) -> URL {
        guard let onShowPreview else {
            let historyURL = ScreenshotHistoryStore.shared.importScreenshot(from: url, source: source, pointer: pointer)
            CaptureShelf.shared.add(url: historyURL)
            if AfterCaptureActions.isEnabled(.showOverlay, for: .screenshot) {
                CaptureShelfPresenter.shared.show(displayID: displayID)
            }
            return historyURL
        }

        return onShowPreview(url, displayID, source, pointer)
    }
}

@MainActor
private enum CaptureFeedbackSound {
    private static let sound: NSSound? = {
        let url = URL(fileURLWithPath: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif")
        return NSSound(contentsOf: url, byReference: true)
    }()

    static func play() {
        guard let sound else { return }

        sound.stop()
        sound.currentTime = 0
        sound.play()
    }
}
