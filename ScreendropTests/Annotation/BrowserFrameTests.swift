import AppKit
import SwiftUI
import Testing
@testable import Screendrop

/// The browser window drawn around a screenshot or recording: the picture stays whole under it, the
/// room it takes is the same everywhere, and it survives being saved.
@Suite(.serialized) struct BrowserFrameTests {
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    static func page(_ width: Int, _ height: Int) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    static func browser(_ browser: BrowserFrameSettings) -> AnnotationScreenshotBorderSettings {
        .init(style: .browser, isEnabled: true, browser: browser)
    }

    /// Writes pictures to look at when SCREENDROP_BROWSER_SHEET names a folder.
    static func save(_ image: CGImage, _ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["SCREENDROP_BROWSER_SHEET"] else { return }
        let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        try? data?.write(to: URL(fileURLWithPath: folder).appending(path: "\(name).png"))
    }

    static let all: [(String, BrowserFrameSettings)] = [
        ("safari-light", .init(title: "Screendrop for Mac", address: "https://www.screendrop.app/features")),
        ("safari-dark", .init(appearance: .dark, title: "Screendrop for Mac", address: "screendrop.app")),
        ("safari-tabs", .init(title: "Screendrop for Mac", address: "screendrop.app", otherTabs: ["GitHub", "A page with a rather long title that won’t fit", "日本語 🎉"], showsTabs: true)),
        ("safari-dark-tabs", .init(appearance: .dark, title: "Screendrop for Mac", address: "screendrop.app", otherTabs: ["GitHub", "News"], showsTabs: true)),
        ("safari-one-tab", .init(title: "Screendrop for Mac", address: "screendrop.app", showsTabs: true)),
        ("safari-compact", .init(address: "", showsTabs: false)),
        ("chrome-light", .init(browser: .chrome, title: "Screendrop for Mac: screenshots and recordings", address: "https://www.screendrop.app/features", otherTabs: ["GitHub", "News"])),
        ("chrome-dark", .init(browser: .chrome, appearance: .dark, title: "Screendrop", address: "screendrop.app/features", otherTabs: ["GitHub", "News"])),
        ("chrome-empty", .init(browser: .chrome, title: "", address: "")),
    ]

    @Test func thePictureIsWholeUnderTheBar() throws {
        for (name, settings) in Self.all {
            for (width, height) in [(1440, 900), (500, 900), (1600, 240), (2880, 1800)] {
                var look = AnnotationBackgroundSettings()
                look.style = .gradient(AnnotationBackgroundGradient.presets.last!)
                look.setBorder(Self.browser(settings))
                let layout = AnnotationBackgroundLayout.make(contentSize: CGSize(width: width, height: height), settings: look)
                let image = try AnnotationBackgroundRenderer.compose(
                    contentImage: Self.page(width, height), settings: look, colorSpace: Self.space
                )
                Self.save(image, "\(name)-\(width)x\(height)")
                let bitmap = NSBitmapImageRep(cgImage: image)
                func isPage(_ x: CGFloat, _ y: CGFloat) -> Bool {
                    let color = bitmap.colorAt(x: Int(x), y: Int(y))!
                    return color.redComponent > 0.97 && color.greenComponent < 0.03
                }
                let rect = layout.imageRect, top = rect.minY - layout.cardRect.minY
                let what = "\(name) \(width)x\(height)"
                require(rect.size == CGSize(width: width, height: height), "the page changed size (\(what))")
                require(top > 10 && top < CGFloat(height) * 0.6, "the bar is \(top) high (\(what))")
                // Square under the bar, rounded at the bottom.
                require(isPage(rect.minX, rect.minY + 1) && isPage(rect.maxX - 1, rect.minY + 1), "the page's top is cut (\(what))")
                require(isPage(rect.midX, rect.maxY - 1) && !isPage(rect.minX, rect.maxY - 1), "the page's bottom (\(what))")
                require(!isPage(rect.midX, rect.minY - 2), "the page shows over the bar (\(what))")
            }
        }
    }

