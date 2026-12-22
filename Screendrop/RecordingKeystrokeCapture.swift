//
//  RecordingKeystrokeCapture.swift
//  Screendrop
//
//  Captures keyboard shortcuts during recording as timestamped events on the
//  host clock, mirroring PointerActivityRecorder. Nothing is drawn while
//  recording - Studio decides later whether (and where) the captured chords
//  appear in the preview and export.
//
//  Special keys (Tab, Esc, arrows, F-keys, …) and modifier shortcuts
//  (⌘C, ⌃⌥→, …) are recorded as chords. A key pressed on its own (a game's
//  W, a single-key command) is recorded as a single key, which Studio
//  shows only when asked to. Keys typed into a password field (secure
//  input) or a terminal are never recorded as text. Every press is also
//  kept as its timing and kind (key, space, return, delete, modifier) for
//  Studio's typing sounds and for hiding the pointer while typing.
//

import AppKit
import Carbon.HIToolbox
import Foundation

@MainActor
final class RecordingKeystrokeRecorder {
    private struct CapturedKeystroke {
        let uptime: TimeInterval
        let modifiers: [String]
        let key: String
        let isPlainKey: Bool
    }

    private struct PauseInterval {
        let start: TimeInterval
        let end: TimeInterval
    }

    private var events: [CapturedKeystroke] = []
    /// Press timing for typing sounds, on the host clock; `hold` is filled
    /// in when the key comes back up.
    private var presses: [RecordingKeyPress] = []
    /// The press each held key started, by key code.
    private var heldPresses: [UInt16: Int] = [:]
    private var pauseStartedUptime: TimeInterval?
    private var pauseIntervals: [PauseInterval] = []
    private var isCapturing = false

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var globalMonitor: Any?
    private var localMonitor: Any?

    private var lastModifierFlags: NSEvent.ModifierFlags = []
    /// Same physical keystroke can arrive from both the CGEventTap and the
    /// NSEvent monitors. Drop duplicates within `duplicateEventWindow`.
    private var lastProcessedEventTimes: [Int: TimeInterval] = [:]
    private static let duplicateEventWindow: TimeInterval = 0.05

