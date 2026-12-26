//
//  AnnotationLiveScene.swift
//  Screendrop
//
//  The blurred scene while it is being edited. The parts that stay the same
//  (the background, the card and its shadow) are kept as bitmaps; each frame
//  adds the shapes and has the GPU place the card and blur the result with the
//  filters an export uses. So there is one look: what a drag shows is what
//  gets saved.
//

import AppKit
import CoreImage
import CoreVideo
import IOSurface
import Metal
import SwiftUI

/// Everything one frame of the scene depends on.
nonisolated struct AnnotationLiveSceneRequest: Equatable, @unchecked Sendable {
    let source: CGImage
    let pageSize: CGSize
    let extent: CGRect
    let shapes: [AnnoShape]
    let bindings: [ArrowBinding]
    let settings: AnnotationBackgroundSettings
    /// How many pixels the screenshot is wide on screen.
    let contentPixelWidth: CGFloat

    static func == (a: Self, b: Self) -> Bool {
        a.contentPixelWidth == b.contentPixelWidth && a.showsSame(as: b)
    }

    /// The same picture, whatever its size.
    func showsSame(as other: Self) -> Bool {
        source === other.source && settings == other.settings && pageSize == other.pageSize && extent == other.extent
            && bindings == other.bindings && shapes == other.shapes
    }
}

/// Keeps the scene on screen up to date. One frame renders at a time and the
/// next takes the newest state, so the picture follows a drag as fast as it
/// can be drawn and never falls behind it.
@MainActor
@Observable
final class AnnotationLiveScene {
    /// The last finished frame. It stays up, stretched to fit, until the next.
    private(set) var frame: IOSurface?
    private(set) var isShowing = false

    @ObservationIgnored private let renderer = AnnotationLiveSceneRenderer()
    @ObservationIgnored private var shown: AnnotationLiveSceneRequest?
    @ObservationIgnored private var wanted: AnnotationLiveSceneRequest?
    @ObservationIgnored private var loop: Task<Void, Never>?

    /// How long a zoom has to rest before its exact size is worth drawing.
    private static let zoomRest = Duration.milliseconds(100)

    /// Shows `request`, or nothing at all for nil.
    func update(_ request: AnnotationLiveSceneRequest?) {
        guard let request else {
            stop()
            return
        }
        wanted = request
        guard loop == nil, request != shown else { return }
        loop = Task { [weak self, renderer] in
            while !Task.isCancelled, let next = self?.next() {
                if self?.shown?.showsSame(as: next) == true {
                    try? await Task.sleep(for: Self.zoomRest)
                    guard !Task.isCancelled else { return }
                    if self?.wanted != next { continue }
                }
                let surface = await renderer.render(next)
                guard !Task.isCancelled, let self else { return }
                // A frame that failed is not tried again until something changes.
                self.shown = next
                // Without one, the sharp scene underneath shows instead of an old picture.
                self.frame = surface
                if self.isShowing != (surface != nil) { self.isShowing = surface != nil }
            }
        }
    }

    /// What to draw next, or nil once the screen is up to date.
    private func next() -> AnnotationLiveSceneRequest? {
        if wanted == shown {
            loop = nil
            return nil
        }
        return wanted
    }

    func stop() {
        loop?.cancel()
        loop = nil
        guard wanted != nil else { return }
        wanted = nil
        shown = nil
        frame = nil
        if isShowing { isShowing = false }
        Task { [renderer] in await renderer.releaseResources() }
    }
}