    /// The bar is a picture's own size times a number, so a preview and an export agree.
    @Test func theRoomItTakesIsInProportion() {
        for (_, settings) in Self.all {
            let metrics = settings.metrics
            for size in [CGSize(width: 1440, height: 900), CGSize(width: 300, height: 900), CGSize(width: 2000, height: 100)] {
                let top = metrics.top(for: size)
                let half = metrics.top(for: CGSize(width: size.width / 2, height: size.height / 2))
                requireClose(half * 2, top, 0.001, "half the size")
                let window = CGRect(x: 10, y: 20, width: size.width, height: size.height + top)
                let content = metrics.contentRect(inWindow: window)
                requireClose(content.height, size.height, 0.01, "the page in a window")
                requireClose(content.maxY, window.maxY, 0.001, "the page's bottom")
            }
        }
    }

    @Test func theWindowFitsInStudiosCanvas() {
        for (name, settings) in Self.all {
            for canvas in [CGSize(width: 1920, height: 1080), CGSize(width: 1080, height: 1920), CGSize(width: 1000, height: 1000)] {
                for fit in [RecordingStudioLayout.ContentMode.fit, .fill] {
                    var style = RecordingStudioStyle()
                    style.setBorder(Self.browser(settings))
                    let base = RecordingStudioLayout.make(
                        canvasSize: canvas, style: style, contentAspect: 16 / 9, contentMode: fit
                    )
                    let bounds = CGRect(origin: .zero, size: canvas).insetBy(dx: -1.5, dy: -1.5)
                    let inset = style.padding * min(canvas.width, canvas.height)
                    require(bounds.insetBy(dx: inset, dy: inset).contains(base.windowRect), "\(name) leaves its padding: \(base.windowRect) in \(canvas)")
                    requireClose(base.windowRect.midY, canvas.height / 2, 1, "centered")
                    for screenFit in [RecordingCameraLayout.ScreenFit.fit, .fill] {
                        var split = RecordingCameraLayout(kind: .split)
                        split.screenFit = screenFit
                        let frame = RecordingCameraLayoutResolver(base: base, style: style, showsCamera: true).frame(for: split)
                        let window = base.applying(frame).windowRect
                        require(bounds.contains(window), "\(name) in a split is at \(window) in \(canvas)")
                        require(!window.insetBy(dx: 1, dy: 1).intersects(frame.cameraRect), "\(name) covers the camera")
                    }
                }
            }
        }
        // Original keeps every pixel of the recording.
        var style = RecordingStudioStyle()
        style.setBorder(Self.browser(.init()))
        let source = CGSize(width: 1920, height: 1080)
        let canvas = RecordingStudioLayout.originalCanvasSize(sourceSize: source, style: style, contentCropRect: CropGeometry.unit)
        let layout = RecordingStudioLayout.make(canvasSize: canvas, style: style, usesUniformPadding: true, contentAspect: 16 / 9, contentMode: .fit)
        requireClose(layout.cardRect.width, 1920, 0.01, "original width")
        requireClose(layout.cardRect.height, 1080, 0.01, "original height")
    }

    @Test func itIsSavedAndBringsItsCorners() throws {
        var look = AnnotationBackgroundSettings()
        let usual = look.cornerRadius
        var browser = Self.all[6].1
        browser.icon = Data([1, 2, 3])
        look.setBorder(Self.browser(browser))
        #expect(look.cornerRadius == BrowserFrameSettings.Browser.chrome.cornerRadius)
        let data = try JSONEncoder().encode(StoredBackground(look))
        #expect(try JSONDecoder().decode(StoredBackground.self, from: data).settings == look)
        // Off again, the corners are as they were; changed by hand, they stay.
        var off = look.border
        off.isEnabled = false
        look.setBorder(off)
        #expect(look.cornerRadius == usual)
        look.setBorder(Self.browser(browser))
        look.cornerRadius = 0.07
        look.setBorder(off)
        #expect(look.cornerRadius == 0.07)
        // A file that says nothing about browsers, and one that says nonsense.
        #expect(StoredScreenshotBorder(.init()).browser == nil)
        let odd = #"{"browser":"netscape","size":900,"otherTabs":["a"],"title":4}"#
        let read = try JSONDecoder().decode(BrowserFrameSettings.self, from: Data(odd.utf8))
        #expect(read.browser == .safari && read.size == 1.8 && read.otherTabs == ["a"] && read.title == "Example")
    }

