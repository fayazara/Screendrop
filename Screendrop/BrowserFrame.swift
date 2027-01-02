//
//  BrowserFrame.swift
//  Screendrop
//
//  The browser window a screenshot or recording can be shown in, as a style of
//  border: what it says and looks like, and how much room it needs. Drawn by
//  `BrowserFrameRenderer`, on the canvas and in exports alike.
//

import AppKit
import SwiftUI

nonisolated struct BrowserFrameSettings: Equatable, Sendable {
    enum Browser: String, CaseIterable, Codable, Sendable {
        case safari, chrome

        var title: String { self == .safari ? "Safari" : "Chrome" }

        /// The browser's own window corners, as a fraction of the picture's
        /// short side at the usual aspect: 16 pt for both, measured on macOS 27.
        var cornerRadius: CGFloat { 0.02 }
    }

    enum Appearance: String, CaseIterable, Codable, Sendable { case light, dark }

    static let sizeRange: ClosedRange<CGFloat> = 0.6...1.8
    static let maximumOtherTabs = 7
    static let maximumTextLength = 300

    var browser: Browser = .safari
    var appearance: Appearance = .light
    /// What the open tab says.
    var title = "Example"
    var address = "example.com"
    /// A small PNG. Nil for what each browser shows for a site without one.
    var icon: Data?
    var otherTabs: [String] = []
    /// Whether Safari has its tab bar, which it hides while only one page is
    /// open. Chrome always has its tabs.
    var showsTabs = false
    /// How large the browser is next to the picture; 1 suits most.
    var size: CGFloat = 1

    var metrics: BrowserFrameMetrics {
        BrowserFrameMetrics(browser: browser, showsTabs: showsTabs || browser == .chrome, size: size)
    }

    /// The address without what browsers leave out, and the host apart from
    /// what follows it.
    var shortAddress: (host: String, rest: String) {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://", "http://", "www."] where text.lowercased().hasPrefix(prefix) {
            text.removeFirst(prefix.count)
        }
        // Words being searched for have no host.
        guard !text.contains(" "), let slash = text.firstIndex(where: { "/?#".contains($0) }) else { return (text, "") }
        let rest = String(text[slash...])
        return (String(text[..<slash]), rest == "/" ? "" : rest)
    }

    var tabTitle: String {
        let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { return text }
        let host = shortAddress.host
        return host.isEmpty ? (browser == .safari ? "Start Page" : "New Tab") : host
    }

    /// `image` as a tab's icon: square and small enough to save with the project.
    static func icon(from image: NSImage) -> Data? {
        let side = 64
        guard image.size.width > 0, image.size.height > 0,
              let bitmap = NSBitmapImageRep(
                  bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                  hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
              ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        let scale = CGFloat(side) / max(image.size.width, image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        image.draw(in: CGRect(
            x: (CGFloat(side) - size.width) / 2, y: (CGFloat(side) - size.height) / 2, width: size.width, height: size.height
        ))
        return bitmap.representation(using: .png, properties: [:])
    }
}

nonisolated extension BrowserFrameSettings: Codable {
    private enum CodingKeys: String, CodingKey {
        case browser, appearance, title, address, icon, otherTabs, showsTabs, size
    }

    /// Anything missing or out of range falls back, so one field never costs
    /// the rest of a project.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ value: String) -> String { String(value.prefix(Self.maximumTextLength)) }
        browser = (try? container.decode(Browser.self, forKey: .browser)) ?? .safari
        appearance = (try? container.decode(Appearance.self, forKey: .appearance)) ?? .light
        if let value = try? container.decode(String.self, forKey: .title) { title = text(value) }
        if let value = try? container.decode(String.self, forKey: .address) { address = text(value) }
        icon = try? container.decode(Data.self, forKey: .icon)
        otherTabs = ((try? container.decode([String].self, forKey: .otherTabs)) ?? [])
            .prefix(Self.maximumOtherTabs).map(text)
        showsTabs = (try? container.decode(Bool.self, forKey: .showsTabs)) ?? !otherTabs.isEmpty
        let size = (try? container.decode(Double.self, forKey: .size)) ?? 1
        self.size = size.isFinite ? min(max(CGFloat(size), Self.sizeRange.lowerBound), Self.sizeRange.upperBound) : 1
    }
}

