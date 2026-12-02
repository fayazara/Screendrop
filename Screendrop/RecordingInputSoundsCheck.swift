//
//  RecordingInputSoundsCheck.swift
//  Screendrop
//
//  Debug-only headless check of the typing and click sounds. Launch the
//  binary with `-inputSoundsCheck <output folder>` and it renders a few
//  made-up takes (slow typing, steady typing, the same typing in a clip
//  sped up 4x, clicks), copies each render into the folder to listen to,
//  prints what it heard, and exits non-zero if a sped-up run came out
//  faster than anyone types.
//

#if DEBUG
import AVFoundation
import Foundation

enum RecordingInputSoundsCheck {
    static func runIfRequested() -> Bool {
        guard let path = UserDefaults.standard.string(forKey: "inputSoundsCheck") else { return false }
        Task {
            let ok = await run(output: URL(fileURLWithPath: path, isDirectory: true))
            exit(ok ? 0 : 1)
        }
        return true
    }

    private struct Scenario {
        var name: String
        var presses: [RecordingKeyPress] = []
        var clicks: [PointerPressEvent] = []
        var duration: TimeInterval
        var speed: Double = 1
        var keyboard: RecordingKeyboardSound = .thock
    }

    /// "the quick brown fox jumps over the lazy dog" and return, at a
    /// steady pace with a human wobble.
    private static func sentence(start: TimeInterval, pace: Double) -> [RecordingKeyPress] {
        var presses: [RecordingKeyPress] = []
        var time = start
        var wobble: UInt64 = 7
        for character in "the quick brown fox jumps over the lazy dog\n" {
            wobble = wobble &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let jitter = 0.75 + Double(wobble >> 40) / Double(1 << 24) * 0.5
            let kind: RecordingKeyPress.Kind = character == " " ? .space : character == "\n" ? .returnKey : .key
            presses.append(RecordingKeyPress(time: time, hold: 0.08 * jitter, kind: kind))
            time += jitter / pace
        }
        return presses
    }

    private static func run(output: URL) async -> Bool {
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let hunting = [0.3, 0.95, 1.5, 2.3, 2.8, 3.6].map { RecordingKeyPress(time: $0, hold: 0.11) }
        let clickTimes = [0.4, 1.4, 1.55, 2.6]
        let clicks = clickTimes.flatMap { start in
            [
                PointerPressEvent(time: start, x: 0.5, y: 0.5, button: 0, phase: .down),
                PointerPressEvent(time: start + 0.09, x: 0.5, y: 0.5, button: 0, phase: .up),
            ]
        }
        let scenarios: [Scenario] = [
            Scenario(name: "1-slow-typing", presses: hunting, duration: 4.5),
            Scenario(name: "2-steady-typing", presses: sentence(start: 0.3, pace: 7), duration: 7.5),
            Scenario(name: "3-steady-typing-4x", presses: sentence(start: 0.3, pace: 7), duration: 7.5, speed: 4),
            Scenario(name: "4-fast-typing-laptop", presses: sentence(start: 0.3, pace: 11), duration: 5, keyboard: .laptop),
            Scenario(name: "5-clicks", clicks: clicks, duration: 3.5),
            Scenario(name: "6-clicks-4x", clicks: clicks, duration: 3.5, speed: 4),
            // Render time on a long take: typing on and off for ten minutes.
            Scenario(
                name: "7-ten-minutes",
                presses: stride(from: 0.0, to: 590, by: 12).flatMap { sentence(start: $0, pace: 6) },
                clicks: stride(from: 5.0, to: 590, by: 3).flatMap { start in
                    [
                        PointerPressEvent(time: start, x: 0.5, y: 0.5, button: 0, phase: .down),
                        PointerPressEvent(time: start + 0.1, x: 0.5, y: 0.5, button: 0, phase: .up),
                    ]
                },
                duration: 600
            ),
        ]

        var ok = true
        for scenario in scenarios {
            var capture = PointerCaptureFile()
            capture.keyPresses = scenario.presses
            capture.presses = scenario.clicks
            var settings = RecordingInputSoundSettings()
            settings.typing = !scenario.presses.isEmpty
            settings.clicks = !scenario.clicks.isEmpty
            settings.keyboard = scenario.keyboard
            let timeline = RecordingClipTimeline(segments: [
                RecordingClipSegment(sourceStart: 0, sourceEnd: scenario.duration, speed: scenario.speed),
            ])
            guard let recipe = RecordingInputSoundRecipe(capture: capture, timeline: timeline, settings: settings) else {
                print("\(scenario.name): no recipe")
                ok = false
                continue
            }
            let voices = InputSoundPlanner.voices(for: recipe)
            let presses = voices.filter { !$0.isRelease }.map(\.time)
            // The busiest second, in presses heard.
            let busiest = presses.map { start in presses.filter { $0 >= start && $0 < start + 1 }.count }.max() ?? 0
            let editedDuration = scenario.duration / scenario.speed
            let late = voices.filter { $0.time > editedDuration + 0.2 }.count
            let gains = voices.filter { !$0.isRelease }.map { String(format: "%.2f", $0.gain) }.prefix(8).joined(separator: " ")
            let files = Set(voices.map(\.file)).sorted().joined(separator: ",")

            var peak: Float = 0
            var renderedSeconds = 0.0
            let started = CFAbsoluteTimeGetCurrent()
            do {
                guard let url = try await RecordingInputSoundRenderer.render(recipe) else {
                    print("\(scenario.name): rendered nothing")
                    ok = false
                    continue
                }
                print("\(scenario.name): render took \(String(format: "%.2f", CFAbsoluteTimeGetCurrent() - started))s, \((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0) bytes")
                let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
                renderedSeconds = Double(file.length) / file.processingFormat.sampleRate
                if let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) {
                    try file.read(into: buffer)
                    if let data = buffer.floatChannelData {
                        for frame in 0..<Int(buffer.frameLength) { peak = max(peak, abs(data[0][frame]), abs(data[1][frame])) }
                    }
                }
                let destination = output.appendingPathComponent("\(scenario.name).caf")
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.copyItem(at: url, to: destination)
            } catch {
                print("\(scenario.name): render failed: \(error)")
                ok = false
                continue
            }

            print("\(scenario.name): presses=\(presses.count) busiestSecond=\(busiest) late=\(late) seconds=\(String(format: "%.2f", renderedSeconds)) peak=\(String(format: "%.2f", peak)) files=\(files) gains=\(gains)")
            if busiest > Int(InputSoundPlanner.fastestNaturalPace) + 2 || late > 0 || peak <= 0.01 || peak > 1 {
                print("  FAIL")
                ok = false
            }
        }
        print(ok ? "inputSoundsCheck passed" : "inputSoundsCheck FAILED")
        return ok
    }
}
#endif
