//
//  CropEdgeMap.swift
//  Screendrop
//
//  The straight lines in a picture that a crop can hold on to: the sides of
//  windows, panels, images and tables. It keeps the picture's pixels while
//  cropping and looks for lines only where a dragged edge is, so a whole
//  screenshot never has to be analysed up front.
//

import CoreGraphics
import Foundation
import ImageIO

nonisolated struct CropEdgeMap: Sendable {
    enum Axis { case vertical, horizontal }

    struct Line: Equatable {
        /// The boundary between pixel `position - 1` and pixel `position`.
        var position: CGFloat
        /// How much of the span it runs along, 0...1.
        var strength: CGFloat
    }

    let width: Int
    let height: Int
    /// 32 bits a pixel, rows from the top, in the picture's own colours.
    private let pixels: [UInt32]
    private let space: CGColorSpace

    /// Above this, holding the pixels costs more memory than snapping is worth.
    private static let maximumPixelCount = 40_000_000
    /// How different two neighbouring pixels must be in some channel (of
    /// 255). Low enough for the pale hairlines and panels of a light window.
    private static let contrast: Int = 6

    init?(image: CGImage) {
        let width = image.width, height = image.height
        guard width > 1, height > 1, width * height <= Self.maximumPixelCount,
              let space = Self.space(for: image) else { return nil }
        var drew = false
        let pixels = [UInt32](unsafeUninitializedCapacity: width * height) { buffer, count in
            buffer.initialize(repeating: 0)
            count = width * height
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                bitmapInfo: Self.bitmapInfo.rawValue
            ) else { return }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            drew = true
        }
        guard drew else { return nil }
        self.width = width
        self.height = height
        self.pixels = pixels
        self.space = space
    }

    private static let bitmapInfo = CGBitmapInfo(
        rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    )

    /// The space a picture is copied in: its own, when it can be drawn to.
    static func space(for image: CGImage) -> CGColorSpace? {
        image.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil }
            ?? CGColorSpace(name: CGColorSpace.sRGB)
    }

    /// A part of the picture, from the pixels already here.
    func image(of part: CGRect) -> CGImage? {
        guard CGRect(x: 0, y: 0, width: width, height: height).contains(part), part == part.integral, !part.isEmpty
        else { return nil }
        let x = Int(part.minX), y = Int(part.minY), columns = Int(part.width), rows = Int(part.height)
        var data = Data(capacity: columns * rows * 4)
        pixels.withUnsafeBufferPointer { buffer in
            for row in y..<(y + rows) {
                data.append(UnsafeBufferPointer(rebasing: buffer[(row * width + x)..<(row * width + x + columns)]))
            }
        }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: columns, height: rows, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: columns * 4,
            space: space, bitmapInfo: Self.bitmapInfo, provider: provider, decode: nil,
            shouldInterpolate: true, intent: .defaultIntent
        )
    }

    @concurrent
    static func load(_ url: URL) async -> CropEdgeMap? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        return CropEdgeMap(image: image)
    }

    /// The line to hold an edge at `position` to: a clear one no further than
    /// `radius`, preferring long and near ones. `span` is the stretch of the
    /// other axis the edge covers.
    func line(_ axis: Axis, near position: CGFloat, radius: CGFloat, span: ClosedRange<CGFloat>) -> Line? {
        let limit = axis == .vertical ? width : height
        let across = axis == .vertical ? height : width
        let from = max(0, Int(span.lowerBound.rounded())), to = min(across, Int(span.upperBound.rounded()))
        guard radius > 0, to - from >= 8 else { return nil }

        // Neighbours beyond the radius are looked at too: in a photo or a
        // pattern every position scores, so none of them is a line.
        let reach = max(radius, 8)
        let first = max(1, Int((position - reach).rounded(.up)))
        let last = min(limit - 1, Int((position + reach).rounded(.down)))
        guard first <= last else { return nil }

        let length = to - from
        let step = max(1, length / 1200)
        let scores = pixels.withUnsafeBufferPointer { buffer in
            (first...last).map { run(axis, at: $0, from: from, to: to, step: step, in: buffer) }
        }
        let typical = scores.sorted()[scores.count / 2]
        // A short edge has to be a line for most of its length; a long one
        // only for a stretch as long as a control's side.
        let needed = min(max(48, Double(length) * 0.1), Double(length) * 0.6)

        var best: (line: Line, value: CGFloat)?
        for (index, score) in scores.enumerated() {
            let candidate = CGFloat(first + index)
            let distance = abs(candidate - position)
            guard distance <= radius, Double(score) >= needed, score >= typical * 2 else { continue }
            let strength = min(1, CGFloat(score) / CGFloat(length))
            let value = min(1, strength * 2) - 0.6 * distance / radius
            if value > best?.value ?? -.infinity {
                best = (Line(position: candidate, strength: strength), value)
            }
        }
        return best?.line
    }

    /// The longest stretch along which the picture changes at `position`, in
    /// pixels. Small breaks, such as rounded corners or text touching the
    /// line, count against it rather than ending it.
    private func run(
        _ axis: Axis, at position: Int, from: Int, to: Int, step: Int, in buffer: UnsafeBufferPointer<UInt32>
    ) -> Int {
        let stride = axis == .vertical ? width * step : step
        var index = axis == .vertical ? from * width + position : position * width + from
        let back = axis == .vertical ? 1 : width
        var current = 0, longest = 0
        for _ in Swift.stride(from: from, to: to, by: step) {
            current = differs(buffer[index], buffer[index - back]) ? current + 1 : max(0, current - 3)
            if current > longest { longest = current }
            index += stride
        }
        return longest * step
    }

    @inline(__always)
    private func differs(_ a: UInt32, _ b: UInt32) -> Bool {
        if a == b { return false }
        return abs(Int(a & 0xFF) - Int(b & 0xFF)) >= Self.contrast
            || abs(Int((a >> 8) & 0xFF) - Int((b >> 8) & 0xFF)) >= Self.contrast
            || abs(Int((a >> 16) & 0xFF) - Int((b >> 16) & 0xFF)) >= Self.contrast
    }
}
