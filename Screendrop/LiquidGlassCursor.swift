//  LiquidGlassCursor.swift
//  Screendrop

import Accelerate
import CoreGraphics
import Foundation

/// Offline counterpart of a 40-point clear glass circle. All distances below
/// are in the 2x reference image. Render at twice that resolution so the
/// narrow return at the rim survives enlargement on a 4K canvas.
nonisolated enum LiquidGlassCursor {
    private static let side = 168
    private static let sampleSide = 128
    private static let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue
        | CGBitmapInfo.byteOrder32Little.rawValue

    // Measured by sweeping a black/white boundary across a native glass
    // circle. Each pair is (distance from center, signed source radius).
    // Beyond the caustic the image reverses, crossing the axis at the lip.
    private static let profile: [(Float, Float)] = [
        (0, 0), (11.5, 11.5), (14.5, 14.14), (17.5, 16.24),
        (20.5, 17.71), (22.5, 18.34), (24.5, 18.61), (25.5, 18.62),
        (27.5, 18.37), (29.5, 17.63), (31.5, 16.38), (33.5, 14.41),
        (34.5, 13.05), (35.5, 11.4), (36.5, 9.33), (37.5, 6.67),
        (38.5, 3.02), (39.5, -2.46), (40, -6)
    ]

    private struct Ray {
        let destination: Int
        let source: Int
        let highlight: Float
    }

    // Geometry and illumination never depend on the frame or pointer size.
    private static let rays: [Ray] = {
        var result: [Ray] = []
        for row in 0..<side {
            for column in 0..<side {
                let x = (Float(column) + 0.5) / 2 - 42
                let y = (Float(row) + 0.5) / 2 - 42
                let r = hypotf(x, y)
                guard r < 40 else { continue }
                let i = profile.firstIndex { $0.0 >= r }!
                let (a, u) = profile[i - 1]
                let (b, v) = profile[i]
                let scale = (u + (v - u) * (r - a) / (b - a)) * 2 / r
                let sx = Int(64 + x * scale)
                let sy = Int(64 + y * scale)
                let vertical = abs(y / r)
                let sheen = 0.14 * powf(r / 40, 9) * powf(vertical, 6)
                let lip = 0.40 * min(1, max(0, (r - 37.9) / 1.45)) * vertical * vertical
                result.append(Ray(destination: row * side + column,
                                  source: sy * sampleSide + sx, highlight: sheen + lip))
            }
        }
        return result
    }()

    /// Read directly from the locked, already composited BGRA canvas. Keep
    /// the work bounded to the lens, even when exporting very large frames.
    static func draw(in context: CGContext, center: CGPoint, radius: CGFloat) -> Bool {
        guard radius.isFinite, radius > 0, center.x.isFinite, center.y.isFinite,
              let data = context.data, let space = context.colorSpace else { return false }
        let extent = radius * 1.05
        let rect = CGRect(x: center.x - extent, y: center.y - extent,
                          width: extent * 2, height: extent * 2)
        guard rect.intersects(context.boundingBoxOfClipPath) else { return true }
        // Limit the affine resampler's source (and any scratch storage)
        // to a small view onto the canvas. Memory rows run top down.
        let bounds = CGRect(x: 0, y: 0, width: context.width, height: context.height)
        let region = rect.insetBy(dx: -4, dy: -4).integral.intersection(bounds)
        guard !region.isEmpty else { return true }
        context.flush()
        let top = context.height - Int(region.maxY)
        let offset = top * context.bytesPerRow + Int(region.minX) * 4
        var frame = vImage_Buffer(data: data.advanced(by: offset), height: vImagePixelCount(region.height),
                                  width: vImagePixelCount(region.width), rowBytes: context.bytesPerRow)
        let zoom = Float(80 / radius)
        var transform = vImage_AffineTransform(
            a: zoom, b: 0, c: 0, d: zoom,
            tx: 64 - Float(center.x - region.minX) * zoom,
            ty: 64 - Float(region.maxY - center.y) * zoom
        )
        let flags = vImage_Flags(kvImageEdgeExtend)
        guard var patch = try? vImage_Buffer(width: sampleSide, height: sampleSide, bitsPerPixel: 32)
        else { return false }
        defer { patch.free() }
        guard vImageAffineWarp_ARGB8888(&frame, &patch, nil, &transform, nil, flags) == kvImageNoError,
              let lens = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                   bytesPerRow: side * 4, space: space, bitmapInfo: bitmapInfo),
              let pixels = lens.data?.assumingMemoryBound(to: SIMD4<UInt8>.self)
        else { return false }

        // A soft outer contour remains visible on white even when the
        // specular highlights have clipped to white themselves.
        let rim = CGRect(x: 2, y: 2, width: 164, height: 164)
        lens.addEllipse(in: rim)
        lens.clip()
        let ink = CGColor(gray: 0, alpha: 0.34)
        let clear = CGColor(gray: 0, alpha: 0)
        if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceGray(),
                                     colors: [clear, ink, clear] as CFArray, locations: nil) {
            lens.drawLinearGradient(gradient, start: CGPoint(x: 84, y: 2),
                                    end: CGPoint(x: 84, y: 166), options: [])
        }
        lens.flush()
        guard shade(&patch, into: pixels), let image = lens.makeImage() else { return false }
        context.interpolationQuality = .high
        context.draw(image, in: rect)
        return true
    }

    // Mix narrow and wide diffusion before refraction. Blurring afterwards
    // would erase the stretched lettering and the sharp mirrored rim.
    private static func shade(_ patch: inout vImage_Buffer, into pixels: UnsafeMutablePointer<SIMD4<UInt8>>) -> Bool {
        let size = vImagePixelCount(sampleSide)
        var near = vImage_Buffer()
        var far = vImage_Buffer()
        defer { near.free(); far.free() }
        let flags = vImage_Flags(kvImageEdgeExtend)
        guard vImageBuffer_Init(&near, size, size, 32, 0) == kvImageNoError,
              vImageBuffer_Init(&far, size, size, 32, 0) == kvImageNoError,
              vImageTentConvolve_ARGB8888(&patch, &near, nil, 0, 0, 7, 7, nil, flags) == kvImageNoError,
              vImageTentConvolve_ARGB8888(&patch, &far, nil, 0, 0, 41, 41, nil, flags) == kvImageNoError
        else { return false }
        guard near.rowBytes == sampleSide * 4, far.rowBytes == sampleSide * 4 else { return false }
        let sharp = near.data.assumingMemoryBound(to: SIMD4<UInt8>.self)
        let soft = far.data.assumingMemoryBound(to: SIMD4<UInt8>.self)
        for ray in rays {
            let sample = SIMD4<Float>(sharp[ray.source]) * 0.44 + SIMD4<Float>(soft[ray.source]) * 0.56
            let luminance = sample.x * 0.072 + sample.y * 0.715 + sample.z * 0.213
            let base = sample * 1.055 + (32 - 0.10 * luminance)
            let lit = base + (base * 0.45 + 210) * ray.highlight
            var color = SIMD4<UInt8>(lit.clamped(lowerBound: .zero, upperBound: .init(repeating: 255)))
            color.w = 255
            pixels[ray.destination] = color
        }
        return true
    }

    static func drawSwatch(in context: CGContext, disc: CGRect) {
        guard let tile = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                   bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmapInfo)
        else { return }
        tile.setFillColor(CGColor(red: 0.61, green: 0.84, blue: 1, alpha: 1))
        tile.fill(CGRect(x: 0, y: 0, width: side, height: side))
        tile.setFillColor(CGColor(red: 0.09, green: 0.26, blue: 0.66, alpha: 1))
        tile.fillEllipse(in: CGRect(x: -60, y: -100, width: 180, height: 200))
        guard draw(in: tile, center: CGPoint(x: 84, y: 84), radius: 80),
              let image = tile.makeImage() else { return }
        context.addEllipse(in: disc)
        context.clip()
        context.draw(image, in: disc.insetBy(dx: -disc.width / 40, dy: -disc.height / 40))
    }
}
