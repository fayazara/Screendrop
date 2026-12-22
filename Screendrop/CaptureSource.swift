//
//  CaptureSource.swift
//  Screendrop
//

import AppKit
import CoreGraphics

/// The app, and when known the window, a capture was taken from. Stored with
/// the capture, because it can't be recovered from the pixels afterwards.
nonisolated struct CaptureSource: Codable, Sendable, Hashable {
    var bundleIdentifier: String?
    var appName: String
    var windowTitle: String?

    /// Groups captures by app. Bundle IDs survive renames and localization;
    /// the name is only a fallback for processes without one.
    var appKey: String { bundleIdentifier ?? appName }
}

/// Works out where a screenshot came from. `screencapture` hands back pixels
/// only, so the probe snapshots the on-screen windows before the capture
/// starts and watches the pointer while the user picks a window or draws an
/// area. Global mouse monitors need no Accessibility permission, and window
/// titles are readable because Screendrop already holds Screen Recording.
@MainActor
final class CaptureSourceProbe {
    enum Target {
        /// The whole display: the frontmost app, else the topmost window on it.
        case display(CGDirectDisplayID?)
        /// The window under the click that picked it.
        case window
        /// The window under the middle of the drawn area.
        case area
        /// The window under the middle of a known area, in global Quartz
        /// points: Capture Previous Area draws nothing.
        case region(CGRect)
    }

    private struct Window {
        let pid: pid_t
        let ownerName: String
        let title: String?
        /// Global display coordinates, top-left origin (Quartz space).
        let bounds: CGRect
    }

    /// Front to back, as the window server reports them.
    private let windows: [Window]
    private let frontmostPID: pid_t?
    private var pressedAt: CGPoint?
    private var releasedAt: CGPoint?
    private var monitor: Any?
    /// The same press and release, read by polling the button state. While
    /// `screencapture`'s selection overlay holds the mouse, the global
    /// monitor above may hear nothing; the hardware state is always there.
    private var polledPress: CGPoint?
    private var polledRelease: CGPoint?
    private var wasButtonDown = false
    private var pollTimer: Timer?

    /// Snapshots the windows now. `tracksPointer` also starts watching the
    /// pointer for interactive window and area picks.
    init(tracksPointer: Bool) {
        windows = Self.onScreenWindows()
        let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier
        frontmostPID = frontmost == getpid() ? nil : frontmost
        guard tracksPointer else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
            let location = Self.quartzPoint(NSEvent.mouseLocation)
            let isPress = event.type == .leftMouseDown
            MainActor.assumeIsolated {
                guard let self else { return }
                if isPress { self.pressedAt = location } else { self.releasedAt = location }
            }
        }
        // Capture runs `screencapture` off the main thread, so the main run
        // loop is free to poll while the user draws.
        wasButtonDown = NSEvent.pressedMouseButtons & 1 != 0
        let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                // The run loop owns the timer: a probe dropped without
                // `finish()` must not leave it ticking.
                guard let self else { return timer.invalidate() }
                self.pollButton()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func pollButton() {
        let isDown = NSEvent.pressedMouseButtons & 1 != 0
        let location = Self.quartzPoint(NSEvent.mouseLocation)
        if isDown, !wasButtonDown {
            polledPress = location
            polledRelease = nil
        } else if !isDown, wasButtonDown {
            polledRelease = location
        }
        wasButtonDown = isDown
    }

    /// The monitor's points when it heard both, else the polled ones.
    private var press: CGPoint? { pressedAt != nil && releasedAt != nil ? pressedAt : polledPress }
    private var release: CGPoint? { pressedAt != nil && releasedAt != nil ? releasedAt : polledRelease }

    /// Stops watching the pointer and names the source, if any window fits.
    /// Call it on every path, a cancelled capture included, so the monitor
    /// never outlives the capture.
    func finish(_ target: Target) -> CaptureSource? {
        stop()
        let window: Window?
        switch target {
        case .display(let displayID):
            let screen = displayID.map(CGDisplayBounds) ?? .infinite
            let onDisplay = windows.filter { $0.bounds.intersects(screen) }
            window = onDisplay.first { $0.pid == frontmostPID } ?? onDisplay.first
        case .window:
            window = topmostWindow(at: release ?? Self.quartzPoint(NSEvent.mouseLocation))
        case .area:
            if let press, let release {
                let area = CGRect(origin: press, size: .zero).union(CGRect(origin: release, size: .zero))
                window = mostCoveredWindow(in: area)
            } else {
                window = topmostWindow(at: release ?? Self.quartzPoint(NSEvent.mouseLocation))
            }
        case .region(let area):
            window = mostCoveredWindow(in: area)
        }
        guard let window else { return nil }
        let app = NSRunningApplication(processIdentifier: window.pid)
        return CaptureSource(
            bundleIdentifier: app?.bundleIdentifier,
            appName: app?.localizedName ?? window.ownerName,
            windowTitle: window.title
        )
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let pollTimer {
            // One last read, in case the release landed between ticks.
            pollButton()
            pollTimer.invalidate()
        }
        pollTimer = nil
    }