    func start() {
        stop()
        events = []
        presses = []
        heldPresses = [:]
        pauseStartedUptime = nil
        pauseIntervals = []
        lastModifierFlags = []
        lastProcessedEventTimes = [:]
        isCapturing = true

        // Listen access is already requested by the pointer recorder at the
        // same moment; asking again is a no-op when granted.
        if !CGPreflightListenEventAccess() {
            _ = CGRequestListenEventAccess()
        }
        installEventTap()

        let mask: NSEvent.EventTypeMask = [.keyDown, .keyUp, .flagsChanged]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handle(event)
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handle(event)
            return event
        }
    }

    func stop() {
        isCapturing = false
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: false)
        }
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        if let eventTap {
            CFMachPortInvalidate(eventTap)
        }
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
        }
        eventTap = nil
        runLoopSource = nil
        globalMonitor = nil
        localMonitor = nil
        lastModifierFlags = []
        lastProcessedEventTimes = [:]
        heldPresses = [:]
    }

    func pause() {
        guard pauseStartedUptime == nil else { return }
        pauseStartedUptime = ProcessInfo.processInfo.systemUptime
    }

    func resume() {
        guard let pauseStartedUptime else { return }
        pauseIntervals.append(PauseInterval(
            start: pauseStartedUptime,
            end: ProcessInfo.processInfo.systemUptime
        ))
        self.pauseStartedUptime = nil
    }

    /// Converts raw host-clock events onto the written movie timeline, like
    /// PointerActivityRecorder.finish. Pause offsets are computed per event.
    func finish(sessionStartUptime: TimeInterval, duration: TimeInterval) -> [RecordingKeystrokeEvent] {
        var completedPauses = pauseIntervals
        if let pauseStartedUptime {
            completedPauses.append(PauseInterval(
                start: pauseStartedUptime,
                end: ProcessInfo.processInfo.systemUptime
            ))
        }

        let mapped = events.compactMap { event -> RecordingKeystrokeEvent? in
            let precedingPauseDuration = completedPauses.reduce(0.0) { total, interval in
                guard event.uptime > interval.start else { return total }
                return total + max(0, min(event.uptime, interval.end) - interval.start)
            }
            let time = event.uptime - sessionStartUptime - precedingPauseDuration
            guard time >= 0, time <= duration + 0.5 else { return nil }
            return RecordingKeystrokeEvent(
                time: min(time, duration),
                modifiers: event.modifiers,
                key: event.key,
                isPlainKey: event.isPlainKey ? true : nil
            )
        }

        events = []
        return mapped
    }

    /// Key press timing on the written movie timeline, for typing sounds.
    /// Call after `finish`, which it shares the pause bookkeeping with.
    func finishPresses(sessionStartUptime: TimeInterval, duration: TimeInterval) -> [RecordingKeyPress] {
        var completedPauses = pauseIntervals
        if let pauseStartedUptime {
            completedPauses.append(PauseInterval(
                start: pauseStartedUptime,
                end: ProcessInfo.processInfo.systemUptime
            ))
        }
        let mapped = presses.compactMap { press -> RecordingKeyPress? in
            let precedingPauseDuration = completedPauses.reduce(0.0) { total, interval in
                guard press.time > interval.start else { return total }
                return total + max(0, min(press.time, interval.end) - interval.start)
            }
            let time = press.time - sessionStartUptime - precedingPauseDuration
            guard time >= 0, time <= duration else { return nil }
            return RecordingKeyPress(time: time, hold: press.hold, kind: press.kind)
        }

        presses = []
        heldPresses = [:]
        pauseIntervals = []
        pauseStartedUptime = nil
        return mapped
    }

    // MARK: - Event sources

    /// Listen-only session-level CGEventTap. Required to observe Tab and a
    /// few other keys NSEvent's global monitor doesn't reliably deliver.
    private func installEventTap() {
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)

        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { _, type, cgEvent, refcon in
            guard let refcon else { return Unmanaged.passUnretained(cgEvent) }

            let recorder = Unmanaged<RecordingKeystrokeRecorder>
                .fromOpaque(refcon)
                .takeUnretainedValue()

            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                MainActor.assumeIsolated {
                    if let tap = recorder.eventTap {
                        CGEvent.tapEnable(tap: tap, enable: true)
                    }
                }
                return Unmanaged.passUnretained(cgEvent)
            }

            if let nsEvent = NSEvent(cgEvent: cgEvent) {
                DispatchQueue.main.async {
                    recorder.handle(nsEvent)
                }
            }
            return Unmanaged.passUnretained(cgEvent)
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: userInfo
        ) else {
            NSLog("[Screendrop] Keystroke event tap unavailable; using NSEvent monitors only.")
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        eventTap = tap
        runLoopSource = source
    }

    private func handle(_ event: NSEvent) {
        guard isCapturing else { return }
        let uptime = event.timestamp > 0 ? event.timestamp : ProcessInfo.processInfo.systemUptime

        let dedupeKey = (Int(event.type.rawValue) << 16) | Int(event.keyCode)
        if let lastTime = lastProcessedEventTimes[dedupeKey],
           uptime - lastTime < Self.duplicateEventWindow {
            return
        }
        lastProcessedEventTimes[dedupeKey] = uptime

        switch event.type {
        case .flagsChanged:
            let currentFlags = event.modifierFlags.intersection(Self.trackedModifierMask)
            let changedFlags = currentFlags.symmetricDifference(lastModifierFlags)
            lastModifierFlags = currentFlags

            if let flag = Self.modifierFlag(for: event.keyCode) {
                if flag == .capsLock {
                    // Caps Lock reports a toggle, not a press and release.
                    pressDown(keyCode: event.keyCode, kind: .modifier, uptime: uptime)
                    pressUp(keyCode: event.keyCode, uptime: uptime + 0.09)
                } else if currentFlags.contains(flag) {
                    pressDown(keyCode: event.keyCode, kind: .modifier, uptime: uptime)
                } else {
                    pressUp(keyCode: event.keyCode, uptime: uptime)
                }
            }

            // Caps Lock toggles in/out - record the toggle as its own event.
            if changedFlags.contains(.capsLock) {
                record(modifiers: [], key: "⇪", uptime: uptime)
            }

        case .keyUp:
            pressUp(keyCode: event.keyCode, uptime: uptime)

        case .keyDown:
            // Skip auto-repeats so a held key doesn't spam the timeline.
            guard !event.isARepeat else { return }
            pressDown(keyCode: event.keyCode, kind: Self.pressKind(for: event.keyCode), uptime: uptime)

            let modifiers = Self.effectiveModifiers(
                rawFlags: event.modifierFlags,
                triggerKeyCode: event.keyCode
            )

            if let special = Self.specialKeyLabel(for: event.keyCode) {
                record(
                    modifiers: Self.modifierSymbols(for: modifiers),
                    key: special,
                    uptime: uptime
                )
                return
            }

            // Shift alone is just typing a capital letter, so it never forms
            // a recorded chord.
            let chordModifiers = modifiers.subtracting(.shift)
            guard let raw = event.charactersIgnoringModifiers,
                  let first = raw.first,
                  !first.isWhitespace,
                  !first.isNewline else {
                return
            }
            // A key on its own, unless it may be a password or a command.
            if chordModifiers.isEmpty {
                guard first.isLetter || first.isNumber || first.isPunctuation || first.isSymbol,
                      !Self.keysArePrivate() else {
                    return
                }
                record(
                    modifiers: [],
                    key: String(first).uppercased(),
                    uptime: uptime,
                    isPlainKey: true
                )
                return
            }
            record(
                modifiers: Self.modifierSymbols(for: modifiers),
                key: String(first).uppercased(),
                uptime: uptime
            )

        default:
            break
        }
    }

    private func record(modifiers: [String], key: String, uptime: TimeInterval, isPlainKey: Bool = false) {
        guard pauseStartedUptime == nil else { return }
        events.append(CapturedKeystroke(uptime: uptime, modifiers: modifiers, key: key, isPlainKey: isPlainKey))
        if events.count > 4_000 {
            events.removeFirst(events.count - 4_000)
        }
    }

    private func pressDown(keyCode: UInt16, kind: RecordingKeyPress.Kind, uptime: TimeInterval) {
        guard pauseStartedUptime == nil else { return }
        // A down with no up seen (the release went to a secure field, say)
        // still gets a natural release rather than none.
        if let open = heldPresses[keyCode], presses.indices.contains(open), presses[open].hold == nil {
            presses[open].hold = min(max(uptime - presses[open].time, 0.02), 0.12)
        }
        presses.append(RecordingKeyPress(time: uptime, kind: kind))
        heldPresses[keyCode] = presses.count - 1
        if presses.count > Self.maximumPresses {
            let overflow = presses.count - Self.maximumPresses
            presses.removeFirst(overflow)
            heldPresses = heldPresses.compactMapValues { $0 >= overflow ? $0 - overflow : nil }
        }
    }

    private func pressUp(keyCode: UInt16, uptime: TimeInterval) {
        guard let index = heldPresses.removeValue(forKey: keyCode),
              presses.indices.contains(index),
              presses[index].hold == nil else { return }
        presses[index].hold = max(0, uptime - presses[index].time)
    }

    /// Password fields turn on secure input; a terminal takes commands and
    /// `sudo` passwords without it.
    private static func keysArePrivate() -> Bool {
        if IsSecureEventInputEnabled() { return true }
        guard let bundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier else { return false }
        return terminalBundleIDs.contains(bundleID)
    }

    private static let terminalBundleIDs: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty",
        "dev.warp.Warp-Stable", "net.kovidgoyal.kitty", "io.alacritty", "org.alacritty",
        "com.github.wez.wezterm", "co.zeit.hyper"
    ]

    /// About eight hours of steady typing.
    private static let maximumPresses = 150_000

    // MARK: - Key identification

    /// The big stabilized keys sound different from the letters around
    /// them; everything else is just a key.
    static func pressKind(for keyCode: UInt16) -> RecordingKeyPress.Kind {
        switch keyCode {
        case 49: .space
        case 36, 76: .returnKey
        case 51, 117: .delete
        default: .key
        }
    }

    /// The modifier a key code is, for telling a modifier's press from its
    /// release in a flags change.
    static func modifierFlag(for keyCode: UInt16) -> NSEvent.ModifierFlags? {
        switch keyCode {
        case 56, 60: .shift
        case 55, 54: .command
        case 58, 61: .option
        case 59, 62: .control
        case 57: .capsLock
        default: nil
        }
    }

    private static let trackedModifierMask: NSEvent.ModifierFlags = [
        .command, .shift, .option, .control, .function, .capsLock
    ]

    private static let displayModifierMask: NSEvent.ModifierFlags = [
        .command, .shift, .option, .control, .function
    ]

    /// Apple keyboards report these key codes with `.function` already set
    /// in the event's modifier flags whether or not the user is actually
    /// holding fn. Treat the bit as a hardware artefact for these keys.
    private static let implicitFunctionKeyCodes: Set<UInt16> = [
        // Arrow cluster
        123, 124, 125, 126,
        // Navigation cluster
        115, 116, 117, 119, 121,
        // Function row F1–F19
        96, 97, 98, 99, 100, 101, 103, 105, 106, 107,
        109, 111, 113, 118, 120, 122, 64, 79, 80
    ]

    static func effectiveModifiers(
        rawFlags: NSEvent.ModifierFlags,
        triggerKeyCode: UInt16
    ) -> NSEvent.ModifierFlags {
        var modifiers = rawFlags.intersection(displayModifierMask)
        if implicitFunctionKeyCodes.contains(triggerKeyCode) {
            modifiers.remove(.function)
        }
        return modifiers
    }

    /// Modifier symbols in left-to-right keyboard order.
    static func modifierSymbols(for modifiers: NSEvent.ModifierFlags) -> [String] {
        var symbols: [String] = []
        if modifiers.contains(.control) { symbols.append("\u{2303}") }
        if modifiers.contains(.option) { symbols.append("\u{2325}") }
        if modifiers.contains(.shift) { symbols.append("\u{21E7}") }
        if modifiers.contains(.command) { symbols.append("\u{2318}") }
        if modifiers.contains(.function) { symbols.append("fn") }
        return symbols
    }

    /// Display label for special keys (Return, Tab, arrows, F-keys, …).
    /// Returns nil for letter/number/punctuation keys.
    static func specialKeyLabel(for keyCode: UInt16) -> String? {
        switch keyCode {
        case 36: return "\u{23CE}"           // Return
        case 48: return "\u{21E5}"           // Tab
        case 49: return "space"
        case 51: return "\u{232B}"           // Delete
        case 53: return "esc"
        case 71: return "clear"
        case 76: return "\u{2305}"           // Enter
        case 115: return "\u{2196}"          // Home
        case 116: return "\u{21DE}"          // Page Up
        case 117: return "\u{2326}"          // Forward Delete
        case 119: return "\u{2198}"          // End
        case 121: return "\u{21DF}"          // Page Down
        case 123: return "\u{2190}"
        case 124: return "\u{2192}"
        case 125: return "\u{2193}"
        case 126: return "\u{2191}"
        case 122: return "F1"
        case 120: return "F2"
        case 99: return "F3"
        case 118: return "F4"
        case 96: return "F5"
        case 97: return "F6"
        case 98: return "F7"
        case 100: return "F8"
        case 101: return "F9"
        case 109: return "F10"
        case 103: return "F11"
        case 111: return "F12"
        case 105: return "F13"
        case 107: return "F14"
        case 113: return "F15"
        case 106: return "F16"
        case 64: return "F17"
        case 79: return "F18"
        case 80: return "F19"
        default: return nil
        }
    }
}
