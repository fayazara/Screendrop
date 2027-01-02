//
//  BrowserFrameRenderer.swift
//  Screendrop
//
//  Safari and Chrome, drawn in code at any size. One routine serves the
//  canvas, the video preview and both exports. Everything is laid out in the
//  browser's own points, top down; `BrowserFrameMetrics` says how large a
//  point is.
//

import AppKit
import CoreText
import SwiftUI

nonisolated enum BrowserFrameRenderer {
    /// Draws the bar and the window's outline, and nothing over the picture.
    /// - Parameters:
    ///   - window: the picture and the bar together.
    ///   - path: the window's outline, in the same coordinates.
    ///   - isYUp: whether the context's y axis points up.
    static func draw(
        _ settings: BrowserFrameSettings, window: CGRect, content: CGSize, path: CGPath,
        isYUp: Bool, opacity: CGFloat = 1, in context: CGContext
    ) {
        let unit = settings.metrics.unit(for: content)
        guard unit > 0, unit.isFinite, opacity > 0.001, window.width > 0, window.height > content.height else { return }
        context.saveGState()
        defer { context.restoreGState() }
        if opacity < 0.999 {
            context.setAlpha(opacity)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
        }

        context.translateBy(x: window.minX, y: isYUp ? window.maxY : window.minY)
        context.scaleBy(x: unit, y: isYUp ? -unit : unit)
        var toPoints = CGAffineTransform(scaleX: 1 / unit, y: (isYUp ? -1 : 1) / unit)
            .translatedBy(x: -window.minX, y: -(isYUp ? window.maxY : window.minY))
        let outline = path.copy(using: &toPoints) ?? path
        let size = CGSize(width: window.width / unit, height: (window.height - content.height) / unit)

        let painter = BrowserFramePainter(settings: settings, size: size, context: context)
        context.saveGState()
        context.addPath(outline)
        context.clip()
        // A little of the bar lies under the picture, so no gap can show between them.
        context.clip(to: CGRect(x: -1, y: -1, width: size.width + 2, height: size.height + 1.5))
        painter.drawBar()
        // Safari's bar is black in the dark, and has no light along its top.
        if settings.appearance == .dark, settings.browser == .chrome { painter.drawTopLight(along: outline) }
        context.restoreGState()

        // The hairline every window has, outside it so that it takes nothing off the picture.
        context.saveGState()
        context.addRect(outline.boundingBoxOfPath.insetBy(dx: -4, dy: -4))
        context.addPath(outline)
        context.clip(using: .evenOdd)
        context.setStrokeColor(gray: 0, alpha: settings.appearance == .dark ? 0.55 : 0.16)
        context.setLineWidth(1)
        context.addPath(outline)
        context.strokePath()
        context.restoreGState()

        if opacity < 0.999 { context.endTransparencyLayer() }
    }
}

