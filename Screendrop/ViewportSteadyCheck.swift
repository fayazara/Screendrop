//
//  ViewportSteadyCheck.swift
//  Screendrop
//
//  Debug-only headless check of the Pointer zoom's comfort hold. Launch the
//  binary with `-viewportSteadyCheck <path to .screendroprec>` and it builds
//  that project's camera with and without the hold and prints how much the
//  camera wanders in each, second by second, and how far apart the two are.
//  With the hold, the aim trails the pointer by up to the comfort area's
//  reach, so they differ while the pointer moves too.
//

#if DEBUG
import AVFoundation
import Foundation

enum ViewportSteadyCheck {
    static func runIfRequested() -> Bool {
        guard let path = UserDefaults.standard.string(forKey: "viewportSteadyCheck") else { return false }
        Task {
            await run(session: RecordingSession(directoryURL: URL(fileURLWithPath: path).standardizedFileURL))
            exit(0)
        }
        return true
    }

    private static func run(session: RecordingSession) async {
        let manifest = session.loadCaptureManifest()
        let asset = AVURLAsset(url: session.screenURL)
        let duration = (try? await asset.load(.duration).seconds) ?? 0
        let scale = max(manifest?.pixelScale ?? 1, 1)
        let size = CGSize(
            width: Double(manifest?.pixelWidth ?? 1920) / Double(scale),
            height: Double(manifest?.pixelHeight ?? 1080) / Double(scale)
        )
        let capture = PointerStreamSanitizer.sanitize(
            session.loadPointerCapture() ?? PointerCaptureFile(),
            options: PointerSanitizeOptions(recordingSizeInPoints: size)
        ).sanitizedCapture
        let document = session.effectiveEditDocument()
        let cues = document?.zoomCues ?? ZoomCueSynthesizer.cues(from: capture, duration: duration)
        let timeline = document?.clips.map { RecordingClipTimeline(segments: $0).normalized(to: duration) }
            ?? RecordingClipTimeline(segments: [RecordingClipSegment(sourceStart: 0, sourceEnd: duration)])

        let before = ViewportTimeline.build(cues: cues, capture: capture, clipTimeline: timeline, steadiesPointer: false)
        let after = ViewportTimeline.build(cues: cues, capture: capture, clipTimeline: timeline)

        // Camera travel per second, in percent of the screen, and how often
        // it turns back on itself (the shake).
        print("second  travel% before→after  reversals before→after  maxGap%")
        let step = 1.0 / 120
        var second = 0.0
        while second < timeline.duration {
            var travel = (0.0, 0.0)
            var reversals = (0, 0)
            var lastDelta = (CGPoint.zero, CGPoint.zero)
            var gap = 0.0
            var time = second
            while time < min(second + 1, timeline.duration) - step {
                let a0 = before.frame(at: time).anchor, a1 = before.frame(at: time + step).anchor
                let b0 = after.frame(at: time).anchor, b1 = after.frame(at: time + step).anchor
                let da = CGPoint(x: a1.x - a0.x, y: a1.y - a0.y)
                let db = CGPoint(x: b1.x - b0.x, y: b1.y - b0.y)
                travel.0 += hypot(da.x, da.y) * 100
                travel.1 += hypot(db.x, db.y) * 100
                if da.x * lastDelta.0.x < 0 || da.y * lastDelta.0.y < 0 { reversals.0 += 1 }
                if db.x * lastDelta.1.x < 0 || db.y * lastDelta.1.y < 0 { reversals.1 += 1 }
                if abs(da.x) > 1e-6 || abs(da.y) > 1e-6 { lastDelta.0 = da }
                if abs(db.x) > 1e-6 || abs(db.y) > 1e-6 { lastDelta.1 = db }
                gap = max(gap, hypot(a0.x - b0.x, a0.y - b0.y) * 100)
                time += step
            }
            print(String(
                format: "%5.0f   %6.2f → %6.2f        %3d → %3d            %.2f",
                second, travel.0, travel.1, reversals.0, reversals.1, gap
            ))
            second += 1
        }
    }
}
#endif
