//
//  RecordingInputSounds.swift
//  Screendrop
//
//  Typing and click sounds laid under a recording, rebuilt from the input
//  sidecar on the edited clock so they follow every cut.
//
//  The samples are Josh Comeau's button-sounds (MIT, see
//  ButtonSounds-LICENSE.txt): each file holds 4-8 takes of one key or
//  button, a press every second from 1s and its release 200ms after.
//
//  What makes it sound like someone typing rather than a sample on loop:
//  - every press picks a take at random, never the same one twice running;
//  - how hard keys land follows the pace: a slow, deliberate key is struck
//    harder and its release is louder, a fast run gets lighter and quieter;
//  - the big keys (space, return, delete) use their own stabilized sound,
//    and sit a little to the side in the stereo field;
//  - a clip that is sped up never plays its sounds faster. Each sound
//    plays as recorded; where the run of keys would come out faster than
//    anyone types, a fresh run at a natural fast pace stands in for it,
//    over the same stretch of the edited movie.
//
//  The whole track is rendered to a lossless file (silence costs almost
//  nothing), cached by what it holds, and played as one more audio track,
//  so playback and export hear exactly the same thing.
//

import Accelerate
import AVFoundation
import Foundation
import Synchronization

// MARK: - Settings

nonisolated enum RecordingKeyboardSound: String, CaseIterable, Codable, Sendable, Identifiable {
    case thock
    case tactile
    case classic
    case laptop

    var id: String { rawValue }

    var title: String {
        switch self {
        case .thock: String(localized: "Thock")
        case .tactile: String(localized: "Tactile")
        case .classic: String(localized: "Classic")
        case .laptop: String(localized: "Laptop")
        }
    }

    /// Velocity layers, softest first.
    fileprivate var layers: [String] {
        switch self {
        case .thock: ["hi75-soft", "hi75-medium", "hi75-hard"]
        case .tactile: ["halo-soft", "halo-hard"]
        case .classic: ["uhk-soft", "uhk-medium"]
        case .laptop: ["asus-kbd-soft", "asus-kbd-medium", "asus-kbd-hard"]
        }
    }

    /// The stabilized keys: space, return, delete.
    fileprivate var stabilized: String {
        switch self {
        case .thock: "hi75-space"
        case .tactile: "halo-space"
        case .classic: "uhk-space"
        case .laptop: "asus-kbd-space"
        }
    }

    fileprivate var modifier: String {
        switch self {
        case .tactile: "halo-shift"
        default: layers[0]
        }
    }
}

nonisolated enum RecordingMouseSound: String, CaseIterable, Codable, Sendable, Identifiable {
    case office
    case gaming
    case trackball
    case basic

    var id: String { rawValue }

    var title: String {
        switch self {
        case .office: String(localized: "Office")
        case .gaming: String(localized: "Gaming")
        case .trackball: String(localized: "Trackball")
        case .basic: String(localized: "Basic")
        }
    }

    fileprivate var file: String {
        switch self {
        case .office: "mx-master-3"
        case .gaming: "rival-3"
        case .trackball: "ergo-mx"
        case .basic: "asus-mouse"
        }
    }
}

/// A project's typing and click sounds. Off until asked for.
nonisolated struct RecordingInputSoundSettings: Codable, Equatable, Sendable {
    var typing = false
    var clicks = false
    var keyboard: RecordingKeyboardSound = .thock
    var mouse: RecordingMouseSound = .office
    /// Level of the whole input track, 0...2.
    var volume: Double = 0.8

    static let volumeRange: ClosedRange<Double> = 0...2

    var isEnabled: Bool { typing || clicks }

    /// Everything but the level: what decides which sounds play when.
    var placement: RecordingInputSoundSettings {
        var copy = self
        copy.volume = 1
        return copy
    }

    init() {}

    private enum CodingKeys: String, CodingKey {
        case typing, clicks, keyboard, mouse, volume
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        typing = (try? container.decodeIfPresent(Bool.self, forKey: .typing)) ?? false
        clicks = (try? container.decodeIfPresent(Bool.self, forKey: .clicks)) ?? false
        // A sound a later version adds falls back rather than failing the
        // whole project.
        keyboard = (try? container.decodeIfPresent(String.self, forKey: .keyboard))
            .flatMap { $0.flatMap(RecordingKeyboardSound.init(rawValue:)) } ?? .thock
        mouse = (try? container.decodeIfPresent(String.self, forKey: .mouse))
            .flatMap { $0.flatMap(RecordingMouseSound.init(rawValue:)) } ?? .office
        let level = (try? container.decodeIfPresent(Double.self, forKey: .volume)) ?? 0.8
        volume = level.isFinite ? min(max(level, Self.volumeRange.lowerBound), Self.volumeRange.upperBound) : 0.8
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(typing, forKey: .typing)
        try container.encode(clicks, forKey: .clicks)
        try container.encode(keyboard.rawValue, forKey: .keyboard)
        try container.encode(mouse.rawValue, forKey: .mouse)
        try container.encode(volume, forKey: .volume)
    }
}