/// How much room a browser takes over the picture. It follows the picture's
/// size alone, and in proportion, so the canvas and an export agree at any scale.
nonisolated struct BrowserFrameMetrics: Equatable, Sendable {
    let browser: BrowserFrameSettings.Browser
    let showsTabs: Bool
    let size: CGFloat

    /// The bar's height in the browser's own points.
    var height: CGFloat {
        switch browser {
        case .safari: showsTabs ? 91 : 52
        case .chrome: 87
        }
    }

    /// How large one of the browser's points is over a picture of `content`.
    /// A picture of ordinary shape gets a window of some 1280 by 800 points.
    func unit(for content: CGSize) -> CGFloat {
        guard content.width > 0, content.height > 0 else { return 0 }
        let usual = (content.width * content.height).squareRoot() / 1012
        let fitted = min(max(usual, content.width / 1800), content.width / 560)
        // A window too narrow for its own buttons would be no use.
        return min(fitted * min(max(size, 0.1), 4), content.width / 360)
    }

    func top(for content: CGSize) -> CGFloat { height * unit(for: content) }

    /// The picture's place in a window, both with the y axis pointing down.
    func contentRect(inWindow window: CGRect) -> CGRect {
        guard window.width > 0, window.height > 0 else { return window }
        // The bar depends on what is left under it. It changes slowly with
        // that, so this settles in a few rounds.
        var height = window.height
        for _ in 0..<12 {
            height = max(window.height * 0.05, window.height - top(for: CGSize(width: window.width, height: height)))
        }
        return CGRect(x: window.minX, y: window.maxY - height, width: window.width, height: height)
    }

    /// The bar's share of a picture's height, for pictures of this aspect.
    func topFraction(aspect: CGFloat) -> CGFloat { top(for: CGSize(width: max(aspect, 0.01), height: 1)) }
}

nonisolated extension AnnotationScreenshotBorderSettings {
    /// The browser around the picture, while there is one.
    var shownBrowser: BrowserFrameSettings? { isEnabled && style == .browser ? browser : nil }

    /// The corners that go with a change of border: a browser comes with its
    /// own, and takes them with it unless they have been changed.
    func cornerRadius(from old: Self, current: CGFloat, usual: CGFloat) -> CGFloat {
        let before = old.shownBrowser?.browser, after = shownBrowser?.browser
        guard before != after else { return current }
        // From one browser to the other, corners changed by hand stay.
        if let before, after != nil, before.cornerRadius != current { return current }
        if let after { return after.cornerRadius }
        return before?.cornerRadius == current ? usual : current
    }
}

/// The browser over a picture of `content` points, `content` and the bar
/// together being the view's size. Equatable, as it is costly next to the
/// canvas it is part of, which updates with every tick of the playhead.
struct BrowserFrameView: View, Equatable {
    let settings: BrowserFrameSettings
    let content: CGSize
    let top: CGFloat
    let cornerRadii: RectangleCornerRadii

    /// Room for the hairline around the window.
    private static let bleed: CGFloat = 4

    var body: some View {
        Canvas { graphics, _ in
            let window = CGRect(
                x: Self.bleed, y: Self.bleed, width: content.width, height: content.height + top
            )
            let path = Path(roundedRect: window, cornerRadii: cornerRadii, style: .continuous).cgPath
            graphics.withCGContext { context in
                BrowserFrameRenderer.draw(
                    settings, window: window, content: content, path: path, isYUp: false, in: context
                )
            }
        }
        .padding(-Self.bleed)
        .frame(width: content.width, height: content.height + top)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