/// One bar being drawn, in the browser's points.
nonisolated private struct BrowserFramePainter {
    let settings: BrowserFrameSettings
    let size: CGSize
    let context: CGContext

    private var isDark: Bool { settings.appearance == .dark }

    func drawBar() {
        switch settings.browser {
        case .safari: drawSafari()
        case .chrome: drawChrome()
        }
    }

    // MARK: - Safari

    private func drawSafari() {
        let bar = CGRect(x: 0, y: 0, width: size.width, height: size.height + 1)
        fill(CGPath(rect: bar, transform: nil), isDark ? gray(0) : rgb(0xE8E9E9))
        let ink = gray(isDark ? 0.96 : 0.11), icons = gray(isDark ? 0.89 : 0.11), quiet = gray(isDark ? 0.76 : 0.49), faint = gray(isDark ? 0.35 : 0.68)
        let middle: CGFloat = 26, height: CGFloat = 36
        drawWindowButtons(x: 26, y: middle, spacing: 23)

        // From the edges in, leaving out what a narrow window has no room for.
        var leading: CGFloat = 95.7
        if size.width >= 560 {
            let sidebar = CGRect(x: leading, y: middle - height / 2, width: 63.2, height: height)
            glass(sidebar)
            symbol(.sidebar, at: CGPoint(x: sidebar.minX + 18.5, y: middle), color: icons)
            symbol(.menu, at: CGPoint(x: sidebar.maxX - 18, y: middle + 0.5), color: icons)
            leading = sidebar.maxX + 8
        }
        let steps = CGRect(x: leading, y: middle - height / 2, width: 73, height: height)
        glass(steps)
        symbol(.back, at: CGPoint(x: steps.minX + 18.5, y: middle), color: ink)
        symbol(.forward, at: CGPoint(x: steps.maxX - 18.5, y: middle), color: faint)
        line(from: CGPoint(x: steps.midX, y: middle - 10), to: CGPoint(x: steps.midX, y: middle + 10),
             gray(isDark ? 1 : 0, 0.13), width: isDark ? 1.9 : 1)
        leading = steps.maxX + 12

        let names: [SafariGlyph] = size.width >= 700 ? [.share, .add, .tabs] : [.tabs]
        let actions = CGRect(
            x: size.width - 8 - (names.count == 1 ? 42 : 111), y: middle - height / 2,
            width: names.count == 1 ? 42 : 111, height: height
        )
        glass(actions)
        for (index, name) in names.enumerated() {
            let x = names.count == 1 ? actions.midX : actions.minX + 19.3 + CGFloat(index) * 36
            symbol(name, at: CGPoint(x: x, y: middle), color: icons)
        }

        // The address stays in the middle of the window while it fits there.
        let trailing = actions.minX - 12
        let width = min(max(size.width * 0.411, 120), trailing - leading)
        guard width > 40 else { return }
        let x = min(max((size.width - width) / 2, leading), trailing - width)
        let field = CGRect(x: x, y: middle - height / 2, width: width, height: height)
        glass(field)
        let host = settings.shortAddress.host
        if host.isEmpty {
            // The glass and the words are centered as one.
            let prompt = "Search or enter website name", inner = field.insetBy(dx: 14, dy: 0)
            let length = min(textWidth(prompt, size: 13, weight: .medium) + 1, inner.width - 17.5)
            let start = min(inner.midX - (length + 17.5) / 2 + 4, inner.maxX - length - 17.5)
            symbol(.search, at: CGPoint(x: start + 6.3, y: middle), color: quiet)
            text(prompt, in: CGRect(x: start + 17.5, y: field.minY, width: length, height: height),
                 size: 13, weight: .medium, color: quiet, alignment: .leading)
        } else {
            let hasRoom = width >= 130
            if hasRoom {
                symbol(.pageMenu, at: CGPoint(x: field.minX + 20, y: middle), color: quiet)
                symbol(.reload, at: CGPoint(x: field.maxX - 19, y: middle - 0.5), color: quiet)
            }
            text(host, in: field.insetBy(dx: hasRoom ? 38 : 14, dy: 0), size: 13, weight: isDark ? .regular : .medium,
                 color: ink, alignment: .center)
        }

        if settings.metrics.showsTabs { drawSafariTabs(ink: gray(isDark ? 0.91 : 0.11)) }
        // Where the page begins.
        fill(CGPath(rect: CGRect(x: 0, y: size.height - 1, width: size.width, height: 1), transform: nil),
             isDark ? gray(0.03) : gray(0, 0.1))
    }

    private func drawSafariTabs(ink: CGColor) {
        let track = CGRect(x: 8, y: 52, width: size.width - 16, height: 32)
        let titles = [settings.tabTitle] + settings.otherTabs
        let width = track.width / CGFloat(titles.count)
        if titles.count > 1 {
            // A groove that the open tab floats in.
            let groove = capsule(track)
            fill(groove, isDark ? gray(0.098) : gray(0, 0.065))
            if !isDark {
                context.saveGState()
                context.addPath(groove)
                context.clip()
                stroke(groove, gray(0, 0.08), width: 1)
                context.restoreGState()
            }
        }
        for (index, title) in titles.enumerated() {
            let tab = CGRect(x: track.minX + CGFloat(index) * width, y: track.minY, width: width, height: track.height)
            if index == 0 {
                // On its own it is the whole bar, and stands out less.
                glass(titles.count > 1 ? tab.insetBy(dx: 2, dy: 2) : tab,
                      fill: isDark ? gray(titles.count > 1 ? 0.125 : 0.098) : gray(titles.count > 1 ? 0.985 : 0.94, 0.9), isTab: true)
            } else if index > 1 {
                line(from: CGPoint(x: tab.minX, y: tab.midY - 7), to: CGPoint(x: tab.minX, y: tab.midY + 7),
                     gray(isDark ? 1 : 0, 0.13))
            }
            let shown = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = shown.isEmpty ? "Untitled" : shown
            let inner = tab.insetBy(dx: 12, dy: 0)
            guard inner.width > 18 else { continue }
            // The icon and the title are centered as one.
            let icon: CGFloat = 18, gap: CGFloat = 4
            let length = min(textWidth(name, size: 13, weight: .regular), max(0, inner.width - icon - gap))
            let start = inner.midX - (icon + (length > 8 ? gap + length : 0)) / 2
            drawSafariIcon(
                for: index == 0 ? (settings.title.isEmpty ? settings.shortAddress.host : settings.title) : name,
                data: index == 0 ? settings.icon : nil,
                in: CGRect(x: start, y: tab.midY - icon / 2, width: icon, height: icon)
            )
            if length > 8 {
                text(name, in: CGRect(x: start + icon + gap, y: tab.minY, width: length + 1, height: tab.height),
                     size: 13, color: ink, alignment: .leading)
            }
        }
    }

    /// A site without an icon gets its initial on a tile.
    private func drawSafariIcon(for name: String, data: Data?, in rect: CGRect) {
        if let data, drawIcon(data, in: rect, radius: 4) { return }
        fill(CGPath(roundedRect: rect, cornerWidth: 4, cornerHeight: 4, transform: nil), gray(isDark ? 0.5 : 0.56))
        let initial = name.first(where: { $0.isLetter || $0.isNumber }).map { String($0).uppercased() } ?? "•"
        text(initial, in: rect, size: 11.5, weight: .semibold, color: gray(1), alignment: .center)
    }

    /// A pane of Liquid Glass. In the light it is nearly flat: brighter toward
    /// the bottom, lit along its top and bottom, and outlined where it turns
    /// away at the ends. In the dark its top and bottom glow instead: softly over
    /// the bar, and as two thin lines around a tab.
    private func glass(_ rect: CGRect, fill color: CGColor? = nil, isTab: Bool = false) {
        let shape = capsule(rect)
        if !isDark {
            context.saveGState()
            context.addRect(rect.insetBy(dx: -30, dy: -30))
            context.addPath(shape)
            context.clip(using: .evenOdd)
            castShadow(of: shape, y: 3, blur: 9, alpha: 0.032)
            context.restoreGState()
        }

        let top = CGPoint(x: rect.midX, y: rect.minY), bottom = CGPoint(x: rect.midX, y: rect.maxY)
        context.saveGState()
        context.addPath(shape)
        context.clip()
        if isDark {
            context.setFillColor(color ?? gray(0.125))
            context.fill(rect)
            let glow: [(CGFloat, CGFloat)] = isTab
                ? [(0, 0.07), (1.5, 0.035), (3, 0.018), (6, 0), (rect.height - 6, 0), (rect.height - 3, 0.014), (rect.height, 0.045)]
                : [(0, 0.09), (1.7, 0.085), (2.3, 0.032), (5, 0.016), (11, 0), (rect.height - 7, 0), (rect.height - 3, 0.02), (rect.height, 0.07)]
            gradient(glow.map { gray(1, $0.1) }, from: top, to: bottom, locations: glow.map { $0.0 / rect.height })
        } else {
            context.setFillColor(color ?? gray(0.975))
            context.fill(rect)
            gradient([gray(0, 0.008), gray(0, 0.022), gray(0, 0.008), gray(0, 0.002), gray(0, 0)], from: top, to: bottom)
            // The ends bend away from the light.
            let bend = rect.height / 2
            for (edge, inward) in [(rect.minX, bend), (rect.maxX, -bend)] {
                gradient([gray(0, 0.018), gray(0, 0)], from: CGPoint(x: edge, y: 0), to: CGPoint(x: edge + inward, y: 0), extends: false)
            }
        }
        context.restoreGState()

        context.saveGState()
        context.addPath(shape.copy(strokingWithWidth: isDark ? 2 : 2.4, lineCap: .butt, lineJoin: .round, miterLimit: 4))
        context.clip()
        context.addPath(shape)
        context.clip()
        if isDark {
            gradient([gray(1, isTab ? 0.18 : 0.03), gray(1, 0.02), gray(1, 0), gray(1, 0.02), gray(1, isTab ? 0.13 : 0.18)], from: top, to: bottom)
        } else {
            gradient([gray(1, 0.6), gray(1, 0), gray(1, 0), gray(1, 0), gray(1, 0.85)], from: top, to: bottom)
        }
        context.restoreGState()

        context.saveGState()
        context.addPath(shape.copy(strokingWithWidth: 2, lineCap: .butt, lineJoin: .round, miterLimit: 4))
        context.clip()
        context.addRect(rect.insetBy(dx: -2, dy: -2))
        context.addPath(shape)
        context.clip(using: .evenOdd)
        gradient(
            isDark ? [gray(0, 0), gray(0, 0.4), gray(0, 0.4), gray(0, 0.4), gray(0, 0)] : [gray(0, 0.02), gray(0, 0.1), gray(0, 0.14), gray(0, 0.11), gray(0, 0.045)],
            from: top, to: bottom
        )
        context.restoreGState()
    }

    // MARK: - Chrome

    private func drawChrome() {
        let strip: CGFloat = 40
        let frame = isDark ? rgb(0x1F2020) : rgb(0xD3E3FD)
        let toolbar = isDark ? rgb(0x3C3C3C) : rgb(0xFFFFFF)
        let ink = isDark ? rgb(0xE3E3E3) : rgb(0x1F1F1F)
        let icons = isDark ? rgb(0xC7C7C7) : rgb(0x474747)
        let field = isDark ? rgb(0x282828) : rgb(0xEDF2FA)
        fill(CGPath(rect: CGRect(x: 0, y: 0, width: size.width, height: size.height + 1), transform: nil), frame)
        // The toolbar is a sheet with round corners of its own.
        let sheet = CGRect(x: 0, y: strip, width: size.width, height: size.height - strip + 1)
        fill(CGPath(roundedRect: sheet, cornerWidth: 8, cornerHeight: 8, transform: nil), toolbar)
        fill(CGPath(rect: sheet.insetBy(dx: 0, dy: 10).offsetBy(dx: 0, dy: 10), transform: nil), toolbar)
        drawWindowButtons(x: 20, y: 20.5, spacing: 23)
        drawChromeTabs(strip: strip, toolbar: toolbar, ink: ink, icons: icons)

        let middle = (strip + size.height - 1) / 2
        glyph(.back, at: CGPoint(x: 23, y: middle), size: 20, color: icons)
        var leading: CGFloat = 23
        if size.width >= 480 {
            leading += 36
            glyph(.forward, at: CGPoint(x: leading, y: middle), size: 20, color: faded(icons, 0.5))
        }
        leading += 36
        drawChromeReload(at: CGPoint(x: leading, y: middle), color: icons)
        leading += 26.5

        var trailing = size.width - 23
        for y in [-5, 0, 5] {
            fill(CGPath(ellipseIn: CGRect(x: trailing - 1.6, y: middle + CGFloat(y) - 1.6, width: 3.2, height: 3.2), transform: nil), icons)
        }
        if size.width >= 420 {
            trailing -= 36
            glyph(.person, at: CGPoint(x: trailing, y: middle), size: 24, color: icons)
        }
        if size.width >= 600 {
            trailing -= 27
            line(from: CGPoint(x: trailing, y: middle - 7), to: CGPoint(x: trailing, y: middle + 7),
                 isDark ? gray(1, 0.18) : rgb(0xD3E3FD), width: 2)
            trailing -= 27
            drawChromeExtensions(at: CGPoint(x: trailing, y: middle), color: icons)
        }
        trailing -= 27

        let omnibox = CGRect(x: leading, y: middle - 17, width: trailing - leading, height: 34)
        guard omnibox.width > 60 else { return }
        fill(capsule(omnibox), field)
        let site = CGRect(x: omnibox.minX + 4.5, y: middle - 12.5, width: 25, height: 25)
        fill(CGPath(ellipseIn: site, transform: nil), isDark ? rgb(0x3C3C3C) : rgb(0xFFFFFF))
        let (host, rest) = settings.shortAddress
        if host.isEmpty {
            glyph(.search, at: CGPoint(x: site.midX, y: site.midY), size: 16, color: icons)
        } else {
            drawChromeSiteSettings(at: CGPoint(x: site.midX, y: site.midY), color: icons)
        }
        var inside = CGRect(x: site.maxX + 8, y: omnibox.minY, width: omnibox.maxX - site.maxX - 8 - 14, height: omnibox.height)
        if omnibox.width >= 200 {
            glyph(.star, at: CGPoint(x: omnibox.maxX - 23, y: middle), size: 17, color: icons)
            inside.size.width -= 28
        }
        let quiet = isDark ? rgb(0xC7C7C7) : rgb(0x4A4D52)
        if host.isEmpty {
            text("Search Google or type a URL", in: inside, size: 13.85, weight: .medium, color: quiet, alignment: .leading, fades: true)
        } else {
            let line = NSMutableAttributedString(attributedString: attributed(host, size: 13.85, weight: .medium, color: ink))
            line.append(attributed(rest, size: 13.85, weight: .medium, color: quiet))
            text(line, in: inside, alignment: .leading, fades: true)
        }
        fill(CGPath(rect: CGRect(x: 0, y: size.height - 1, width: size.width, height: 1), transform: nil),
             isDark ? gray(0, 0.3) : rgb(0xE6E6E6))
    }

    private func drawChromeTabs(strip: CGFloat, toolbar: CGColor, ink: CGColor, icons: CGColor) {
        let titles = [settings.tabTitle] + settings.otherTabs
        // Each tab and the gap after it.
        let first: CGFloat = 86, gap: CGFloat = 6
        let step = min(238, max(30, (size.width - first - 46) / CGFloat(titles.count))), width = step - gap
        let middle: CGFloat = 20.5

        for (index, title) in titles.enumerated() {
            let tab = CGRect(x: first + CGFloat(index) * step, y: 6, width: width, height: strip - 6)
            guard tab.maxX < size.width - 4 else { break }
            let isOpen = index == 0
            if isOpen {
                fill(chromeTab(tab, radius: 10, foot: 12), toolbar)
            } else {
                line(from: CGPoint(x: tab.maxX + gap / 2, y: middle - 7), to: CGPoint(x: tab.maxX + gap / 2, y: middle + 7),
                     isDark ? gray(1, 0.2) : rgb(0xA8C7FA), width: 1.5)
            }
            let shown = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let color = isOpen ? ink : (isDark ? rgb(0xC7C7C7) : rgb(0x474747))
            let icon = CGRect(x: width < 60 ? tab.midX - 8 : tab.minX + 8, y: middle - 8, width: 16, height: 16)
            if !(isOpen && settings.icon.map { drawIcon($0, in: icon, radius: 2) } == true) {
                glyph(.globe, at: CGPoint(x: icon.midX, y: icon.midY), size: 17, color: icons)
            }
            guard width >= 60 else { continue }
            let hasClose = width >= 100 || isOpen
            if hasClose { glyph(.close, at: CGPoint(x: tab.maxX - 15, y: middle), size: 13.7, color: color) }
            text(shown.isEmpty ? "New Tab" : shown,
                 in: CGRect(x: icon.maxX + 8.5, y: middle - 14, width: tab.maxX - (hasClose ? 26 : 8) - icon.maxX - 8.5, height: 28),
                 size: 12, color: color, alignment: .leading, fades: true)
        }
        glyph(.add, at: CGPoint(x: first + step * CGFloat(titles.count) + 14, y: middle), size: 16, color: icons)
    }

    private func drawChromeReload(at center: CGPoint, color: CGColor) {
        let arc = CGMutablePath()
        arc.addArc(center: center, radius: 5.8, startAngle: 0.29, endAngle: 2 * .pi - 0.75, clockwise: false)
        stroke(arc, color, width: 1.7)
        let head = CGMutablePath()
        head.addLines(between: [(6.7, -6.7), (6.7, -0.8), (0.8, -0.8)].map { CGPoint(x: center.x + $0.0, y: center.y + $0.1) })
        head.closeSubpath()
        fill(head, color)
    }

    /// Two sliders: a ring and a line, and the same turned around.
    private func drawChromeSiteSettings(at center: CGPoint, color: CGColor) {
        for side in [CGFloat(-1), 1] {
            let y = center.y + side * 3
            stroke(CGPath(ellipseIn: CGRect(x: center.x + side * 3.8 - 2.1, y: y - 2.1, width: 4.2, height: 4.2), transform: nil), color, width: 1.5)
            let line = CGMutablePath()
            line.move(to: CGPoint(x: center.x - side * 0.4, y: y))
            line.addLine(to: CGPoint(x: center.x - side * 5.3, y: y))
            stroke(line, color, width: 1.5)
        }
    }

    /// A puzzle piece with a notch on the left and two knobs.
    private func drawChromeExtensions(at center: CGPoint, color: CGColor) {
        let body = CGRect(x: center.x - 6.8, y: center.y - 5.8, width: 12.4, height: 11.9), corner: CGFloat = 1
        let path = CGMutablePath()
        path.move(to: CGPoint(x: body.minX, y: body.midY - 2.8))
        path.addArc(tangent1End: CGPoint(x: body.minX, y: body.minY), tangent2End: CGPoint(x: body.midX, y: body.minY), radius: corner)
        path.addArc(tangent1End: CGPoint(x: body.maxX, y: body.minY), tangent2End: CGPoint(x: body.maxX, y: body.midY), radius: corner)
        path.addArc(tangent1End: CGPoint(x: body.maxX, y: body.maxY), tangent2End: CGPoint(x: body.midX, y: body.maxY), radius: corner)
        path.addArc(tangent1End: CGPoint(x: body.minX, y: body.maxY), tangent2End: CGPoint(x: body.minX, y: body.midY), radius: corner)
        path.addLine(to: CGPoint(x: body.minX, y: body.midY + 2.8))
        path.addArc(center: CGPoint(x: body.minX - 0.4, y: body.midY), radius: 2.8, startAngle: .pi / 2, endAngle: -.pi / 2, clockwise: true)
        path.closeSubpath()
        stroke(path, color, width: 1.6)
        for knob in [CGPoint(x: body.midX, y: body.minY - 0.8), CGPoint(x: body.maxX + 0.8, y: body.midY)] {
            fill(CGPath(ellipseIn: CGRect(x: knob.x - 1.8, y: knob.y - 1.8, width: 3.6, height: 3.6), transform: nil), color)
        }
    }

    /// Chrome's tab, which flares into the toolbar at its feet.
    private func chromeTab(_ rect: CGRect, radius r: CGFloat, foot f: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let bottom = rect.maxY + 0.5
        path.move(to: CGPoint(x: rect.minX - f, y: bottom))
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: bottom), tangent2End: CGPoint(x: rect.minX, y: bottom - f), radius: f)
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY), tangent2End: CGPoint(x: rect.minX + r, y: rect.minY), radius: r)
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.minY + r), radius: r)
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: bottom), tangent2End: CGPoint(x: rect.maxX + f, y: bottom), radius: f)
        path.closeSubpath()
        return path
    }

    // MARK: - Window

    private func drawWindowButtons(x: CGFloat, y: CGFloat, spacing: CGFloat) {
        if isDark { return drawDarkWindowButtons(x: x, y: y, spacing: spacing) }
        let colors = [(0xFA6A60, 0xF48A82, 0xD93B36), (0xFAB82D, 0xFDD348, 0xCC7F10), (0x5AC826, 0x99D97A, 0x3C9A1C)]
        for (index, (top, bottom, rim)) in colors.enumerated() {
            let rect = CGRect(x: x + CGFloat(index) * spacing - 7, y: y - 7, width: 14, height: 14)
            let circle = CGPath(ellipseIn: rect, transform: nil)
            context.saveGState()
            context.addPath(circle)
            context.clip()
            gradient([rgb(top), rgb(bottom)], from: CGPoint(x: 0, y: rect.minY), to: CGPoint(x: 0, y: rect.maxY))
            // The rim is darker at the sides.
            context.addPath(circle.copy(strokingWithWidth: 1.5, lineCap: .butt, lineJoin: .round, miterLimit: 4))
            context.clip()
            let edge = rgb(rim), none = faded(edge, 0)
            gradient([edge, none, none, none, edge],
                     from: CGPoint(x: rect.minX, y: 0), to: CGPoint(x: rect.maxX, y: 0))
            context.restoreGState()
        }
    }

    /// In the dark they glow from below and are lit along the top and bottom.
    private func drawDarkWindowButtons(x: CGFloat, y: CGFloat, spacing: CGFloat) {
        for (index, (color, glow)) in [(0xF45247, 0xEF6A62), (0xFCB900, 0xFDCF34), (0x00BC00, 0x52C43D)].enumerated() {
            let center = CGPoint(x: x + CGFloat(index) * spacing, y: y)
            let circle = CGPath(ellipseIn: CGRect(x: center.x - 7, y: y - 7, width: 14, height: 14), transform: nil)
            context.saveGState()
            context.addPath(circle)
            context.clip()
            context.setFillColor(rgb(color))
            context.fill(circle.boundingBox)
            if let space = CGColorSpace(name: CGColorSpace.sRGB),
               let light = CGGradient(colorsSpace: space, colors: [rgb(glow), rgb(glow), faded(rgb(glow), 0)] as CFArray, locations: [0, 0.35, 1]) {
                let source = CGPoint(x: center.x, y: y + 4.5)
                context.drawRadialGradient(light, startCenter: source, startRadius: 0, endCenter: source, endRadius: 7.5, options: [])
            }
            context.addPath(circle.copy(strokingWithWidth: 2, lineCap: .butt, lineJoin: .round, miterLimit: 4))
            context.clip()
            gradient([gray(1, 0.5), gray(1, 0), gray(1, 0), gray(1, 0.4)], from: CGPoint(x: 0, y: y - 7), to: CGPoint(x: 0, y: y + 7),
                     locations: [0, 0.2, 0.8, 1])
            context.restoreGState()
        }
    }

    /// The light along the top of a dark window.
    func drawTopLight(along outline: CGPath) {
        context.saveGState()
        context.addPath(outline.copy(strokingWithWidth: 1.6, lineCap: .butt, lineJoin: .round, miterLimit: 4))
        context.clip()
        gradient([gray(1, 0.34), gray(1, 0.1)], from: .zero, to: CGPoint(x: 0, y: size.height))
        context.restoreGState()
    }

    private func drawIcon(_ data: Data, in rect: CGRect, radius: CGFloat) -> Bool {
        guard let image = BrowserFrameIconCache.image(for: data) else { return false }
        context.saveGState()
        context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.clip()
        context.interpolationQuality = .high
        context.translateBy(x: 0, y: rect.minY + rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: rect)
        context.restoreGState()
        return true
    }

    // MARK: - Shapes

    private func gray(_ white: CGFloat, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: white, green: white, blue: white, alpha: alpha)
    }

    private func rgb(_ hex: Int) -> CGColor {
        CGColor(
            srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: 1
        )
    }

    private func faded(_ color: CGColor, _ alpha: CGFloat) -> CGColor { color.copy(alpha: alpha) ?? color }

    private func capsule(_ rect: CGRect) -> CGPath {
        let radius = min(rect.width, rect.height) / 2
        return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    private func fill(_ path: CGPath, _ color: CGColor) {
        context.setFillColor(color)
        context.addPath(path)
        context.fillPath()
    }

    private func stroke(_ path: CGPath, _ color: CGColor, width: CGFloat) {
        context.setStrokeColor(color)
        context.setLineWidth(width)
        context.addPath(path)
        context.strokePath()
    }

    private func line(from a: CGPoint, to b: CGPoint, _ color: CGColor, width: CGFloat = 1) {
        context.saveGState()
        context.setLineCap(.round)
        context.setLineWidth(width)
        context.setStrokeColor(color)
        context.move(to: a)
        context.addLine(to: b)
        context.strokePath()
        context.restoreGState()
    }

    private func gradient(_ colors: [CGColor], from a: CGPoint, to b: CGPoint, locations: [CGFloat]? = nil, extends: Bool = true) {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locations) else { return }
        context.drawLinearGradient(gradient, start: a, end: b, options: extends ? [.drawsBeforeStartLocation, .drawsAfterEndLocation] : [])
    }

    /// The shadow alone: the shape is filled out of sight and its shadow sent back.
    private func castShadow(of path: CGPath, y: CGFloat, blur: CGFloat, alpha: CGFloat) {
        let shift = size.width + 200
        context.saveGState()
        context.setShadow(
            offset: context.shadowOffset(CGSize(width: shift, height: y)),
            blur: context.shadowBlur(blur), color: gray(0, alpha)
        )
        context.translateBy(x: -shift, y: 0)
        fill(path, gray(0))
        context.restoreGState()
    }

    // MARK: - Symbols

    /// Safari's symbols, as strokes: an SF Symbol is drawn in the pixels
    /// AppKit guesses at, which on a SwiftUI canvas are too few.
    private enum SafariGlyph {
        case sidebar, menu, back, forward, share, add, tabs, search, pageMenu, reload
    }

    private func symbol(_ glyph: SafariGlyph, at center: CGPoint, color: CGColor) {
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: center.x, y: center.y)
        context.setStrokeColor(color)
        context.setFillColor(color)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        func lines(_ points: [(CGFloat, CGFloat)], _ width: CGFloat) {
            context.setLineWidth(width)
            context.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
            context.strokePath()
        }
        func box(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, radius: CGFloat, _ line: CGFloat) {
            context.setLineWidth(line)
            context.addPath(Path(
                roundedRect: CGRect(x: x, y: y, width: width, height: height), cornerRadius: radius, style: .continuous
            ).cgPath)
            context.strokePath()
        }
        switch glyph {
        case .sidebar:
            box(-9, -7, 18, 14, radius: 3.2, 1.5)
            lines([(-3.2, -6.6), (-3.2, 6.6)], 1.3)
            for y in [-3.9, -1.5, 0.9] { lines([(-6.7, y), (-5.5, y)], 1.1) }
        case .menu: lines([(-3.8, -1.9), (0, 1.9), (3.8, -1.9)], 1.6)
        case .back: lines([(3.1, -6.3), (-3.4, 0), (3.1, 6.3)], 1.6)
        case .forward: lines([(-3.1, -6.3), (3.4, 0), (-3.1, 6.3)], 1.6)
        case .share:
            let path = CGMutablePath()
            path.move(to: CGPoint(x: -3, y: -3.8))
            path.addArc(tangent1End: CGPoint(x: -6.6, y: -3.8), tangent2End: CGPoint(x: -6.6, y: 2), radius: 2.4)
            path.addArc(tangent1End: CGPoint(x: -6.6, y: 7.9), tangent2End: CGPoint(x: 0, y: 7.9), radius: 2.4)
            path.addArc(tangent1End: CGPoint(x: 6.6, y: 7.9), tangent2End: CGPoint(x: 6.6, y: 2), radius: 2.4)
            path.addArc(tangent1End: CGPoint(x: 6.6, y: -3.8), tangent2End: CGPoint(x: 3, y: -3.8), radius: 2.4)
            path.addLine(to: CGPoint(x: 3, y: -3.8))
            context.setLineWidth(1.5)
            context.addPath(path)
            context.strokePath()
            lines([(0, 1.6), (0, -9.2)], 1.5)
            lines([(-3, -6.4), (0, -9.4), (3, -6.4)], 1.5)
        case .add:
            lines([(-6.3, 0), (6.3, 0)], 1.6)
            lines([(0, -6.3), (0, 6.3)], 1.6)
        case .tabs:
            box(-3.4, -3.4, 11.6, 11.6, radius: 2.3, 1.5)
            let path = CGMutablePath()
            path.move(to: CGPoint(x: -5.9, y: 4))
            path.addArc(tangent1End: CGPoint(x: -8.2, y: 4), tangent2End: CGPoint(x: -8.2, y: 0), radius: 2)
            path.addArc(tangent1End: CGPoint(x: -8.2, y: -8.2), tangent2End: CGPoint(x: 0, y: -8.2), radius: 2.6)
            path.addArc(tangent1End: CGPoint(x: 4, y: -8.2), tangent2End: CGPoint(x: 4, y: -5.9), radius: 2)
            path.addLine(to: CGPoint(x: 4, y: -5.9))
            context.setLineWidth(1.5)
            context.addPath(path)
            context.strokePath()
        case .search:
            context.setLineWidth(1.3)
            context.strokeEllipse(in: CGRect(x: -5.6, y: -5.6, width: 8.4, height: 8.4))
            lines([(1.7, 1.7), (5.6, 5.6)], 1.4)
        case .pageMenu:
            box(-6.5, -6, 13, 6.4, radius: 1.7, 1.3)
            for y in [3.4, 6.4] {
                context.fillEllipse(in: CGRect(x: -6.9, y: y - 0.8, width: 1.6, height: 1.6))
                lines([(-3.4, y), (6.5, y)], 1.3)
            }
        case .reload:
            context.setLineWidth(1.45)
            context.addArc(
                center: CGPoint(x: 0, y: 0.8), radius: 5.5,
                startAngle: -0.12, endAngle: 1.5 * .pi + 0.12, clockwise: false
            )
            context.strokePath()
            lines([(-1.5, -7.6), (1.3, -4.7), (-1.5, -1.9)], 1.45)
        }
    }

    private func glyph(_ glyph: MaterialGlyph, at center: CGPoint, size: CGFloat, color: CGColor) {
        let scale = size / 960
        var transform = CGAffineTransform(translationX: center.x - size / 2, y: center.y + size / 2).scaledBy(x: scale, y: scale)
        guard let path = MaterialGlyph.paths[glyph]?.copy(using: &transform) else { return }
        fill(path, color)
    }

    // MARK: - Text

    private enum Alignment { case leading, center }

    private func attributed(_ string: String, size: CGFloat, weight: NSFont.Weight, color: CGColor) -> NSAttributedString {
        NSAttributedString(
            // A pasted line break would be drawn as a box.
            string: string.replacingOccurrences(of: "\n", with: " "),
            attributes: [
                .font: NSFont.systemFont(ofSize: size, weight: weight),
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
            ]
        )
    }

    private func textWidth(_ string: String, size: CGFloat, weight: NSFont.Weight) -> CGFloat {
        let line = CTLineCreateWithAttributedString(attributed(string, size: size, weight: weight, color: gray(0)))
        return CTLineGetTypographicBounds(line, nil, nil, nil)
    }

    private func text(
        _ string: String, in rect: CGRect, size: CGFloat, weight: NSFont.Weight = .regular, color: CGColor,
        alignment: Alignment, fades: Bool = false
    ) {
        text(attributed(string, size: size, weight: weight, color: color), in: rect, alignment: alignment, fades: fades)
    }

    /// One line, centered in the height of `rect`. What doesn't fit ends in
    /// an ellipsis, or fades out as Chrome has it.
    private func text(_ string: NSAttributedString, in rect: CGRect, alignment: Alignment, fades: Bool) {
        guard rect.width > 4, string.length > 0,
              let font = string.attribute(.font, at: 0, effectiveRange: nil) as? NSFont else { return }
        var line = CTLineCreateWithAttributedString(string)
        var width = CTLineGetTypographicBounds(line, nil, nil, nil)
        let overflows = width > rect.width + 0.5
        if overflows, !fades {
            let attributes = string.attributes(at: 0, effectiveRange: nil)
            let end = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attributes))
            guard let short = CTLineCreateTruncatedLine(line, rect.width, .end, end) else { return }
            line = short
            width = CTLineGetTypographicBounds(line, nil, nil, nil)
        }
        let x = alignment == .leading || overflows && fades ? rect.minX : rect.midX - width / 2
        let baseline = rect.midY + font.capHeight / 2

        context.saveGState()
        if overflows, fades {
            context.clip(to: rect)
            context.beginTransparencyLayer(in: rect, auxiliaryInfo: nil)
        }
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = CGPoint(x: x, y: baseline)
        CTLineDraw(line, context)
        if overflows, fades {
            context.setBlendMode(.destinationIn)
            gradient([gray(0, 1), gray(0, 0)], from: CGPoint(x: rect.maxX - 22, y: 0), to: CGPoint(x: rect.maxX, y: 0))
            context.endTransparencyLayer()
        }
        context.restoreGState()
    }
}