// MARK: - Recipe

/// Everything the input track is made from. Two equal recipes render the
/// same sound; the level is applied in the mix, so it is not part of it.
nonisolated struct RecordingInputSoundRecipe: Equatable, Sendable {
    var keyPresses: [RecordingKeyPress]
    var clicks: [PointerPressEvent]
    /// The cut, with each clip's own sound settings set aside.
    var timeline: RecordingClipTimeline
    var keyboard: RecordingKeyboardSound
    var mouse: RecordingMouseSound

    /// Nil when nothing would be heard.
    init?(capture: PointerCaptureFile, timeline: RecordingClipTimeline, settings: RecordingInputSoundSettings) {
        guard settings.isEnabled, !timeline.segments.isEmpty else { return nil }
        if settings.typing {
            // Recordings made before typing was timed still have their
            // shortcuts and special keys.
            keyPresses = capture.keyPresses.isEmpty
                ? capture.keystrokes.map { RecordingKeyPress(time: $0.time, kind: Self.kind(forKeyLabel: $0.key)) }
                : capture.keyPresses
        } else {
            keyPresses = []
        }
        clicks = settings.clicks ? capture.presses : []
        guard !keyPresses.isEmpty || !clicks.isEmpty else { return nil }
        var timeline = timeline
        timeline.segments = timeline.segments.map {
            var segment = $0
            segment.volume = 1
            segment.isMuted = false
            return segment
        }
        self.timeline = timeline
        keyboard = settings.keyboard
        mouse = settings.mouse
    }

    private static func kind(forKeyLabel label: String) -> RecordingKeyPress.Kind {
        switch label {
        case "space": .space
        case "\u{23CE}", "\u{2305}": .returnKey
        case "\u{232B}", "\u{2326}": .delete
        default: .key
        }
    }
}

// MARK: - Samples

/// One take, trimmed to its sound: it starts a hair before the transient,
/// so the transient lands on the moment it is placed at.
nonisolated struct InputSoundTake: Sendable {
    let left: [Float]
    let right: [Float]
    var frameCount: Int { left.count }
}

nonisolated struct InputSoundFile: Sendable {
    let presses: [InputSoundTake]
    let releases: [InputSoundTake]
}

