//
//  SoftShadow.swift
//  Screendrop
//
//  The wide, soft shadow under a card. Core Graphics blurs it at full size,
//  which is nearly all the work of composing a large screenshot. A wide blur
//  keeps no fine detail, so this one is made small and scaled up: the same
//  picture to within 4 of 255 levels, for a fraction of the time.
//

import CoreGraphics
import CoreImage

nonisolated enum SoftShadow {
    /// The blur is made at the size where its deviation is this many pixels.
    private static let smallSigma: CGFloat = 16

    private static let context = CIContext(options: [
        .cacheIntermediates: false,
        // Only coverage is blurred, so there is no color to manage.
        .workingColorSpace: NSNull()
    ])

    /// Draws the shadow of `path` outside of it, leaving what is inside as it
    /// was. `drop` is how far it falls, in a context whose y axis points up.
    /// The context may be moved and scaled, but not turned.
    static func draw(around path: CGPath, blur: CGFloat, drop: CGFloat, alpha: CGFloat, in context: CGContext) {
        let area = context.boundingBoxOfClipPath
        let card = path.boundingBoxOfPath
        let density = abs(context.ctm.a)
        guard !area.isEmpty, !card.isEmpty, alpha > 0, density > 0 else { return }

        // Core Graphics' blur is a Gaussian with half its deviation.
        let sigma = blur / 2
        // A small card under a wide blur needs enough pixels to keep its weight.
        let scale = max(smallSigma / max(sigma, 0.001), 32 / min(card.width, card.height))
        guard scale < density * 0.75,
              let shadow = small(path, sigma: sigma, drop: drop, alpha: alpha, covering: area, scale: scale)
        else {
            drawFullSize(around: path, blur: blur, drop: drop, alpha: alpha, in: context)
            return
        }

        let outside = exterior(of: path, in: area)
        forEachStrip(of: context) { strip in
            strip.addPath(outside)
            strip.clip(using: .evenOdd)
            strip.interpolationQuality = .low
            strip.draw(shadow.image, in: shadow.rect)
        }
    }

    private static func exterior(of path: CGPath, in area: CGRect) -> CGPath {
        let exterior = CGMutablePath()
        exterior.addRect(area)
        exterior.addPath(path)
        return exterior
    }

    private static func small(
        _ path: CGPath, sigma: CGFloat, drop: CGFloat, alpha: CGFloat, covering area: CGRect, scale: CGFloat
    ) -> (image: CGImage, rect: CGRect)? {
        // What lies past the edge still casts into view, and scaling up reads
        // a pixel beyond.
        let reach = sigma * 3 + 2 / scale
        let wanted = area.insetBy(dx: -reach, dy: -reach)
        let width = Int((wanted.width * scale).rounded(.up))
        let height = Int((wanted.height * scale).rounded(.up))
        let rect = CGRect(
            x: wanted.minX, y: wanted.minY, width: CGFloat(width) / scale, height: CGFloat(height) / scale
        )
        guard width > 0, height > 0, width * height < 16_000_000,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let caster = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        caster.scaleBy(x: scale, y: scale)
        caster.translateBy(x: -rect.minX, y: -rect.minY - drop)
        caster.setFillColor(CGColor(gray: 0, alpha: alpha))
        caster.addPath(path)
        caster.fillPath()
        guard let sharp = caster.makeImage() else { return nil }
        let input = CIImage(cgImage: sharp)
        guard let image = context.createCGImage(
            input.applyingGaussianBlur(sigma: Double(sigma * scale)),
            from: input.extent, format: .RGBA8, colorSpace: space
        ) else { return nil }
        return (image, rect)
    }

    /// Runs `body` over horizontal strips of a bitmap at once. Each gets a
    /// context of its own over the same pixels, so none waits for another.
    private static func forEachStrip(of context: CGContext, _ body: (CGContext) -> Void) {
        context.flush()
        let height = context.height, rowBytes = context.bytesPerRow
        let strips = min(max(height / 256, 1), ProcessInfo.processInfo.activeProcessorCount)
        guard strips > 1, let data = context.data, let space = context.colorSpace else {
            context.saveGState()
            body(context)
            context.restoreGState()
            return
        }
        let transform = context.ctm
        nonisolated(unsafe) let pixels = data
        nonisolated(unsafe) let body = body
        let width = context.width, bits = context.bitsPerComponent, info = context.bitmapInfo.rawValue
        DispatchQueue.concurrentPerform(iterations: strips) { index in
            // Rows count from the top, the y axis from the bottom.
            let first = height * index / strips, last = height * (index + 1) / strips
            guard let strip = CGContext(
                data: pixels + first * rowBytes, width: width, height: last - first,
                bitsPerComponent: bits, bytesPerRow: rowBytes, space: space, bitmapInfo: info
            ) else { return }
            strip.translateBy(x: 0, y: -CGFloat(height - last))
            strip.concatenate(transform)
            body(strip)
        }
    }

    /// Paints the shadow without laying any ink: the caster is parked just
    /// outside the clip and the shadow offset carries its spill back under the
    /// card, so no solid black ever reaches the bitmap. A clipped black caster
    /// left a dark antialiased fringe around rounded borders.
    static func drawFullSize(around path: CGPath, blur: CGFloat, drop: CGFloat, alpha: CGFloat, in context: CGContext) {
        let area = context.boundingBoxOfClipPath
        let shift = ceil(path.boundingBoxOfPath.maxX - area.minX) + 1
        var parked = CGAffineTransform(translationX: -shift, y: 0)
        guard let caster = path.copy(using: &parked) else { return }
        context.saveGState()
        context.addPath(exterior(of: path, in: area))
        context.clip(using: .evenOdd)
        context.setShadow(
            offset: context.shadowOffset(CGSize(width: shift, height: -drop)),
            blur: context.shadowBlur(blur),
            color: CGColor(gray: 0, alpha: alpha)
        )
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.addPath(caster)
        context.fillPath()
        context.restoreGState()
    }
}
