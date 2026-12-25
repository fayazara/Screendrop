//
//  StudioCropCheck.swift
//  Screendrop
//
//  Debug-only headless check of cropping in Studio. Launch the binary with
//  `-studioCropCheck <copy of a .screendroprec>`: it enters and leaves crop
//  mode on the real canvas, out of sight, and follows the video frame by
//  frame. It must set off from where it was, never jump, and end in place.
//

#if DEBUG
import AppKit
import SwiftUI

enum StudioCropCheck {
    static func runIfRequested() -> Bool {
        guard let path = UserDefaults.standard.string(forKey: "studioCropCheck") else { return false }
        Task {
            let failures = await run(URL(fileURLWithPath: path).standardizedFileURL)
            failures.forEach { print("FAILED:", $0) }
            if failures.isEmpty { print("PASS: the video keeps its place into and out of crop mode") }
            exit(failures.isEmpty ? 0 : 1)
        }
        return true
    }

    private static func run(_ url: URL) async -> [String] {
        let model = RecordingStudioModel(url: url)
        model.isAgentSession = true
        await model.load()
        guard model.isLoaded else { return ["could not load the project"] }
        defer { model.teardown() }
        model.cancelVideoCrop()
        model.setVideoCrop(CropGeometry.unit, actionName: "Crop Video")

        let size = CGSize(width: 1200, height: 800)
        let window = NSWindow(
            contentRect: CGRect(origin: CGPoint(x: -30000, y: -30000), size: size),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: StudioCanvas(model: model, workspace: StudioWorkspace(), cropReserve: 60)
            // As in the window, whose panel leaves on its own animation.
            .motion(.panel, value: model.isCroppingVideo)
            .frame(width: size.width, height: size.height))
        window.contentView = host
        window.orderBack(nil)
        try? await Task.sleep(for: .milliseconds(600))

        var failures: [String] = []
        func video() -> CGRect {
            guard let layer = model.screenPlayerView?.layer, let root = host.layer else { return .zero }
            return layer.convert(layer.bounds, to: root)
        }
        func distance(_ a: CGRect, _ b: CGRect) -> CGFloat {
            max(abs(a.minX - b.minX), abs(a.minY - b.minY), abs(a.maxX - b.maxX), abs(a.maxY - b.maxY))
        }
        func follow(_ step: String, _ change: () -> Void) async {
            let before = video()
            change()
            var path: [CGRect] = []
            let clock = ContinuousClock(), start = clock.now
            while clock.now - start < .milliseconds(700) {
                CATransaction.flush()
                let now = video()
                if path.last != now { path.append(now) }
                try? await Task.sleep(for: .milliseconds(4))
            }
            guard let end = path.last else { return }
            let whole = distance(before, end)
            let steps = zip([before] + path, path).map { distance($0, $1) }
            let largest = steps.max() ?? 0
            print("\(step): moved \(Int(whole)) points in \(path.count) frames, at most \(Int(largest.rounded(.up))) at once")
            if whole > 20, largest > whole * 0.2 { failures.append("\(step): jumped \(largest) of \(whole) points at once") }
            // What the crop box is drawn over has to be where the video is.
            if whole < 1, step != "nothing" { failures.append("\(step): the video did not move") }
        }

        let settled = video()
        await follow("into crop mode") { model.beginVideoCrop() }
        model.videoCrop?.setSize(width: model.videoSize.width * 0.5)
        model.videoCrop?.setSize(height: model.videoSize.height * 0.4)
        model.videoCrop?.nudge(by: CGSize(width: 200, height: 120))
        let cut = model.videoCrop?.rect ?? .zero
        await follow("applying") { model.applyVideoCrop() }
        let expected = CGRect(
            x: cut.minX / model.videoSize.width, y: cut.minY / model.videoSize.height,
            width: cut.width / model.videoSize.width, height: cut.height / model.videoSize.height
        )
        if distance(model.videoCropRect, expected) > 1e-9 { failures.append("the crop is \(model.videoCropRect), not \(expected)") }
        let cropped = video()
        await follow("cropping again") { model.beginVideoCrop() }
        if model.videoCrop?.rect != cut { failures.append("the selection did not come back") }
        model.videoCrop?.reset()
        await follow("cancelling") { model.cancelVideoCrop() }
        if distance(video(), cropped) > 0.5 { failures.append("cancelling did not put the picture back") }
        await follow("into crop mode again") { model.beginVideoCrop() }
        model.videoCrop?.reset()
        await follow("back to everything") { model.applyVideoCrop() }
        if distance(video(), settled) > 0.5 { failures.append("the whole picture is not back in its place") }
        if model.isVideoCropped { failures.append("still cropped") }
        window.contentView = nil
        window.close()
        return failures
    }
}
#endif