/// The last tab icons decoded; a canvas draws the same one over and over.
nonisolated private enum BrowserFrameIconCache {
    private final class Entry { let image: CGImage?; init(_ image: CGImage?) { self.image = image } }
    nonisolated(unsafe) private static let cache: NSCache<NSData, Entry> = {
        let cache = NSCache<NSData, Entry>()
        cache.countLimit = 8
        return cache
    }()

    static func image(for data: Data) -> CGImage? {
        if let entry = cache.object(forKey: data as NSData) { return entry.image }
        let image = CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        cache.setObject(Entry(image), forKey: data as NSData)
        return image
    }
}

/// The icons Chrome's toolbar is drawn with: Google's Material Symbols
/// (Apache License 2.0), on their own 960-unit square above the baseline.
nonisolated private enum MaterialGlyph: String, CaseIterable {
    case back, forward, star, close, add, globe, person, search

    static let paths: [MaterialGlyph: CGPath] = Dictionary(
        uniqueKeysWithValues: allCases.map { ($0, SVGPath.path($0.data)) }
    )

    private var data: String {
        switch self {
        case .back: "M800-520H313l224-224-57-56-320 320 320 320 57-56-224-224h487v-80Z"
        case .forward: "M647-440H160v-80h487L423-744l57-56 320 320-320 320-57-56 224-224Z"
        case .star: "m354-287 126-76 126 77-33-144 111-96-146-13-58-136-58 135-146 13 111 97-33 143ZM233-120l65-281L80-590l288-25 112-265 112 265 288 25-218 189 65 281-247-149-247 149Z"
        case .close: "m256-200-56-56 224-224-224-224 56-56 224 224 224-224 56 56-224 224 224 224-56 56-224-224-224 224Z"
        case .add: "M440-440H200v-80h240v-240h80v240h240v80H520v240h-80v-240Z"
        case .globe: "M480-80q-83 0-156-31.5T197-197q-54-54-85.5-127T80-480q0-83 31.5-156T197-763q54-54 127-85.5T480-880q83 0 156 31.5T763-763q54 54 85.5 127T880-480q0 83-31.5 156T763-197q-54 54-127 85.5T480-80Zm-43-61v-82q-35 0-59-26t-24-61v-44L149-559q-5 20-7 39.5t-2 39.5q0 130 84.5 227T437-141Zm294-108q44-48 66.5-107.5T820-480q0-106-58-192.5T607-799v18q0 35-24 61t-59 26h-87v87q0 17-13.5 28T393-568h-83v88h258q17 0 28 13t11 30v127h43q29 0 51 17t30 44Z"
        case .person: "M222-255q63-44 125-67.5T480-346q71 0 133.5 23.5T739-255q44-54 62.5-109T820-480q0-145-97.5-242.5T480-820q-145 0-242.5 97.5T140-480q0 61 19 116t63 109Zm257.81-195q-57.81 0-97.31-39.69-39.5-39.68-39.5-97.5 0-57.81 39.69-97.31 39.68-39.5 97.5-39.5 57.81 0 97.31 39.69 39.5 39.68 39.5 97.5 0 57.81-39.69 97.31-39.68 39.5-97.5 39.5Zm.66 370Q398-80 325-111.5t-127.5-86q-54.5-54.5-86-127.27Q80-397.53 80-480.27 80-563 111.5-635.5q31.5-72.5 86-127t127.27-86q72.76-31.5 155.5-31.5 82.73 0 155.23 31.5 72.5 31.5 127 86t86 127.03q31.5 72.53 31.5 155T848.5-325q-31.5 73-86 127.5t-127.03 86Q562.94-80 480.47-80Zm-.47-60q55 0 107.5-16T691-212q-51-36-104-55t-107-19q-54 0-107 19t-104 55q51 40 103.5 56T480-140Zm0-370q34 0 55.5-21.5T557-587q0-34-21.5-55.5T480-664q-34 0-55.5 21.5T403-587q0 34 21.5 55.5T480-510Zm0-77Zm0 374Z"
        case .search: "M378-329q-108.16 0-183.08-75Q120-479 120-585t75-181q75-75 181.5-75t181 75Q632-691 632-584.85 632-542 618-502q-14 40-42 75l242 240q9 8.56 9 21.78T818-143q-9 9-22.22 9-13.22 0-21.78-9L533-384q-30 26-69.96 40.5Q423.08-329 378-329Zm-1-60q81.25 0 138.13-57.5Q572-504 572-585t-56.87-138.5Q458.25-781 377-781q-82.08 0-139.54 57.5Q180-666 180-585t57.46 138.5Q294.92-389 377-389Z"
        }
    }
}