nonisolated enum InputSoundBank {
    static let sampleRate: Double = 48_000

    /// Takes per file, from button-sounds' sprite data.
    private static let takeCounts: [String: Int] = [
        "hi75-soft": 7, "hi75-medium": 8, "hi75-hard": 6, "hi75-space": 6,
        "halo-soft": 6, "halo-hard": 6, "halo-space": 7, "halo-shift": 7,
        "uhk-soft": 6, "uhk-medium": 7, "uhk-space": 4,
        "asus-kbd-soft": 8, "asus-kbd-medium": 6, "asus-kbd-hard": 5, "asus-kbd-space": 6,
        "mx-master-3": 4, "rival-3": 7, "ergo-mx": 6, "asus-mouse": 7,
    ]

    private static let cache = Mutex<[String: InputSoundFile]>([:])

    static func file(_ name: String) -> InputSoundFile? {
        if let cached = cache.withLock({ $0[name] }) { return cached }
        guard let loaded = load(name) else { return nil }
        cache.withLock { $0[name] = loaded }
        return loaded
    }

    private static func load(_ name: String) -> InputSoundFile? {
        let resource = "InputSound-\(name)"
        guard let url = Bundle.main.url(forResource: resource, withExtension: "caf")
            ?? Bundle.main.url(forResource: resource, withExtension: "caf", subdirectory: "InputSounds"),
            let file = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false),
            file.length > 0,
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
            (try? file.read(into: buffer)) != nil,
            let channels = buffer.floatChannelData else { return nil }

        let frames = Int(buffer.frameLength)
        let left = Array(UnsafeBufferPointer(start: channels[0], count: frames))
        let right = buffer.format.channelCount > 1
            ? Array(UnsafeBufferPointer(start: channels[1], count: frames))
            : left
        let rate = file.processingFormat.sampleRate
        let count = takeCounts[name] ?? 4

        func take(from start: Double, length: Double) -> InputSoundTake? {
            let lower = Int(start * rate)
            let upper = min(frames, Int((start + length) * rate))
            guard upper - lower > 64 else { return nil }
            return trimmed(left: left[lower..<upper], right: right[lower..<upper], rate: rate)
        }

        var presses: [InputSoundTake] = []
        var releases: [InputSoundTake] = []
        for index in 1...count {
            let second = Double(index)
            if let press = take(from: second, length: 0.19) { presses.append(press) }
            if let release = take(from: second + 0.2, length: 0.79) { releases.append(release) }
        }
        guard !presses.isEmpty else { return nil }
        return InputSoundFile(presses: presses, releases: releases)
    }

    /// Cuts the silence around a take and resamples it to 48k if needed.
    private static func trimmed(left: ArraySlice<Float>, right: ArraySlice<Float>, rate: Double) -> InputSoundTake? {
        let base = left.startIndex
        var peak: Float = 0
        for index in left.indices {
            peak = max(peak, abs(left[index]), abs(right[index]))
        }
        guard peak > 0.002 else { return nil }
        let onsetLevel = max(peak * 0.06, 0.002)
        let tailLevel = max(peak * 0.003, 0.000_3)
        var onset = base
        while onset < left.endIndex, abs(left[onset]) < onsetLevel, abs(right[onset]) < onsetLevel { onset += 1 }
        var tail = left.endIndex - 1
        while tail > onset, abs(left[tail]) < tailLevel, abs(right[tail]) < tailLevel { tail -= 1 }

        let preRoll = Int(0.0015 * rate)
        let fadeTail = Int(0.006 * rate)
        let start = max(base, onset - preRoll)
        let end = min(left.endIndex, tail + fadeTail)
        guard end - start > 32 else { return nil }
        var outLeft = Array(left[start..<end])
        var outRight = Array(right[start..<end])

        // Never start or stop on a jump in the waveform.
        let fadeIn = min(Int(0.000_8 * rate), outLeft.count / 4)
        for index in 0..<fadeIn {
            let gain = Float(index) / Float(max(fadeIn, 1))
            outLeft[index] *= gain
            outRight[index] *= gain
        }
        let fadeOut = min(fadeTail, outLeft.count / 3)
        for index in 0..<fadeOut {
            let gain = Float(index) / Float(max(fadeOut, 1))
            outLeft[outLeft.count - 1 - index] *= gain
            outRight[outRight.count - 1 - index] *= gain
        }

        if abs(rate - sampleRate) > 1 {
            outLeft = resampled(outLeft, from: rate)
            outRight = resampled(outRight, from: rate)
        }
        return InputSoundTake(left: outLeft, right: outRight)
    }

    private static func resampled(_ samples: [Float], from rate: Double) -> [Float] {
        let ratio = rate / sampleRate
        let count = Int(Double(samples.count) / ratio)
        guard count > 1, samples.count > 1 else { return samples }
        return (0..<count).map { index in
            let position = Double(index) * ratio
            let lower = min(Int(position), samples.count - 2)
            let fraction = Float(position - Double(lower))
            return samples[lower] * (1 - fraction) + samples[lower + 1] * fraction
        }
    }
}

// MARK: - Plan

/// One sound in the track.
nonisolated struct InputSoundVoice: Sendable, Equatable {
    var time: TimeInterval
    var file: String
    var take: Int
    var isRelease: Bool
    var gain: Float
    /// -1 left ... 1 right.
    var pan: Float
}

/// Same seed, same sounds: preview and export must agree, and a render
/// must be reusable from the cache.
nonisolated fileprivate struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed ^ 0x9E37_79B9_7F4A_7C15 }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }

    mutating func range(_ lower: Double, _ upper: Double) -> Double { lower + (upper - lower) * unit() }

    /// Roughly normal, mean 0, deviation 1.
    mutating func gaussian() -> Double {
        (unit() + unit() + unit() + unit() - 2) * 1.732
    }
}

