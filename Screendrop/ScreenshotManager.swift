//
//  ScreenshotManager.swift
//  Screendrop
//
//  Created by Fayaz Ahmed Aralikatti on 26/04/26.
//

import SwiftUI
import CoreGraphics
import os

/// Manages all screenshot capture operations at native Retina resolution.
@Observable
final class ScreenshotManager {
    
    static let shared = ScreenshotManager()
    private static let logger = Logger(subsystem: "com.fayazahmed.Screendrop", category: "Capture")
    
    private init() {}
    
    // MARK: - Fullscreen Capture
    
    /// Captures the requested display at full native (Retina) resolution using
    /// the native `screencapture` tool.
    ///
    /// ScreenCaptureKit's display capture re-composites windows itself and drops
    /// the WindowServer's inter-window drop shadows, so windows over a light
    /// background lose their edges. `screencapture` captures the real on-screen
    /// composite (shadows included), matching the window/area capture paths.
    func captureFullscreen(displayID: CGDirectDisplayID?) async -> URL? {
        let displayIndex = Self.screencaptureDisplayIndex(for: displayID)
        guard let url = await runScreencapture(args: ["-D", "\(displayIndex)"]) else { return nil }

        // On notched Macs, a fullscreen capture with the menu bar hidden leaves a
        // solid black strip across the top. Trim it (no-op when it isn't black).
        if let displayID, let fraction = NotchBarTrimmer.menuBarFraction(displayID: displayID) {
            await NotchBarTrimmer.trimEmptyMenuBar(at: url, fraction: fraction)
        }
        return url
    }

    /// Maps a `CGDirectDisplayID` to the 1-based index `screencapture -D`
    /// expects (1 = main display, 2 = secondary, …). `CGGetActiveDisplayList`
    /// returns the main display first, matching that ordering.
    private static func screencaptureDisplayIndex(for displayID: CGDirectDisplayID?) -> Int {
        guard let displayID else { return 1 }

        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return 1 }

        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displays, &count) == .success else { return 1 }

        if let index = displays.firstIndex(of: displayID) {
            return index + 1
        }
        return 1
    }
    
    // MARK: - Window Capture
    
    /// Uses the native macOS screencapture tool for interactive window selection.
    /// `-w` = click a window, `-o` = no shadow, `-t png` = lossless PNG.
    /// `delaySeconds` maps to screencapture's `-T`, which (like the system
    /// Screenshot app) fires *after* the window has been picked.
    func captureWindow(includeShadow: Bool = false, delaySeconds: Int = 0) async -> URL? {
        var args = ["-w"]
        if !includeShadow {
            args.append("-o")
        }
        args.append(contentsOf: delayArguments(delaySeconds))
        return await runScreencapture(args: args)
    }
    
    // MARK: - Area Capture
    
    /// Uses the native macOS screencapture tool for interactive area drag selection.
    /// `-i` = interactive mode (starts in area selection mode and supports pressing Space to switch to window selection),
    /// `-o` = no shadow, `-t png` = lossless PNG. `delaySeconds` maps
    /// to `-T`, firing after the area/window has been chosen.
    func captureArea(includeShadow: Bool = false, delaySeconds: Int = 0) async -> URL? {
        var args = ["-i"]
        if !includeShadow {
            args.append("-o")
        }
        args.append(contentsOf: delayArguments(delaySeconds))
        return await runScreencapture(args: args)
    }

    // MARK: - Fixed Area Capture

    /// Captures a known area without any selection UI: Capture Previous Area.
    /// `rect` is in global Quartz points (top-left origin of the main
    /// display), which is what `screencapture -R` takes.
    func captureRect(_ rect: CGRect) async -> URL? {
        let rect = rect.integral
        let value = [rect.minX, rect.minY, rect.width, rect.height]
            .map { String(Int($0)) }
            .joined(separator: ",")
        return await runScreencapture(args: ["-R", value])
    }

    /// Builds the `-T <seconds>` delay arguments, or none when the timer is off.
    private func delayArguments(_ seconds: Int) -> [String] {
        seconds > 0 ? ["-T", "\(seconds)"] : []
    }
    
    // MARK: - screencapture CLI runner
    
    /// Runs `/usr/sbin/screencapture` silently and returns the file URL on success.
    private func runScreencapture(args: [String]) async -> URL? {
        // Never two captures under one name: a hotkey pressed twice in a
        // second would otherwise have both write the same file.
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("Screendrop_\(UUID().uuidString).png")

        return await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = args + ["-x", "-t", "png", url.path]
            process.terminationHandler = { process in
                // Cancelling the selection exits without writing a file.
                let isCaptured = process.terminationStatus == 0
                    && FileManager.default.fileExists(atPath: url.path)
                continuation.resume(returning: isCaptured ? url : nil)
            }
            do {
                try process.run()
            } catch {
                Self.logger.error("screencapture failed to start: \(error)")
                process.terminationHandler = nil
                continuation.resume(returning: nil)
            }
        }
    }
}
