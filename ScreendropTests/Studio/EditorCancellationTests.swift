import AppKit
import CoreText
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Screendrop

/// Text recognition and timeline thumbnails let go when they are cancelled.
struct EditorCancellationTests {
    static func textFixture() -> URL {
        let width = 1800, height = 1200
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let attributes: [NSAttributedString.Key: Any] = [
            .font: CTFontCreateWithName("Helvetica" as CFString, 32, nil),
            .foregroundColor: CGColor(gray: 0, alpha: 1)
        ]
        for y in stride(from: 60, to: height - 30, by: 55) {
            context.textPosition = CGPoint(x: 40, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(
                string: "Contact: hello@example.com — Screendrop cancellation fixture", attributes: attributes)), context)
        }
        let url = FileManager.default.temporaryDirectory.appending(path: "screendrop-editor-cancellation.png")
        let writer = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(writer, context.makeImage()!, nil)
        require(CGImageDestinationFinalize(writer))
        return url
    }

    @Test("cancelled work publishes nothing") static func cancellation() async throws {
        let url = textFixture()
        defer { try? FileManager.default.removeItem(at: url) }
        let recognized = await SmartRedactionRecognizer.sensitiveRegions(at: url)
        require(recognized.contains { $0.text.contains("hello@example.com") }, "Uncancelled OCR must still find sensitive text")
        let preCancelled = Task { await SmartRedactionRecognizer.sensitiveRegions(at: url) }
        preCancelled.cancel()
        let early = await preCancelled.value
        require(early.isEmpty)
        let inFlight = Task { await SmartRedactionRecognizer.sensitiveRegions(at: url) }
        try await Task.sleep(for: .milliseconds(10))
        inFlight.cancel()
        let late = await inFlight.value
        require(late.isEmpty, "Cancelled recognition must not publish regions")

        let movie = try await Fixture.movie(seconds: 0.5)
        defer { try? FileManager.default.removeItem(at: movie) }
        let store = RecordingTimelineThumbnailStore()
        store.prepare(url: movie, duration: 0.1)
        let grid = store.grid(forTargetSpan: 0.1)
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while store.image(in: grid, tileIndex: 0) == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        require(store.image(in: grid, tileIndex: 0) != nil, "Thumbnail fixture must load")
        store.releaseResources()
        require(store.image(in: grid, tileIndex: 0) == nil)
        for _ in 0..<10 {
            store.prepare(url: movie, duration: 0.1)
            // Allow background work to start, then close the consumer.
            try await Task.sleep(for: .milliseconds(1))
            store.releaseResources()
        }
        try await Task.sleep(for: .milliseconds(200))
        require(store.image(in: grid, tileIndex: 0) == nil && store.onChange == nil,
                     "Late thumbnail completions must not repopulate a closed store")
    }
}
