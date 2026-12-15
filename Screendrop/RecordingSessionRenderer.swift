//
//  RecordingSessionRenderer.swift
//  Screendrop
//
//  On-demand utility for workflows that require a single flattened movie.
//  The capture pipeline keeps screen and camera as separate safety masters;
//  this renderer must not run on the recording Stop/presentation path.
//

import AppKit
import AVFoundation
import CoreGraphics

@MainActor
enum RecordingSessionRenderer {
    private enum RenderError: LocalizedError {
        case missingCameraTrack

        var errorDescription: String? {
            "The camera recording does not contain a readable video track."
        }
    }

    /// Creates a flattened deliverable when explicitly requested for a session
    /// whose raw screen master would not match what the user sees: a camera
    /// source, a cursor-hidden capture, or any saved Studio project. Only a
    /// never-edited, cursor-visible, camera-less capture is already its own
    /// complete result and skips the expensive second encode.
    static func ensureDeliverable(
        for session: RecordingSession,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> URL {
        let manifest = session.loadCaptureManifest()
        let pointerSynthesized = manifest?.pointerSynthesized == true
        // Draft edits count: a flatten made for an upload must show what the
        // user last saw in Studio, not the last state they pressed Save on.
        let editDocument = session.effectiveEditDocument()
        guard session.hasCamera || pointerSynthesized || editDocument != nil else {
            return session.screenURL
        }
        if let existing = session.freshFinalURL(matching: editDocument) { return existing }

        let configuration = try await makeConfiguration(for: session)
        let temporaryURL = try await RecordingStudioExporter().export(configuration) { progress in
            onProgress?(progress)
        }
        do {
            return try session.installFinalVideo(
                movingFrom: temporaryURL,
                renderedFrom: editDocument
            )
        } catch {
            try? FileManager.default.removeItem(at: temporaryURL)
            throw error
        }
    }

    /// The export a session's saved (or draft) Studio edits describe,
    /// resolved without any editor UI.
    static func makeConfiguration(
        for session: RecordingSession
    ) async throws -> RecordingStudioExporter.Configuration {
        let manifest = session.loadCaptureManifest()
        let pointerSynthesized = manifest?.pointerSynthesized == true
        let editDocument = session.effectiveEditDocument()
        let asset = AVURLAsset(url: session.screenURL)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0 else {
            throw RecordingStudioExporter.ExportError.noVideoTrack
        }

        var cameraAspect: CGFloat?
        if session.hasCamera {
            let cameraAsset = AVURLAsset(url: session.cameraURL)
            guard try await !cameraAsset.loadTracks(withMediaType: .video).isEmpty else {
                throw RenderError.missingCameraTrack
            }
            cameraAspect = await RecordingCameraVideo.aspect(of: session.cameraURL)
        }

        let canvasSize = try await outputSize(for: asset, manifest: manifest)
        let recordingPointScale = max(manifest?.pixelScale ?? 1, 1)
        let recordingPointSize = CGSize(
            width: canvasSize.width / CGFloat(recordingPointScale),
            height: canvasSize.height / CGFloat(recordingPointScale)
        )
        let capture = PointerStreamSanitizer.sanitize(
            session.loadPointerCapture() ?? PointerCaptureFile(),
            options: PointerSanitizeOptions(
                recordingSizeInPoints: recordingPointSize
            )
        ).sanitizedCapture
        let document = editDocument
        let replacementAudioURL: URL? = document?.replacementAudioFileName.flatMap { name in
            let url = session.directoryURL.appendingPathComponent(name)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
        var style = document?.style.value ?? RecordingStudioStyle()
        // Selecting a camera means the default delivered recording includes
        // it; a saved Studio project that explicitly hid the bubble wins.
        style.camera.isVisible = session.hasCamera && (document?.style.value.camera.isVisible ?? true)
        let zoomEnabled = document?.zoomEnabled ?? true
        let zoomCues = document?.zoomCues
            ?? ZoomCueSynthesizer.cues(from: capture, duration: duration)
        let clipTimeline: RecordingClipTimeline
        if let clips = document?.clips, !clips.isEmpty {
            clipTimeline = RecordingClipTimeline(segments: clips).normalized(to: duration)
        } else {
            clipTimeline = .legacyTrim(
                start: document?.trimStart,
                end: document?.trimEnd,
                sourceDuration: duration
            )
        }
        let viewportTimeline = zoomEnabled
            ? ViewportTimeline.build(
                cues: zoomCues, capture: capture, clipTimeline: clipTimeline,
                motionProfile: ViewportTimeline.profile(smooth: style.canvasZoomSmooth))
            : .identity
        let cameraLayoutTimeline = RecordingCameraLayoutTimeline.build(
            defaultLayout: style.camera.layout,
            cues: document?.cameraLayoutCues ?? [],
            clipTimeline: clipTimeline
        )
        let showsPressEffects = pointerSynthesized
            && manifest?.pressEffectsBaked == false
            && (document?.showsClickEffects ?? manifest?.pressEffectsEnabled ?? true)
        let showsKeystrokes = (document?.showsKeystrokes ?? true) && !capture.keystrokes.isEmpty

        // One pointer timeline serves both jobs: drawing the synthetic
        // cursor and steering the reframe camera's focus.
        let hasPointerData = !capture.travel.isEmpty || !capture.presses.isEmpty
        let pointerTimeline = hasPointerData
            ? PointerTimeline.build(
                capture: capture,
                duration: duration,
                recordingSizeInPoints: recordingPointSize,
                fallbackArtwork: PointerArtworkCapture.defaultArtwork(),
                hideAfterInactivity: style.idleCursorHideDelay,
                hidesWhileTyping: style.hidesCursorWhileTyping,
                tilt: style.cursorTilt,
                clipTimeline: clipTimeline
            )
            : nil

        let showsSubtitles = document?.showsSubtitles ?? true
        let cues = document?.subtitleCues ?? []
        let words = document?.subtitleWords ?? []

        let aspect = document?.exportAspectPreset ?? .original
        let aspectMode = document?.exportAspectContentMode ?? .fill
        let reframe: ReframeTrack? = aspectMode == .fill
            ? ReframeTrack.build(
                preset: aspect,
                sourceSize: canvasSize,
                viewportTimeline: viewportTimeline,
                duration: clipTimeline.duration
            ) { editorTime in
                pointerTimeline?.location(at: editorTime)
            }
            : nil
        let fitContentAspect: CGFloat? =
            (aspect == .original || aspectMode == .fit) && canvasSize.height > 0
                ? canvasSize.width / canvasSize.height
                : nil
        let exportCanvasSize = aspect == .original
            ? RecordingStudioLayout.originalCanvasSize(
                sourceSize: canvasSize,
                style: style,
                contentCropRect: document?.normalizedVideoCropRect ?? RecordingVideoCropGeometry.unit
            )
            : aspect.canvasSize(for: canvasSize)
        let videoCropRect = document?.normalizedVideoCropRect ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        let motionTimeline = RecordingStudioMotionTimeline.build(
            canvasSize: exportCanvasSize,
            style: style,
            usesUniformPadding: aspect == .original,
            contentAspect: reframe?.sourceAspect ?? fitContentAspect,
            contentMode: fitContentAspect != nil && reframe == nil ? .fit : .fill,
            contentCropRect: videoCropRect,
            showsCamera: style.camera.isVisible,
            cameraAspect: cameraAspect ?? RecordingCameraLayoutResolver.defaultCameraAspect,
            layoutTimeline: cameraLayoutTimeline,
            cues: zoomEnabled ? zoomCues : [],
            capture: capture,
            clipTimeline: clipTimeline,
            zoomMotionProfile: ViewportTimeline.profile(smooth: style.canvasZoomSmooth),
            layoutMotionProfile: ViewportTimeline.profile(smooth: style.cameraMotionSmooth)
        )

        var configuration = RecordingStudioExporter.Configuration(
            screenURL: session.screenURL,
            cameraURL: style.camera.isVisible && cameraLayoutTimeline.usesCamera ? session.cameraURL : nil,
            cameraOffset: manifest?.cameraLeadIn ?? 0,
            cameraAspect: cameraAspect,
            style: style,
            cameraLayoutTimeline: cameraLayoutTimeline,
            viewportTimeline: viewportTimeline,
            pointerTimeline: pointerSynthesized
                ? pointerTimeline?.mappingArtwork {
                    $0.styled(style.cursorStyle, inverted: style.invertsCursor)
                }
                : nil,
            showsPressEffects: showsPressEffects,
            keystrokeTimeline: showsKeystrokes
                ? KeystrokeCaptionTimeline(
                    events: capture.keystrokes,
                    includesPlainKeys: document?.showsSingleKeys == true
                )
                : nil,
            keystrokePlacement: document?.keystrokePlacement ?? .bottomCenter,
            speedBadgeTimeline: document?.showsSpeedBadge == true
                ? SpeedBadgeTimeline(clipTimeline: clipTimeline)
                : nil,
            speedBadgePlacement: document?.speedBadgePlacement ?? .topRight,
            subtitleTimeline: showsSubtitles && !cues.isEmpty
                ? SubtitleTimeline(cues: cues)
                : nil,
            subtitleStyle: document?.subtitleStyle ?? SubtitleBarStyle(),
            karaokeTimeline: showsSubtitles && !cues.isEmpty && !words.isEmpty
                ? KaraokeTimeline(cues: cues, words: words)
                : nil,
            canvasSize: exportCanvasSize,
            videoCropRect: videoCropRect,
            clipTimeline: clipTimeline,
            exportSettings: document?.exportSettings ?? VideoCompressionSettings(),
            // A soundtrack imported in Studio stands in for the recording's
            // audio here too, cut where the picture is.
            audioReplacementURL: replacementAudioURL,
            audioReplacementSync: document?.replacementAudioSync,
            audioVolume: document?.audioVolume ?? 1,
            reframe: reframe,
            fitContentAspect: fitContentAspect,
            usesUniformPadding: aspect == .original,
            motionTimeline: motionTimeline,
            textOverlays: document?.textOverlays ?? [],
            redactions: document?.redactions ?? [],
            imageOverlays: document?.imageOverlays ?? [],
            audioClips: document?.audioClips ?? [],
            mediaDirectory: session.directoryURL.appendingPathComponent("media", isDirectory: true)
        )
        if let settings = document?.inputSounds {
            configuration.inputSounds = RecordingInputSoundRecipe(
                capture: capture,
                timeline: clipTimeline,
                settings: settings
            )
            configuration.inputSoundsVolume = settings.volume
        }
        return configuration
    }

    private static func outputSize(
        for asset: AVURLAsset,
        manifest: CaptureManifest?
    ) async throws -> CGSize {
        if let manifest, manifest.pixelWidth > 0, manifest.pixelHeight > 0 {
            return CGSize(width: manifest.pixelWidth, height: manifest.pixelHeight)
        }
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw RecordingStudioExporter.ExportError.noVideoTrack
        }
        let size = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let transformed = size.applying(transform)
        return CGSize(width: abs(transformed.width), height: abs(transformed.height))
    }
}
