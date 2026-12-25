//
//  PointerCaptureFile.swift
//  Screendrop
//
//  The recorded input timeline (input.json): where the pointer went, what was
//  clicked and typed, and the pointer's own artwork.
//

import Foundation

/// Sidecar of everything the user did during the recording, on the screen
/// movie's timeline. Coordinates are normalized (0...1) with a top-left
/// origin so they stay valid at any render resolution.
nonisolated struct PointerCaptureFile: Codable, Sendable, Equatable {
    static let currentFormatVersion = 1

    var formatVersion = Self.currentFormatVersion
    var travel: [PointerTravelSample] = []
    var presses: [PointerPressEvent] = []
    var keystrokes: [RecordingKeystrokeEvent] = []
    /// Every key press, typing included, as timing alone: when it went
    /// down, how long it was held and what kind of key it was. Never which
    /// key. Drives Studio's typing sounds.
    var keyPresses: [RecordingKeyPress] = []
    var artwork: [PointerArtwork] = []
    /// Prevents deterministic cleanup from being applied repeatedly when the
    /// same sidecar passes through Studio, flattening, and export builders.
    var isSanitized = false
}

/// A completed keyboard chord captured during recording: a special key press
/// (Tab, Esc, arrows, …), a modifier shortcut (⌘C), or a single key (W),
/// marked `isPlainKey`. Single keys are never recorded from password fields
/// or terminals. Labels are display-ready strings so Studio and export
/// render exactly what was captured without re-deriving key names.
nonisolated struct RecordingKeystrokeEvent: Codable, Sendable, Equatable {
    /// Seconds on the screen movie timeline.
    var time: TimeInterval
    /// Held modifier symbols in keyboard order, e.g. ["⌃", "⌘"].
    var modifiers: [String] = []
    /// The trigger key's label, e.g. "K", "⇥", "esc".
    var key: String
    /// A key pressed on its own, like a game control, shown only when the
    /// project asks for single keys. Nil for shortcuts and special keys.
    var isPlainKey: Bool?
}

/// One key press, recorded for its sound and nothing else: the key itself
/// is never stored, only whether it is an ordinary key or one of the big
/// stabilized ones that sound different.
nonisolated struct RecordingKeyPress: Codable, Sendable, Hashable {
    enum Kind: String, Codable, Sendable {
        case key
        case space
        case returnKey = "return"
        case delete
        case modifier
    }

    /// Seconds on the screen movie timeline.
    var time: TimeInterval
    /// Seconds until the key came back up; nil when the release was never
    /// seen (the recording stopped while it was held).
    var hold: TimeInterval?
    var kind: Kind = .key

    private enum CodingKeys: String, CodingKey {
        case time, hold, kind
    }

    init(time: TimeInterval, hold: TimeInterval? = nil, kind: Kind = .key) {
        self.time = time
        self.hold = hold
        self.kind = kind
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        time = try container.decode(TimeInterval.self, forKey: .time)
        hold = try container.decodeIfPresent(TimeInterval.self, forKey: .hold)
        // A kind a later version adds still decodes, as an ordinary key.
        kind = (try? container.decodeIfPresent(String.self, forKey: .kind))
            .flatMap { $0.flatMap(Kind.init(rawValue:)) } ?? .key
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(time, forKey: .time)
        try container.encodeIfPresent(hold, forKey: .hold)
        try container.encode(kind.rawValue, forKey: .kind)
    }
}

nonisolated struct PointerTravelSample: Codable, Sendable, Equatable {
    enum PointerTravelKind: String, Codable, Sendable {
        case move
        case drag
    }

    /// Seconds on the screen movie timeline.
    var time: TimeInterval
    var x: Double
    var y: Double
    var kind: PointerTravelKind = .move
    /// References an entry in `PointerCaptureFile.artwork`. A nil ID means
    /// the renderer should use an AppKit-provided system arrow.
    var artworkID: String? = nil
}

nonisolated struct PointerPressEvent: Codable, Sendable, Equatable {
    enum PressPhase: String, Codable, Sendable {
        case down
        case up
    }

    var time: TimeInterval
    var x: Double
    var y: Double
    var button: Int
    var phase: PressPhase
    /// Pointer appearance active when the button event was captured.
    var artworkID: String? = nil
}

/// A captured pointer image embedded in input.json. `Data` is encoded as a
/// base-64 JSON string by Foundation's Codable implementation.
nonisolated struct PointerArtwork: Codable, Sendable, Equatable {
    nonisolated struct Point: Codable, Sendable, Equatable {
        var x: Double
        var y: Double
    }

    nonisolated struct Size: Codable, Sendable, Equatable {
        var width: Double
        var height: Double
    }

    var artworkID: String
    var imageData: Data
    /// Anchor point in the captured artwork's reference-size coordinate space.
    var anchorPoint: Point
    var referenceSize: Size
    /// Whether the drawn pointer leans as it moves. Only arrows do; it is
    /// decided when the Studio styles the artwork, never stored.
    var leans = false

    private enum CodingKeys: String, CodingKey {
        case artworkID, imageData, anchorPoint, referenceSize
    }
}

nonisolated extension PointerCaptureFile {
    private enum CodingKeys: String, CodingKey {
        case formatVersion
        case travel
        case presses
        case keystrokes
        case keyPresses
        case artwork
        case isSanitized
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        formatVersion = try container.decodeIfPresent(Int.self, forKey: .formatVersion) ?? 1
        travel = try container.decodeIfPresent([PointerTravelSample].self, forKey: .travel) ?? []
        presses = try container.decodeIfPresent([PointerPressEvent].self, forKey: .presses) ?? []
        keystrokes = try container.decodeIfPresent(
            [RecordingKeystrokeEvent].self,
            forKey: .keystrokes
        ) ?? []
        // One unreadable press must not cost the whole input timeline.
        keyPresses = (try? container.decodeIfPresent(
            [RecordingKeyPress].self,
            forKey: .keyPresses
        )) ?? []
        artwork = try container.decodeIfPresent(
            [PointerArtwork].self,
            forKey: .artwork
        ) ?? []
        isSanitized = try container.decodeIfPresent(Bool.self, forKey: .isSanitized) ?? false
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(formatVersion, forKey: .formatVersion)
        try container.encode(travel, forKey: .travel)
        try container.encode(presses, forKey: .presses)
        try container.encode(keystrokes, forKey: .keystrokes)
        if !keyPresses.isEmpty {
            try container.encode(keyPresses, forKey: .keyPresses)
        }
        try container.encode(artwork, forKey: .artwork)
        try container.encode(isSanitized, forKey: .isSanitized)
    }
}

nonisolated extension PointerTravelSample {
    private enum CodingKeys: String, CodingKey {
        case time
        case x
        case y
        case kind
        case artworkID
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        time = try container.decode(TimeInterval.self, forKey: .time)
        x = try container.decode(Double.self, forKey: .x)
        y = try container.decode(Double.self, forKey: .y)
        kind = try container.decodeIfPresent(
            PointerTravelKind.self,
            forKey: .kind
        ) ?? .move
        artworkID = try container.decodeIfPresent(String.self, forKey: .artworkID)
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(time, forKey: .time)
        try container.encode(x, forKey: .x)
        try container.encode(y, forKey: .y)
        try container.encode(kind, forKey: .kind)
        try container.encodeIfPresent(artworkID, forKey: .artworkID)
    }
}
