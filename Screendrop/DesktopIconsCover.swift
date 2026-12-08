//
//  DesktopIconsCover.swift
//  Screendrop
//
//  Hides desktop icons (and widgets) for a capture by laying a picture of
//  the wallpaper over them: one borderless window per display, one level
//  above the icons and below every app window. Finder is never touched, so
//  nothing on the desktop moves or relaunches.
//
//  The picture is a ScreenCaptureKit render of just the windows below the
//  icon layer, so dynamic and moving wallpapers look exactly as they did a
//  moment ago. If that fails it falls back to the wallpaper file.
//
//  Screenshots and recordings can overlap (a screenshot taken while
//  recording), so the cover is counted: it comes down when the last
//  capture that raised it ends.
//

import AppKit
import ScreenCaptureKit

@MainActor
final class DesktopIconsCover {
    static let shared = DesktopIconsCover()

    private var windows: [NSWindow] = []
    private var holds = 0
    /// Bumped by every raise and by the last release, so a slow wallpaper
    /// render can't put the cover up after its capture already finished.
    private var generation = 0
    /// The raise in progress, so a second capture starting meanwhile waits
    /// for the same cover instead of racing it.
    private var pendingRaise: Task<Void, Never>?

    private init() {}

    /// The cover's windows, for a recording filter that leaves out
    /// Screendrop's own windows but must keep this one.
    var windowIDs: Set<CGWindowID> {
        Set(windows.map { CGWindowID($0.windowNumber) })
    }

    /// Raises the cover when the setting is on and returns once it is on
    /// screen. Pair every call with `release()`, whatever the outcome.
    func raise() async {
        holds += 1
        guard ScreendropPreferences.hideDesktopIcons, windows.isEmpty else { return }
        if let pendingRaise {
            await pendingRaise.value
            return
        }
        generation += 1
        let current = generation
        let task = Task { await self.putUp(generation: current) }
        pendingRaise = task
        await task.value
        if pendingRaise == task { pendingRaise = nil }
    }

    private func putUp(generation current: Int) async {
        let pictures = await Self.wallpaperPictures()
        guard current == generation, holds > 0, windows.isEmpty else { return }

        windows = NSScreen.screens.compactMap { screen in
            guard let displayID = ActiveDisplayResolver.displayID(for: screen),
                  let picture = pictures[displayID] ?? Self.wallpaperFile(for: screen) else { return nil }
            return Self.makeWindow(screen: screen, picture: picture)
        }
        guard !windows.isEmpty else { return }
        for window in windows { window.orderFrontRegardless() }
        // Give the window server a couple of frames to composite the cover
        // before the capture reads the screen.
        try? await Task.sleep(for: .milliseconds(80))
    }

    func release() {
        holds = max(0, holds - 1)
        guard holds == 0 else { return }
        generation += 1
        pendingRaise = nil
        for window in windows { window.orderOut(nil) }
        windows = []
    }

    // MARK: - Windows

    private static var coverLevel: NSWindow.Level {
        NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
    }

    private static func makeWindow(screen: NSScreen, picture: CGImage) -> NSWindow {
        let window = NSWindow(
            contentRect: screen.frame,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.level = coverLevel
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.isOpaque = true
        window.backgroundColor = .black
        window.animationBehavior = .none
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        window.setFrame(screen.frame, display: false)

        let view = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.wantsLayer = true
        view.layer?.contents = picture
        view.layer?.contentsGravity = .resizeAspectFill
        view.layer?.masksToBounds = true
        window.contentView = view
        return window
    }

    // MARK: - Wallpaper

    /// Every display's desktop with only the layers under the icons in it:
    /// the wallpaper, as the screen shows it right now.
    private static func wallpaperPictures() async -> [CGDirectDisplayID: CGImage] {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else {
            return [:]
        }
        let iconLevel = Int(CGWindowLevelForKey(.desktopIconWindow))
        let wallpaperWindows = content.windows.filter { $0.windowLayer < iconLevel }
        guard !wallpaperWindows.isEmpty else { return [:] }

        var pictures: [CGDirectDisplayID: CGImage] = [:]
        for display in content.displays {
            let filter = SCContentFilter(display: display, including: wallpaperWindows)
            let configuration = SCStreamConfiguration()
            let scale = CGFloat(filter.pointPixelScale)
            configuration.width = max(1, Int(filter.contentRect.width * scale))
            configuration.height = max(1, Int(filter.contentRect.height * scale))
            configuration.showsCursor = false
            configuration.captureResolution = .best
            if let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) {
                pictures[display.displayID] = image
            }
        }
        return pictures
    }

    /// The wallpaper file, for when the screen can't be read.
    private static func wallpaperFile(for screen: NSScreen) -> CGImage? {
        guard let url = NSWorkspace.shared.desktopImageURL(for: screen),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(max(screen.frame.width, screen.frame.height) * screen.backingScaleFactor),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