nonisolated enum InputSoundPlanner {
    /// A key run heard faster than this is made up rather than replayed:
    /// about 120 words a minute, as fast as a quick typist goes.
    static let fastestNaturalPace: Double = 11
    /// The pace a made-up run goes at, when the run it stands in for was
    /// faster still.
    static let fauxPace: Double = 9
    /// Keys closer than this in a sped-up clip blur into one.
    static let closestKeys: TimeInterval = 0.045
    /// A pause longer than this (on the recording's clock) ends a run.
    static let runGap: TimeInterval = 0.8

    struct HeardKey {
        var time: TimeInterval
        var hold: TimeInterval?
        var kind: RecordingKeyPress.Kind
    }

    static func voices(for recipe: RecordingInputSoundRecipe) -> [InputSoundVoice] {
        let ranges = StudioAudioComposer.editorRanges(for: recipe.timeline)
        var random = SeededRandom(seed: seed(for: recipe))
        var voices: [InputSoundVoice] = []
        if !recipe.keyPresses.isEmpty {
            let keys = heardKeys(recipe.keyPresses, timeline: recipe.timeline, ranges: ranges, random: &random)
            voices += typingVoices(keys, keyboard: recipe.keyboard, random: &random)
        }
        if !recipe.clicks.isEmpty {
            voices += clickVoices(recipe.clicks, mouse: recipe.mouse, timeline: recipe.timeline, ranges: ranges, random: &random)
        }
        return voices.sorted { $0.time < $1.time }
    }

    private static func seed(for recipe: RecordingInputSoundRecipe) -> UInt64 {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        func mix(_ value: UInt64) {
            hash ^= value
            hash &*= 0x0000_0100_0000_01B3
        }
        mix(UInt64(recipe.keyPresses.count))
        mix(UInt64(recipe.clicks.count))
        if let first = recipe.keyPresses.first { mix(first.time.bitPattern) }
        if let first = recipe.clicks.first { mix(first.time.bitPattern) }
        return hash
    }

    // MARK: Keys

    /// The presses as they are heard in the edited movie: cut where the
    /// picture is cut, and where a clip is sped up past natural typing,
    /// replaced by a run at a natural pace.
    fileprivate static func heardKeys(
        _ presses: [RecordingKeyPress],
        timeline: RecordingClipTimeline,
        ranges: [CMTimeRange],
        random: inout SeededRandom
    ) -> [HeardKey] {
        var heard: [HeardKey] = []
        for (segment, range) in zip(timeline.segments, ranges) {
            let rate = segment.rate
            let editorStart = range.start.seconds
            let editorEnd = range.end.seconds
            guard editorStart.isFinite, editorEnd.isFinite else { continue }
            let lower = firstIndex(in: presses, atOrAfter: segment.sourceStart)
            var upper = lower
            while upper < presses.count, presses[upper].time < segment.sourceEnd { upper += 1 }
            guard upper > lower else { continue }
            let inClip = presses[lower..<upper]

            func editorTime(_ source: TimeInterval) -> TimeInterval {
                min(editorEnd - 0.005, editorStart + (source - segment.sourceStart) / rate)
            }

            guard rate > 1.0001 else {
                for press in inClip {
                    heard.append(HeardKey(time: editorTime(press.time), hold: press.hold, kind: press.kind))
                }
                continue
            }

            // Sped up: a run at a time, each either kept (with its holds
            // shortened to match) or made up afresh.
            var runStart = inClip.startIndex
            while runStart < inClip.endIndex {
                var runEnd = runStart + 1
                while runEnd < inClip.endIndex, inClip[runEnd].time - inClip[runEnd - 1].time < runGap {
                    runEnd += 1
                }
                let run = inClip[runStart..<runEnd]
                runStart = runEnd

                let typed = run.filter { $0.kind != .modifier }
                let start = editorTime(run.first!.time)
                let end = editorTime(run.last!.time)
                let span = end - start
                let tightest = zip(run.dropFirst(), run).map { ($0.time - $1.time) / rate }.min() ?? .infinity
                let pace = run.count > 1 && span > 0 ? Double(run.count - 1) / span : 0
                if run.count < 3 || (pace <= fastestNaturalPace && tightest >= closestKeys) {
                    var last = -Double.infinity
                    for press in run where editorTime(press.time) - last >= closestKeys {
                        last = editorTime(press.time)
                        let hold = press.hold.map { max($0 / rate, 0.03) }
                        heard.append(HeardKey(time: last, hold: hold, kind: press.kind))
                    }
                    continue
                }
                heard += fauxRun(
                    from: start,
                    to: end,
                    standingInFor: typed.isEmpty ? Array(run) : typed,
                    sourcePace: Double(run.count - 1) / max(run.last!.time - run.first!.time, 0.001),
                    rate: rate,
                    random: &random
                )
            }
        }
        return heard
    }

    /// A believable run of typing from `start` to `end`: as fast as the
    /// original sped up, but never past a quick typist, with words, spaces
    /// and the irregular rhythm of real fingers. The run it stands in for
    /// lends it its shape: whether it had spaces, how it ended.
    private static func fauxRun(
        from start: TimeInterval,
        to end: TimeInterval,
        standingInFor original: [RecordingKeyPress],
        sourcePace: Double,
        rate: Double,
        random: inout SeededRandom
    ) -> [HeardKey] {
        let pace = min(fauxPace, max(sourcePace * rate, 4))
        let span = max(end - start, 0)
        let count = max(2, min(original.count, Int((span * pace).rounded()) + 1))
        let hasSpaces = original.contains { $0.kind == .space }
        let deleteShare = Double(original.filter { $0.kind == .delete }.count) / Double(max(original.count, 1))
        let endsWithReturn = original.last?.kind == .returnKey

        // Intervals first, shaped like typing, then fitted to the span.
        var kinds: [RecordingKeyPress.Kind] = []
        var gaps: [Double] = []
        var wordLeft = Int(random.range(2, 7))
        for index in 0..<count {
            var kind: RecordingKeyPress.Kind = .key
            if index == count - 1, endsWithReturn {
                kind = .returnKey
            } else if deleteShare > 0.5 {
                kind = .delete
            } else if hasSpaces, wordLeft <= 0, index > 0, index < count - 1 {
                kind = .space
                wordLeft = Int(random.range(2, 8))
            } else {
                wordLeft -= 1
            }
            kinds.append(kind)
            if index > 0 {
                // Log-normal gaps: mostly even, now and then a stumble.
                var gap = exp(random.gaussian() * 0.32)
                if kind == .space || kinds[index - 1] == .space { gap *= 1.25 }
                if kind == .returnKey { gap *= 1.6 }
                gaps.append(gap)
            }
        }
        let total = gaps.reduce(0, +)
        let fittedSpan = max(span, Double(count - 1) / pace * 0.6)
        let scale = total > 0 ? fittedSpan / total : 0

        var keys: [HeardKey] = []
        var time = start
        for index in 0..<count {
            if index > 0 { time += gaps[index - 1] * scale }
            let gapAfter = index < gaps.count ? gaps[index] * scale : 0.12
            let hold = min(random.range(0.055, 0.095), max(gapAfter * 0.7, 0.03))
            keys.append(HeardKey(time: time, hold: hold, kind: kinds[index]))
        }
        return keys
    }

    private static func firstIndex(in presses: [RecordingKeyPress], atOrAfter time: TimeInterval) -> Int {
        var low = 0
        var high = presses.count
        while low < high {
            let mid = (low + high) / 2
            if presses[mid].time < time { low = mid + 1 } else { high = mid }
        }
        return low
    }

    /// How each heard key sounds. The pace sets how hard keys land, so it
    /// follows the typist: a hunted-for key is struck firmly, a flowing
    /// run is light, and the first key after a pause gets a little accent.
    private static func typingVoices(
        _ keys: [HeardKey],
        keyboard: RecordingKeyboardSound,
        random: inout SeededRandom
    ) -> [InputSoundVoice] {
        var voices: [InputSoundVoice] = []
        voices.reserveCapacity(keys.count * 2)
        var lastTake: [String: Int] = [:]
        var pace: Double?
        var previous: TimeInterval?

        func take(in file: String, release: Bool) -> Int? {
            guard let sound = InputSoundBank.file(file) else { return nil }
            let count = release ? sound.releases.count : sound.presses.count
            guard count > 0 else { return nil }
            let key = release ? file + "~" : file
            var pick = Int(random.unit() * Double(count)) % count
            if count > 1, pick == lastTake[key] { pick = (pick + 1 + Int(random.unit() * Double(count - 1))) % count }
            lastTake[key] = pick
            return pick
        }

        for key in keys {
            let gap = previous.map { key.time - $0 } ?? 2
            previous = key.time
            let isModifier = key.kind == .modifier
            if !isModifier {
                // Smoothed, so one quick pair inside a slow passage doesn't
                // flip the whole feel.
                let clamped = min(max(gap, 0.04), 1.2)
                pace = pace.map { $0 * 0.6 + clamped * 0.4 } ?? clamped
            }
            let smoothed = pace ?? 0.4
            // 0 is a fast flowing run, 1 a slow deliberate press.
            var intensity = min(max((smoothed - 0.11) / (0.42 - 0.11), 0), 1)
            if gap > 1.2 { intensity = min(1, intensity + 0.18) }

            let file: String
            var gain: Float
            var pan: Float
            switch key.kind {
            case .key:
                let layers = keyboard.layers
                let position = intensity * Double(layers.count - 1) + random.range(-0.4, 0.4)
                file = layers[min(max(Int(position.rounded()), 0), layers.count - 1)]
                gain = Float(0.62 + 0.38 * intensity)
                pan = Float(random.range(-0.2, 0.2))
            case .space:
                file = keyboard.stabilized
                gain = Float(0.72 + 0.25 * intensity)
                pan = Float(random.range(-0.04, 0.04))
            case .returnKey:
                file = keyboard.stabilized
                gain = Float(0.82 + 0.18 * intensity)
                pan = 0.24
            case .delete:
                file = keyboard.stabilized
                gain = Float(0.6 + 0.25 * intensity)
                pan = 0.2
            case .modifier:
                file = keyboard.modifier
                gain = 0.42
                pan = -0.26
            }
            // About ±1.5 dB, so no two presses are quite alike.
            gain *= Float(pow(10, random.gaussian() * 0.06 / 2))

            if let press = take(in: file, release: false) {
                voices.append(InputSoundVoice(time: key.time, file: file, take: press, isRelease: false, gain: gain, pan: pan))
            }
            let hold = key.hold ?? random.range(0.07, 0.11)
            if let release = take(in: file, release: true) {
                // Releases are quieter, and quieter still when typing fast:
                // fingers lift off before the key springs back hard.
                let releaseGain = gain * Float(0.42 + 0.33 * intensity)
                voices.append(InputSoundVoice(
                    time: key.time + max(hold, 0.025),
                    file: file,
                    take: release,
                    isRelease: true,
                    gain: releaseGain,
                    pan: pan
                ))
            }
        }
        return voices
    }

    // MARK: Clicks

    private static func clickVoices(
        _ presses: [PointerPressEvent],
        mouse: RecordingMouseSound,
        timeline: RecordingClipTimeline,
        ranges: [CMTimeRange],
        random: inout SeededRandom
    ) -> [InputSoundVoice] {
        let file = mouse.file
        guard let sound = InputSoundBank.file(file) else { return [] }
        var voices: [InputSoundVoice] = []
        var lastPress = -1
        var lastRelease = -1
        var lastHeard = -Double.infinity

        func pick(_ count: Int, avoiding last: inout Int) -> Int {
            guard count > 1 else { return 0 }
            var choice = Int(random.unit() * Double(count)) % count
            if choice == last { choice = (choice + 1) % count }
            last = choice
            return choice
        }

        for (index, press) in presses.enumerated() where press.phase == .down {
            guard let (segmentIndex, time) = editorTime(of: press.time, timeline: timeline, ranges: ranges),
                  time - lastHeard >= 0.05 else { continue }
            lastHeard = time
            let segment = timeline.segments[segmentIndex]
            let release = presses[(index + 1)...].first { $0.button == press.button && $0.phase == .up }
            var hold = release.map { $0.time - press.time } ?? 0.09
            if let release, release.time >= segment.sourceEnd {
                // Released after the cut: the release lands just after.
                hold = min(hold, 0.12)
            }
            hold = max(hold / segment.rate, 0.04)

            let isSecondary = press.button != 0
            var gain: Float = isSecondary ? 0.72 : 0.85
            gain *= Float(pow(10, random.gaussian() * 0.05 / 2))
            let pan = Float(0.18 + random.range(-0.05, 0.05))
            if !sound.presses.isEmpty {
                voices.append(InputSoundVoice(
                    time: time, file: file, take: pick(sound.presses.count, avoiding: &lastPress),
                    isRelease: false, gain: gain, pan: pan
                ))
            }
            if !sound.releases.isEmpty {
                voices.append(InputSoundVoice(
                    time: time + hold, file: file, take: pick(sound.releases.count, avoiding: &lastRelease),
                    isRelease: true, gain: gain * 0.7, pan: pan
                ))
            }
        }
        return voices
    }

    /// Where a moment of the recording is heard, if it survives the cut.
    private static func editorTime(
        of source: TimeInterval,
        timeline: RecordingClipTimeline,
        ranges: [CMTimeRange]
    ) -> (Int, TimeInterval)? {
        for (index, (segment, range)) in zip(timeline.segments, ranges).enumerated()
        where source >= segment.sourceStart && source < segment.sourceEnd {
            let time = range.start.seconds + (source - segment.sourceStart) / segment.rate
            guard time.isFinite else { return nil }
            return (index, min(time, range.end.seconds - 0.005))
        }
        return nil
    }
}