    /// A recording in a browser, settled and zoomed in: the bar is never covered.
    @Test func aRecordingShowsTheBar() async throws {
        try await Fixture.studio { model, _ in
            for browser in [Self.all[0].1, Self.all[6].1] {
                model.style.padding = 0.08
                model.style.background = .solid(.blue)
                model.style.setBorder(Self.browser(browser))
                let still = try await model.previewStill(at: 0.5)
                Self.save(still, "studio-\(browser.browser.rawValue)")
                let canvas = CGSize(width: still.width, height: still.height)
                let layout = RecordingStudioLayout.studioCanvas(for: model, size: canvas)
                let bitmap = NSBitmapImageRep(cgImage: still)
                func level(_ x: CGFloat, _ y: CGFloat) -> CGFloat { bitmap.colorAt(x: Int(x), y: Int(y))!.greenComponent * 255 }
                let card = layout.cardRect, gray = CGFloat(Fixture.gray(second: 0))
                require(abs(level(card.midX, card.midY) - gray) < 12, "the recording is not in the window")
                require(abs(level(card.minX + 2, card.minY + 3) - gray) < 12, "its top corner is cut")
                require(abs(level(card.midX, card.minY - 4) - gray) > 20, "the bar is not over it")
            }
        }
    }

    /// On its way into a split the window moves and changes shape with every frame, and the bar with it.
    @Test func aMovingWindowKeepsItsBar() async throws {
        let session = try await Fixture.recording()
        defer { RecordingSessionStore.deleteSession(session) }
        try await Fixture.movie(seconds: 6, hasSound: false, at: session.cameraURL)
        var style = RecordingStudioStyle(background: .solid(.blue), padding: 0.08)
        style.setBorder(Self.browser(Self.all[2].1))
        style.camera.layout = .init(kind: .pictureInPicture)
        try session.writeEditDocument(RecordingEditDocument(
            style: style, zoomEnabled: true,
            zoomCues: [ZoomCue(start: 3.5, end: 5.5, zoom: 2)],
            cameraLayoutCues: [.init(start: 1, end: 3, layout: .init(kind: .split))]
        ))
        var configuration = try await RecordingSessionRenderer.makeConfiguration(for: session)
        configuration.exportSettings.motionBlurEnabled = false
        for time in [0.5, 1.1, 1.25, 1.4, 2, 4.5] {
            let still = try await RecordingStudioExporter().still(configuration, at: time, maxPixels: 2400)
            Self.save(still, "moving-\(time)")
            // Safari's buttons are on it at every moment.
            let bitmap = NSBitmapImageRep(cgImage: still)
            var red = 0
            for y in 0..<still.height {
                for x in 0..<still.width / 2 {
                    let c = bitmap.colorAt(x: x, y: y)!
                    if c.redComponent > 0.8, c.greenComponent < 0.65, c.blueComponent < 0.65 { red += 1 }
                }
            }
            require(red > 2, "no window buttons at \(time) s")
        }
    }

    /// The inspector and the canvas's own view, to look at.
    @Test func theViewsDraw() throws {
        for (index, name) in [(0, "safari-plain"), (2, "safari"), (6, "chrome")] {
            let settings = Self.all[index].1
            let size = CGSize(width: 900, height: 560), top = settings.metrics.top(for: size)
            let view = VStack(alignment: .leading, spacing: 20) {
                Color.pink.frame(width: size.width, height: size.height)
                    .background(alignment: .bottom) {
                        BrowserFrameView(settings: settings, content: size, top: top,
                                         cornerRadii: .init(topLeading: 20, bottomLeading: 20, bottomTrailing: 20, topTrailing: 20))
                    }
                    .padding(.top, top)
                AnnotationScreenshotBorderInspector(settings: .constant(Self.browser(settings)), onEditorAction: {})
                    .frame(width: 280)
            }
            .padding(30)
            .background(Color(white: 0.92))
            let host = NSHostingView(rootView: view.environment(\.colorScheme, .light))
            host.frame = CGRect(origin: .zero, size: host.fittingSize)
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let image = try #require(bitmap.cgImage)
            Self.save(image, "view-\(name)")
            #expect(image.width > 800)
        }
    }
}
