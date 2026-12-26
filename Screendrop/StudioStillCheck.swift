//
//  StudioStillCheck.swift
//  Screendrop
//
//  Debug-only headless check of Studio's still frames. Launch the binary with
//  `-studioStillCheck <copy of a .screendroprec> -studioStillCheckOutput
//  <folder>`: it loads the project with no window, writes stills from the
//  start, the middle and the end as PNG, and prints how long each took.
//  `-studioStillCheckTimes 1.5,4` picks other moments and
//  `-studioStillCheckMaxPixels` another size.
//

#if DEBUG
import AppKit
import ImageIO
import UniformTypeIdentifiers

enum StudioStillCheck {
    static func runIfRequested() -> Bool {
        let defaults = UserDefaults.standard
        guard let path = defaults.string(forKey: "studioStillCheck") else { return false }
        guard let output = defaults.string(forKey: "studioStillCheckOutput") else {
            print("FAILED: -studioStillCheckOutput <folder> is required")
            exit(1)
        }
        Task {
            let failures = await run(
                URL(fileURLWithPath: path).standardizedFileURL,
                output: URL(fileURLWithPath: output, isDirectory: true)
            )
            failures.forEach { print("FAILED:", $0) }
            if failures.isEmpty { print("PASS: stills written") }
            exit(failures.isEmpty ? 0 : 1)
        }
        return true
    }

    private static func run(_ url: URL, output: URL) async -> [String] {
        let model = RecordingStudioModel(url: url)
        model.isAgentSession = true
        await model.load()
        guard model.isLoaded else { return ["could not load the project"] }
        defer { model.teardown() }
        do {
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        } catch {
            return ["could not make the output folder: \(error.localizedDescription)"]
        }

        let defaults = UserDefaults.standard
        let duration = model.duration
        var times: [TimeInterval] = [0, duration * 0.25, duration * 0.5, duration * 0.75, duration]
        if let list = defaults.string(forKey: "studioStillCheckTimes") {
            times = list.split(separator: ",").compactMap { TimeInterval($0) }
        }
        let requested = defaults.double(forKey: "studioStillCheckMaxPixels")
        let maxPixels = requested > 0 ? CGFloat(requested) : 2400
        let playhead = model.currentTime
        let couldUndo = model.canUndo
        print("duration=\(String(format: "%.3f", duration)) clips=\(model.clipTimeline.segments.count)")

        var failures: [String] = []
        for (index, time) in times.enumerated() {
            let started = CFAbsoluteTimeGetCurrent()
            do {
                let image = try await model.previewStill(at: time, maxPixels: maxPixels)
                let seconds = CFAbsoluteTimeGetCurrent() - started
                let name = String(format: "still-%d-%.3f.png", index, time)
                print("\(name): \(image.width)x\(image.height) seconds=\(String(format: "%.3f", seconds))")
                if CGFloat(max(image.width, image.height)) > maxPixels { failures.append("\(name): too large") }
                if !write(image, to: output.appendingPathComponent(name)) { failures.append("\(name): not written") }
            } catch {
                failures.append("still at \(time): \(error.localizedDescription)")
            }
        }

        // The playhead, a time that isn't one, and a cancelled request.
        for time in [nil, TimeInterval.nan] {
            do {
                _ = try await model.previewStill(at: time, maxPixels: 640)
            } catch {
                failures.append("still at \(String(describing: time)): \(error.localizedDescription)")
            }
        }
        let cancelled = Task { try await model.previewStill(at: duration * 0.5) }
        cancelled.cancel()
        if case .success = await cancelled.result { failures.append("a cancelled still still finished") }
        if model.currentTime != playhead { failures.append("the playhead moved") }
        if model.canUndo != couldUndo { failures.append("undo changed") }
        return failures
    }

    private static func write(_ image: CGImage, to url: URL) -> Bool {
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL, UTType.png.identifier as CFString, 1, nil
        ) else { return false }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination)
    }
}
#endif