/// Reads the path commands Material Symbols use: lines, and quadratic curves
/// with their smooth form, absolute and relative.
nonisolated private enum SVGPath {
    static func path(_ data: String) -> CGPath {
        let path = CGMutablePath()
        let scanner = Scanner(string: data)
        scanner.charactersToBeSkipped = CharacterSet(charactersIn: " ,\n")
        var command: Character = "M", current = CGPoint.zero, start = CGPoint.zero
        var control: CGPoint?
        func number() -> CGFloat? { scanner.scanDouble().map { CGFloat($0) } }

        while !scanner.isAtEnd {
            if let letter = scanner.scanCharacter(from: .letters) {
                command = letter
                if letter == "Z" || letter == "z" {
                    path.closeSubpath()
                    current = start
                    control = nil
                    continue
                }
            }
            let from = command.isLowercase ? current : .zero
            func point() -> CGPoint? {
                guard let x = number(), let y = number() else { return nil }
                return CGPoint(x: from.x + x, y: from.y + y)
            }
            var curve: CGPoint?
            switch command.uppercased() {
            case "M":
                guard let next = point() else { return path }
                path.move(to: next)
                (current, start) = (next, next)
                // Further pairs after a move are lines.
                command = command == "m" ? "l" : "L"
            case "L":
                guard let next = point() else { return path }
                path.addLine(to: next)
                current = next
            case "H":
                guard let x = number() else { return path }
                current.x = from.x + x
                path.addLine(to: current)
            case "V":
                guard let y = number() else { return path }
                current.y = from.y + y
                path.addLine(to: current)
            case "Q", "T":
                if command.uppercased() == "Q" {
                    curve = point()
                } else {
                    // The last control point, mirrored.
                    curve = control.map { CGPoint(x: 2 * current.x - $0.x, y: 2 * current.y - $0.y) } ?? current
                }
                guard let bend = curve, let next = point() else { return path }
                path.addQuadCurve(to: next, control: bend)
                current = next
            default:
                assertionFailure("Unsupported SVG path command \(command)")
                return path
            }
            control = curve
        }
        return path
    }
}

private extension Scanner {
    nonisolated func scanCharacter(from set: CharacterSet) -> Character? {
        let index = currentIndex
        guard let character = scanCharacter(), character.unicodeScalars.allSatisfy(set.contains) else {
            currentIndex = index
            return nil
        }
        return character
    }
}