/// Draws frames of the scene into surfaces the window server can show.
actor AnnotationLiveSceneRenderer {
    /// A drawn part, for as long as what it was made from stays the same.
    private struct Part {
        let settings: AnnotationBackgroundSettings
        let bounds: CGRect
        /// Drawn by itself, for a camera to place.
        let isTilted: Bool
        let source: CGImage?
        let bitmap: CGContext
    }

    private let device = MTLCreateSystemDefaultDevice()
    private var context: (context: CIContext, space: CGColorSpace)?
    private var content: (source: CGImage, image: CGImage)?
    private var backdrop: (part: Part, texture: MTLTexture)?
    private var cardRect: CGRect?
    private var card: Part?
    /// The card (over the backdrop, when no camera moves it) with the shapes on it.
    private var foreground: (shapes: AnnoDocument.Snapshot, texture: MTLTexture)?
    /// Kept, so a drag only works out the shape it moves again.
    private let document = AnnoDocument()
    private var work: CGContext?
    private var spareTexture: MTLTexture?
    private var surfaces: [CVPixelBuffer] = []
    private var lastSurface: CVPixelBuffer?

    func releaseResources() {
        context = nil
        content = nil
        backdrop = nil
        card = nil
        foreground = nil
        work = nil
        spareTexture = nil
        document.restore(.init(shapes: [], bindings: []))
        surfaces = []
        lastSurface = nil
    }

    func render(_ request: AnnotationLiveSceneRequest) -> IOSurface? {
        for attempt in 0..<2 {
            do {
                return try autoreleasepool { try draw(request) }
            } catch {
                // After a GPU reset everything it held is gone; start over once.
                NSLog("Screendrop: live scene failed (attempt %d): %@", attempt + 1, error.localizedDescription)
                releaseResources()
            }
        }
        return nil
    }

    private func draw(_ request: AnnotationLiveSceneRequest) throws -> IOSurface {
        let space = AnnotationRenderer.exportColorSpace(for: request.source)
        let image = try displaySized(request.source, width: request.contentPixelWidth, space: space)
        guard request.pageSize.width > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let scale = CGFloat(image.width) / request.pageSize.width
        let hasImages = request.shapes.contains(where: { $0.isImage })
        let extent = hasImages ? request.extent.applying(CGAffineTransform(scaleX: scale, y: scale)) : nil
        let scene = AnnotationBackgroundRenderer.Scene(
            contentSize: CGSize(width: image.width, height: image.height), settings: request.settings, extent: extent
        )
        if hasImages { try scene.checkImageBudget() }
        if cardRect != scene.imageRect {
            cardRect = scene.imageRect
            card = nil
            backdrop = nil
        }
        let isTilted = scene.projection != nil

        // What none of the parts show doesn't make them out of date.
        var look = request.settings
        look.progressiveBlur = .init()
        look.watermark = .init()

        var backdropLook = look
        if scene.frost == 0 {
            // Only a frosted border puts anything of the card into the background.
            backdropLook.camera = .init()
            backdropLook.border = .init()
            backdropLook.cornerRadius = 0
        }
        backdropLook.shadow = 0
        backdropLook.shadowStyle = .soft
        let backdropImage: CIImage?
        if isTilted {
            if backdrop?.part.settings != backdropLook || backdrop?.part.bounds != scene.canvasRect {
                let bitmap = try scene.makeBackdrop(colorSpace: space)
                backdrop = (
                    Part(settings: backdropLook, bounds: scene.canvasRect, isTilted: true, source: nil, bitmap: bitmap),
                    try texture(of: bitmap, reusing: backdrop?.texture)
                )
            }
            backdropImage = backdrop.flatMap { Self.image(of: $0.texture, space: space) }
        } else {
            backdrop = nil
            backdropImage = nil
        }

        var cardLook = look
        // The camera only changes where the card goes, not the card.
        if isTilted {
            cardLook.camera = .init()
            cardLook.style = .none
        }
        if card?.settings != cardLook || card?.bounds != scene.foregroundBounds
            || card?.isTilted != isTilted || card?.source !== image {
            let bitmap: CGContext
            if isTilted {
                bitmap = try scene.makeForeground(image, colorSpace: space)
            } else {
                bitmap = try scene.makeBackdrop(colorSpace: space)
                scene.drawCard(image, in: bitmap)
            }
            bitmap.flush()
            card = Part(
                settings: cardLook, bounds: scene.foregroundBounds,
                isTilted: isTilted, source: image, bitmap: bitmap
            )
            foreground = nil
        }
        guard let card else { throw CocoaError(.featureUnsupported) }

        let shapes = AnnoDocument.Snapshot(shapes: request.shapes, bindings: request.bindings)
        if foreground?.shapes != shapes {
            let bitmap = try copy(of: card.bitmap, bounds: scene.foregroundBounds, space: space)
            document.restore(shapes)
            try AnnotationRenderer.drawAnnotations(
                document,
                in: scene.imageRect,
                pageSize: request.pageSize,
                context: bitmap,
                highlightClipPath: scene.clipPath
            )
            bitmap.flush()
            let texture = try texture(of: bitmap, reusing: spareTexture)
            spareTexture = texture
            foreground = (shapes, texture)
        }
        guard let foreground, var picture = Self.image(of: foreground.texture, space: space) else {
            throw CocoaError(.featureUnsupported)
        }

        if let projection = scene.projection {
            picture = try AnnotationMockupEffectsRenderer.projectedForeground(
                picture,
                sourceRect: scene.foregroundSourceRect,
                projection: projection,
                canvasSize: scene.canvasRect.size
            )
            if let backdropImage { picture = picture.composited(over: backdropImage) }
        }
        picture = picture.cropped(to: scene.canvasRect)
        // A card tilted out of the canvas leaves less than all of it.
        if picture.extent != scene.canvasRect {
            picture = picture.composited(over: CIImage(color: .clear).cropped(to: scene.canvasRect))
        }
        if scene.usesSceneBlur {
            picture = try AnnotationMockupEffectsRenderer.progressivelyBlurred(
                picture, settings: request.settings.progressiveBlur
            )
        }
        return try show(picture, size: scene.canvasRect.size, space: space)
    }

    // MARK: - Pixels

    /// The screenshot at the size it has on screen, which is all the scene
    /// needs: its layout and blur follow the size it is drawn at.
    private func displaySized(_ source: CGImage, width: CGFloat, space: CGColorSpace) throws -> CGImage {
        let scale = min(1, width / CGFloat(source.width))
        guard scale < 1 else {
            content = nil
            return source
        }
        let width = max(1, Int((CGFloat(source.width) * scale).rounded()))
        if let content, content.source === source, content.image.width == width { return content.image }
        let image = try AnnotationImageScaling.downscaled(source, scale: scale, colorSpace: space)
        content = (source, image)
        return image
    }

    /// A copy of a part to draw on, in the same coordinates.
    private func copy(of bitmap: CGContext, bounds: CGRect, space: CGColorSpace) throws -> CGContext {
        if work?.width != bitmap.width || work?.height != bitmap.height || work?.colorSpace != space {
            work = try AnnotationBackgroundRenderer.makeBitmap(bounds, colorSpace: space)
        }
        guard let work, let pixels = work.data, let source = bitmap.data,
              work.bytesPerRow == bitmap.bytesPerRow else { throw CocoaError(.featureUnsupported) }
        // The bounds can move without changing size.
        work.concatenate(work.ctm.inverted())
        work.translateBy(x: -bounds.minX, y: -bounds.minY)
        memcpy(pixels, source, bitmap.bytesPerRow * bitmap.height)
        return work
    }

    private func texture(of bitmap: CGContext, reusing old: MTLTexture?) throws -> MTLTexture {
        let width = bitmap.width, height = bitmap.height
        let texture: MTLTexture
        if let old, old.width == width, old.height == height {
            // Every frame is finished before the next begins, so nothing reads it any more.
            texture = old
        } else {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false
            )
            descriptor.usage = .shaderRead
            guard max(width, height) <= 16384, let new = device?.makeTexture(descriptor: descriptor) else {
                throw CocoaError(.featureUnsupported)
            }
            texture = new
        }
        guard let pixels = bitmap.data else { throw CocoaError(.featureUnsupported) }
        texture.replace(
            region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
            withBytes: pixels, bytesPerRow: bitmap.bytesPerRow
        )
        return texture
    }

    /// A texture's first row is its top one; Core Image takes it for the bottom.
    private static func image(of texture: MTLTexture, space: CGColorSpace) -> CIImage? {
        CIImage(mtlTexture: texture, options: [.colorSpace: space])?
            .transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: CGFloat(texture.height)))
    }

    private func show(_ picture: CIImage, size: CGSize, space: CGColorSpace) throws -> IOSurface {
        let surface = try nextSurface(width: Int(size.width), height: Int(size.height))
        let destination = CIRenderDestination(pixelBuffer: surface)
        destination.colorSpace = space
        destination.alphaMode = .premultiplied
        let task = try renderContext(for: space).startTask(
            toRender: picture, from: CGRect(origin: .zero, size: size), to: destination, at: .zero
        )
        _ = try task.waitUntilCompleted()
        guard let result = CVPixelBufferGetIOSurface(surface)?.takeUnretainedValue() else {
            throw CocoaError(.featureUnsupported)
        }
        if let description = space.copyPropertyList() {
            IOSurfaceSetValue(result, kIOSurfaceColorSpace, description)
        }
        lastSurface = surface
        return unsafeBitCast(result, to: IOSurface.self)
    }

    /// One that isn't on screen. Three are enough: one shown, one about to
    /// be, and one to draw in.
    private func nextSurface(width: Int, height: Int) throws -> CVPixelBuffer {
        surfaces.removeAll { CVPixelBufferGetWidth($0) != width || CVPixelBufferGetHeight($0) != height }
        if let free = surfaces.first(where: { buffer in
            buffer !== lastSurface
                && CVPixelBufferGetIOSurface(buffer).map { !IOSurfaceIsInUse($0.takeUnretainedValue()) } == true
        }) { return free }
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, [
            kCVPixelBufferIOSurfacePropertiesKey: [:],
            kCVPixelBufferMetalCompatibilityKey: true
        ] as CFDictionary, &buffer)
        guard let buffer else { throw CocoaError(.featureUnsupported) }
        if surfaces.count >= 3 { surfaces.removeFirst() }
        surfaces.append(buffer)
        return buffer
    }

    /// Blurs in the picture's own color space, as an export does.
    private func renderContext(for space: CGColorSpace) throws -> CIContext {
        if let context, context.space == space { return context.context }
        guard let queue = device?.makeCommandQueue() else { throw CocoaError(.featureUnsupported) }
        let new = CIContext(mtlCommandQueue: queue, options: [
            .cacheIntermediates: false,
            .workingColorSpace: space,
            .outputColorSpace: space
        ])
        context = (new, space)
        return new
    }
}

/// Puts the scene's newest frame on screen. Reading the frame here keeps the
/// rest of the canvas from updating with every one.
struct AnnotationLiveSceneView: View {
    let scene: AnnotationLiveScene

    var body: some View {
        SurfaceView(surface: scene.frame)
    }

    private struct SurfaceView: NSViewRepresentable {
        let surface: IOSurface?

        func makeNSView(context: Context) -> SurfaceHostView { SurfaceHostView() }
        func updateNSView(_ view: SurfaceHostView, context: Context) { view.surface = surface }
    }

    final class SurfaceHostView: NSView {
        var surface: IOSurface? {
            didSet { if surface !== oldValue { needsDisplay = true } }
        }

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            layerContentsRedrawPolicy = .onSetNeedsDisplay
        }

        required init?(coder: NSCoder) { nil }

        override var wantsUpdateLayer: Bool { true }

        override func updateLayer() {
            layer?.contentsGravity = .resize
            layer?.contents = surface
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
