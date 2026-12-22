//
//  StudioWorkspace.swift
//  Screendrop
//
//  What the Studio window itself remembers, apart from the recording: which
//  tool is in hand, whether its full settings are open, and the ground the
//  window stands on, tinted from the video's own background.
//

import AppKit
import ImageIO
import SwiftUI

/// The tools in the glass row under the picture. Each is one thing you can
/// change about the whole video; its controls sit beside it.
enum StudioTool: String, CaseIterable, Identifiable, GlassTool {
    case backdrop, frame, camera, zoom, cursor, captions, sound

    var id: String { rawValue }

    var title: String {
        switch self {
        case .backdrop: "Backdrop"
        case .frame: "Frame"
        case .camera: "Camera"
        case .zoom: "Zoom"
        case .cursor: "Cursor"
        case .captions: "Captions"
        case .sound: "Sound"
        }
    }

    var systemImage: String {
        switch self {
        case .backdrop: "paintpalette"
        case .frame: "macwindow"
        case .camera: "person.crop.square"
        case .zoom: "plus.magnifyingglass"
        case .cursor: "pointer.arrow"
        case .captions: "captions.bubble"
        case .sound: "speaker.wave.2"
        }
    }

    /// The row sets the tools in three groups: how it looks, how it moves,
    /// and what is heard and read.
    var startsGroup: Bool { self == .zoom || self == .captions }

    /// The tools that have something to act on in this recording.
    @MainActor
    static func available(for model: RecordingStudioModel) -> [StudioTool] {
        allCases.filter { tool in
            switch tool {
            case .backdrop, .frame, .zoom, .sound: true
            case .camera: model.hasCameraVideo
            case .cursor: model.pointerIsSynthesized || model.hasKeystrokes
            case .captions: model.canTranscribe || model.hasSubtitles
            }
        }
    }
}

/// What the row's controls and the settings panel are about: something
/// picked on the timeline or the picture, or else the tool in hand.
enum StudioFocus: Hashable {
    case tool(StudioTool)
    case zoom(UUID)
    case layout(UUID)
    case audio(UUID)
    case text(UUID)
    case redaction(UUID)
    case image(UUID)
    case clip(UUID)

    /// The tool lit in the row; none while the focus is something laid over
    /// the video, which no tool stands for.
    var tool: StudioTool? {
        switch self {
        case .tool(let tool): tool
        case .zoom: .zoom
        case .layout: .camera
        case .audio: .sound
        case .text, .redaction, .image, .clip: nil
        }
    }

    /// Items whose settings don't fit the row open the panel by themselves.
    var opensPanel: Bool {
        switch self {
        case .tool, .zoom, .audio, .clip: false
        case .layout, .text, .redaction, .image: true
        }
    }
}

extension RecordingStudioModel {
    /// The item picked on the timeline or the picture.
    var focusedItem: StudioFocus? {
        if let cue = selectedCue { return .zoom(cue.id) }
        if let cue = selectedLayoutCue { return .layout(cue.id) }
        if let text = selectedText { return .text(text.id) }
        if let redaction = selectedRedaction { return .redaction(redaction.id) }
        if let image = selectedImage { return .image(image.id) }
        if let clip = selectedAudioClip { return .audio(clip.id) }
        if let clip = selectedClip { return .clip(clip.id) }
        return nil
    }
}

@MainActor
@Observable
final class StudioWorkspace {
    /// The tool to go back to once nothing is picked.
    private(set) var tool = StudioTool.backdrop
    /// The full settings, opened by hand from the row.
    var isPanelPinned = false
    /// An item that brought the panel with it. Trails the selection until
    /// the mouse is up, so the picture never slides under a drag.
    private(set) var panelItem: StudioFocus?

    @ObservationIgnored private var settleTask: Task<Void, Never>?

    func focus(for model: RecordingStudioModel) -> StudioFocus {
        if let item = model.focusedItem { return item }
        let available = StudioTool.available(for: model)
        return .tool(available.contains(tool) ? tool : .backdrop)
    }

    /// Takes up a tool, letting go of whatever was picked.
    func pick(_ tool: StudioTool, in model: RecordingStudioModel) {
        self.tool = tool
        model.clearTimelineSelection()
    }

    var showsPanel: Bool { isPanelPinned || panelItem != nil }

    /// Opens or closes the panel for a new selection once the mouse is up.
    func itemChanged(to item: StudioFocus?) {
        settleTask?.cancel()
        if let tool = item?.tool { self.tool = tool }
        let next = item.flatMap { $0.opensPanel ? $0 : nil }
        guard next != panelItem else { return }
        settleTask = Task { [weak self] in
            while NSEvent.pressedMouseButtons != 0 {
                try? await Task.sleep(for: .milliseconds(30))
                if Task.isCancelled { return }
            }
            withAnimation(.panelIfAllowed) { self?.panelItem = next }
        }
    }

    /// Closes the panel, and lets go of the item that opened it.
    func closePanel(in model: RecordingStudioModel) {
        withAnimation(.panelIfAllowed) {
            isPanelPinned = false
            if panelItem != nil { model.clearTimelineSelection() }
        }
    }
}

// MARK: - Ground

/// The colour the window stands on: one flat tone carrying the hue of the
/// video's background, so the editor belongs to what is being made. Only the
/// hue is taken; how light the ground is stays fixed, so labels on it read
/// the same over any background.
enum StudioGround {
    static func color(for tint: NSColor?) -> Color {
        let hsb = tint?.usingColorSpace(.sRGB).map {
            (hue: $0.hueComponent, saturation: min($0.saturationComponent, 0.85))
        }
        return Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.isDarkAppearance
            let brightness: CGFloat = isDark ? 0.135 : 0.955
            guard let hsb else { return NSColor(white: brightness, alpha: 1) }
            return NSColor(
                hue: hsb.hue,
                saturation: hsb.saturation * (isDark ? 0.34 : 0.085),
                brightness: isDark ? brightness + 0.02 : brightness + 0.015,
                alpha: 1
            )
        })
    }

    /// The background's average colour; nil when it has none.
    static func tint(of background: AnnotationBackgroundStyle) async -> NSColor? {
        switch background {
        case .none:
            return nil
        case .solid(let color):
            return color.nsColor
        case .gradient(let gradient):
            let colors = gradient.colors
            guard !colors.isEmpty else { return nil }
            let count = CGFloat(colors.count)
            return NSColor(
                srgbRed: colors.map(\.red).reduce(0, +) / count,
                green: colors.map(\.green).reduce(0, +) / count,
                blue: colors.map(\.blue).reduce(0, +) / count,
                alpha: 1
            )
        case .customWallpaper(let wallpaper):
            guard let rgb = await averageColor(of: wallpaper.url) else { return nil }
            return NSColor(srgbRed: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1)
        }
    }

    @concurrent
    nonisolated private static func averageColor(of url: URL) async -> [CGFloat]? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 64,
              ] as CFDictionary),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        let drawn = pixel.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(
                data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        guard drawn, pixel[3] > 0 else { return nil }
        let alpha = CGFloat(pixel[3])
        return pixel[0..<3].map { min(CGFloat($0) / alpha, 1) }
    }
}