// MARK: - Mixing

nonisolated enum InputSoundMixer {
    struct Placed {
        let take: InputSoundTake
        let start: Int
        let gainLeft: Float
        let gainRight: Float
        var end: Int { start + take.frameCount }
    }

    static func place(_ voices: [InputSoundVoice], sampleRate: Double) -> [Placed] {
        voices.compactMap { voice in
            guard voice.time.isFinite, voice.time >= 0, let file = InputSoundBank.file(voice.file) else { return nil }
            let takes = voice.isRelease ? file.releases : file.presses
            guard takes.indices.contains(voice.take) else { return nil }
            // Equal power, with the middle at full level on both sides.
            let angle = Double(min(max(voice.pan, -1), 1) + 1) * .pi / 4
            return Placed(
                take: takes[voice.take],
                start: Int((voice.time * sampleRate).rounded()),
                gainLeft: voice.gain * Float(cos(angle) * 2.squareRoot()),
                gainRight: voice.gain * Float(sin(angle) * 2.squareRoot())
            )
        }.sorted { $0.start < $1.start }
    }

    /// Adds every placed sound overlapping `[start, start + count)` into the
    /// two channels. `cursor` walks `placed` across calls in time order.
    static func mix(
        _ placed: [Placed],
        cursor: inout Int,
        active: inout [Int],
        start: Int,
        count: Int,
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>
    ) {
        let end = start + count
        while cursor < placed.count, placed[cursor].start < end {
            active.append(cursor)
            cursor += 1
        }
        active.removeAll { placed[$0].end <= start }
        // Most of a take is silence: only what a sound touched needs work.
        var touchedFrom = end
        var touchedTo = start
        for index in active {
            let voice = placed[index]
            let from = max(start, voice.start)
            let to = min(end, voice.end)
            guard to > from else { continue }
            touchedFrom = min(touchedFrom, from)
            touchedTo = max(touchedTo, to)
            let length = vDSP_Length(to - from)
            let source = from - voice.start
            let target = from - start
            var gainLeft = voice.gainLeft
            var gainRight = voice.gainRight
            voice.take.left.withUnsafeBufferPointer { takeLeft in
                vDSP_vsma(takeLeft.baseAddress! + source, 1, &gainLeft, left + target, 1, left + target, 1, length)
            }
            voice.take.right.withUnsafeBufferPointer { takeRight in
                vDSP_vsma(takeRight.baseAddress! + source, 1, &gainRight, right + target, 1, right + target, 1, length)
            }
        }
        // Piled-up sounds bend gently instead of clipping.
        guard touchedTo > touchedFrom else { return }
        let touched = vDSP_Length(touchedTo - touchedFrom)
        var peakLeft: Float = 0
        var peakRight: Float = 0
        vDSP_maxmgv(left + (touchedFrom - start), 1, &peakLeft, touched)
        vDSP_maxmgv(right + (touchedFrom - start), 1, &peakRight, touched)
        guard max(peakLeft, peakRight) > 0.9 else { return }
        for frame in (touchedFrom - start)..<(touchedTo - start) {
            left[frame] = softLimit(left[frame])
            right[frame] = softLimit(right[frame])
        }
    }

    @inline(__always)
    private static func softLimit(_ value: Float) -> Float {
        let magnitude = abs(value)
        guard magnitude > 0.9 else { return value }
        let bent = 0.9 + 0.1 * tanh((magnitude - 0.9) / 0.1)
        return value < 0 ? -bent : bent
    }
}