    /// The bounds of the window a window pick landed on, in global Quartz
    /// points: the one under the click (or the pointer, if no click was
    /// heard). Nil when no ordinary app window is there.
    func pickedWindowBounds() -> CGRect? {
        topmostWindow(at: release ?? Self.quartzPoint(NSEvent.mouseLocation))?.bounds
    }

    private func topmostWindow(at point: CGPoint) -> Window? {
        windows.first { $0.bounds.contains(point) }
    }

    private func mostCoveredWindow(in area: CGRect) -> Window? {
        topmostWindow(at: CGPoint(x: area.midX, y: area.midY))
            ?? windows.max { $0.bounds.intersection(area).area < $1.bounds.intersection(area).area }
                .flatMap { $0.bounds.intersects(area) ? $0 : nil }
    }

    /// The area an interactive `screencapture -i` drew, in global Quartz
    /// points, worked out from where the drag started and ended and the
    /// captured image's pixel size. `screencapture` doesn't report the rect,
    /// and the drag alone isn't it: Option draws from the centre, and holding
    /// Space moves the whole selection. Nil after a window pick (Space before
    /// the drag), or when the pointer and the image don't agree.
    func drawnArea(imagePixelSize: CGSize) -> CGRect? {
        guard let pressedAt = press, let releasedAt = release,
              imagePixelSize.width > 0, imagePixelSize.height > 0 else { return nil }
        let dx = releasedAt.x - pressedAt.x
        let dy = releasedAt.y - pressedAt.y
        guard abs(dx) >= 2, abs(dy) >= 2 else { return nil }

        let scale = Self.backingScale(at: releasedAt)
        let width = imagePixelSize.width / scale
        let height = imagePixelSize.height / scale
        // A couple of points either way covers rounding to whole pixels.
        let tolerance: CGFloat = 3
        func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) <= tolerance }

        let rect: CGRect
        if near(abs(dx), width / 2), near(abs(dy), height / 2), !near(abs(dx), width) {
            // Option: the press is the centre.
            rect = CGRect(x: pressedAt.x - width / 2, y: pressedAt.y - height / 2, width: width, height: height)
        } else {
            // The release is the corner the drag pulled; the rest of the
            // rect sits back towards where it started.
            rect = CGRect(
                x: dx >= 0 ? releasedAt.x - width : releasedAt.x,
                y: dy >= 0 ? releasedAt.y - height : releasedAt.y,
                width: width,
                height: height
            )
        }
        return rect.integral
    }

    private static func backingScale(at quartzPoint: CGPoint) -> CGFloat {
        let screen = NSScreen.screens.first { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
            return CGDisplayBounds(number.uint32Value).contains(quartzPoint)
        }
        return max(1, screen?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2)
    }

    /// Ordinary app windows only: layer 0, visible, not Screendrop's own
    /// panels and not the system's capture overlays.
    private static func onScreenWindows() -> [Window] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
        let ownPID = getpid()
        let ignoredOwners: Set<String> = ["Window Server", "Dock", "screencapture", "Screenshot", "Control Center"]
        return list.compactMap { info in
            guard (info[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0,
                  let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, pid != ownPID,
                  let boundsDictionary = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDictionary),
                  bounds.width >= 40, bounds.height >= 40 else { return nil }
            let owner = info[kCGWindowOwnerName as String] as? String ?? ""
            guard !ignoredOwners.contains(owner) else { return nil }
            let title = (info[kCGWindowName as String] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return Window(pid: pid, ownerName: owner, title: title?.isEmpty == false ? title : nil, bounds: bounds)
        }
    }

    /// AppKit's global space is bottom-left at the primary display; Quartz
    /// window bounds are top-left.
    private nonisolated static func quartzPoint(_ point: NSPoint) -> CGPoint {
        let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
        return CGPoint(x: point.x, y: primaryHeight - point.y)
    }
}

private extension CGRect {
    nonisolated var area: CGFloat { isNull ? 0 : width * height }
}