// MARK: - Render

nonisolated enum RecordingInputSoundRenderer {
    /// Bump when the planner or the samples change, so cached renders of
    /// the old sound are not reused.
    private static let renderVersion: UInt64 = 1
    private static let keptRenders = 16

    /// The rendered input track for a recipe, from the cache when it was
    /// made before. Nil when it holds no sound.
    static func render(_ recipe: RecordingInputSoundRecipe) async throws -> URL? {
        try await Task.detached(priority: .userInitiated) {
            try renderNow(recipe)
        }.value
    }

    private static func renderNow(_ recipe: RecordingInputSoundRecipe) throws -> URL? {
        let voices = InputSoundPlanner.voices(for: recipe)
        guard !voices.isEmpty else { return nil }
        let duration = StudioAudioComposer.editorRanges(for: recipe.timeline).last?.end.seconds ?? 0
        guard duration.isFinite, duration > 0.01 else { return nil }

        let directory = try cacheDirectory()
        let url = directory.appendingPathComponent(String(format: "%016llx.caf", key(for: voices, duration: duration)))
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: url.path) {
            try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
            return url
        }

        let sampleRate = InputSoundBank.sampleRate
        let placed = InputSoundMixer.place(voices, sampleRate: sampleRate)
        let totalFrames = Int((duration * sampleRate).rounded(.up))
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else { return nil }
        let temporary = directory.appendingPathComponent("\(UUID().uuidString).partial.caf")
        do {
            // Lossless, so the clicks keep their edges; long silences
            // between them cost next to nothing.
            let file = try AVAudioFile(
                forWriting: temporary,
                settings: [
                    AVFormatIDKey: kAudioFormatAppleLossless,
                    AVSampleRateKey: sampleRate,
                    AVNumberOfChannelsKey: 2,
                    AVEncoderBitDepthHintKey: 16,
                ],
                commonFormat: .pcmFormatFloat32,
                interleaved: false
            )
            let chunk = 32_768
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunk)),
                  let channels = buffer.floatChannelData else { return nil }
            var cursor = 0
            var active: [Int] = []
            var position = 0
            while position < totalFrames {
                let count = min(chunk, totalFrames - position)
                channels[0].update(repeating: 0, count: count)
                channels[1].update(repeating: 0, count: count)
                InputSoundMixer.mix(
                    placed, cursor: &cursor, active: &active,
                    start: position, count: count,
                    left: channels[0], right: channels[1]
                )
                buffer.frameLength = AVAudioFrameCount(count)
                try file.write(from: buffer)
                position += count
            }
        } catch {
            try? fileManager.removeItem(at: temporary)
            throw error
        }

        if fileManager.fileExists(atPath: url.path) {
            try? fileManager.removeItem(at: temporary)
        } else {
            try fileManager.moveItem(at: temporary, to: url)
        }
        prune(directory)
        return url
    }

    private static func cacheDirectory() throws -> URL {
        let caches = try FileManager.default.url(
            for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        let directory = caches
            .appendingPathComponent("Screendrop", isDirectory: true)
            .appendingPathComponent("Input Sounds", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// FNV-1a over what is heard, so a render is reused whenever the same
    /// sounds land at the same moments.
    private static func key(for voices: [InputSoundVoice], duration: TimeInterval) -> UInt64 {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        func mix(_ value: UInt64) {
            var value = value
            for _ in 0..<8 {
                hash ^= value & 0xFF
                hash &*= 0x0000_0100_0000_01B3
                value >>= 8
            }
        }
        mix(renderVersion)
        mix(UInt64(bitPattern: Int64((duration * InputSoundBank.sampleRate).rounded())))
        for voice in voices {
            mix(UInt64(bitPattern: Int64((voice.time * InputSoundBank.sampleRate).rounded())))
            for byte in voice.file.utf8 { mix(UInt64(byte)) }
            mix(UInt64(voice.take) << 1 | (voice.isRelease ? 1 : 0))
            mix(UInt64(voice.gain.bitPattern) << 32 | UInt64(voice.pan.bitPattern))
        }
        return hash
    }

    private static func prune(_ directory: URL) {
        let fileManager = FileManager.default
        guard let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else { return }
        var renders: [(name: String, date: Date)] = []
        for name in names {
            let url = directory.appendingPathComponent(name)
            guard let date = (try? fileManager.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date else {
                continue
            }
            if name.hasSuffix(".partial.caf") {
                // Half-written files older than a minute were abandoned.
                if date.timeIntervalSinceNow < -60 { try? fileManager.removeItem(at: url) }
            } else {
                renders.append((name, date))
            }
        }
        for render in renders.sorted(by: { $0.date > $1.date }).dropFirst(keptRenders) {
            try? fileManager.removeItem(at: directory.appendingPathComponent(render.name))
        }
    }
}

// MARK: - Preview

/// Plays a few seconds of a sound in the inspector, so a keyboard or a
/// mouse can be picked by ear.
@MainActor
final class RecordingInputSoundPreview {
    static let shared = RecordingInputSoundPreview()

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var isAttached = false
    private var stopTask: Task<Void, Never>?

    func play(keyboard: RecordingKeyboardSound, volume: Double) {
        // Someone typing "hello world" and hitting return.
        var time: TimeInterval = 0.05
        var presses: [RecordingKeyPress] = []
        let pattern: [RecordingKeyPress.Kind] = [.key, .key, .key, .key, .key, .space, .key, .key, .key, .key, .key, .returnKey]
        var random = SeededRandom(seed: UInt64(Date().timeIntervalSince1970 * 1000))
        for (index, kind) in pattern.enumerated() {
            presses.append(RecordingKeyPress(time: time, hold: random.range(0.06, 0.1), kind: kind))
            time += index == pattern.count - 2 ? 0.32 : 0.11 * exp(random.gaussian() * 0.3)
        }
        play(recipeFor: presses, clicks: [], keyboard: keyboard, mouse: .office, duration: time + 0.6, volume: volume)
    }

    func play(mouse: RecordingMouseSound, volume: Double) {
        let clicks = [0.05, 0.42, 0.56].flatMap { start in
            [
                PointerPressEvent(time: start, x: 0.5, y: 0.5, button: 0, phase: .down),
                PointerPressEvent(time: start + 0.08, x: 0.5, y: 0.5, button: 0, phase: .up),
            ]
        }
        play(recipeFor: [], clicks: clicks, keyboard: .thock, mouse: mouse, duration: 1.3, volume: volume)
    }

    private func play(
        recipeFor presses: [RecordingKeyPress],
        clicks: [PointerPressEvent],
        keyboard: RecordingKeyboardSound,
        mouse: RecordingMouseSound,
        duration: TimeInterval,
        volume: Double
    ) {
        var capture = PointerCaptureFile()
        capture.keyPresses = presses
        capture.presses = clicks
        var settings = RecordingInputSoundSettings()
        settings.typing = !presses.isEmpty
        settings.clicks = !clicks.isEmpty
        settings.keyboard = keyboard
        settings.mouse = mouse
        let segment = RecordingClipSegment(id: UUID(), sourceStart: 0, sourceEnd: duration, speed: 1)
        guard let recipe = RecordingInputSoundRecipe(
            capture: capture,
            timeline: RecordingClipTimeline(segments: [segment]),
            settings: settings
        ) else { return }

        let sampleRate = InputSoundBank.sampleRate
        let placed = InputSoundMixer.place(InputSoundPlanner.voices(for: recipe), sampleRate: sampleRate)
        let frames = Int(duration * sampleRate)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let channels = buffer.floatChannelData else { return }
        channels[0].update(repeating: 0, count: frames)
        channels[1].update(repeating: 0, count: frames)
        var cursor = 0
        var active: [Int] = []
        InputSoundMixer.mix(placed, cursor: &cursor, active: &active, start: 0, count: frames, left: channels[0], right: channels[1])
        buffer.frameLength = AVAudioFrameCount(frames)

        if !isAttached {
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            isAttached = true
        }
        player.stop()
        player.volume = Float(min(max(volume, 0), 1))
        do {
            if !engine.isRunning { try engine.start() }
        } catch {
            return
        }
        player.scheduleBuffer(buffer, at: nil, options: .interrupts)
        player.play()

        // The engine holds the output device only while something plays.
        stopTask?.cancel()
        stopTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration + 0.3))
            guard let self, !Task.isCancelled else { return }
            self.player.stop()
            self.engine.stop()
        }
    }
}
