//
//  StudioCrop.swift
//  Screendrop
//
//  Cropping in Studio: the screenshot editor's crop box and interaction
//  (CropSession, CropOverlay) over the uncropped video, and the picture's
//  move into and out of it.
//

import AVFoundation
import SwiftUI

extension RecordingStudioModel {
    var isCroppingVideo: Bool { videoCrop != nil }

    func beginVideoCrop() {
        guard !isCroppingVideo, videoSize.width > 0, videoSize.height > 0 else { return }
        pause()
        videoCrop = CropSession(size: videoSize, selection: CGRect(
            x: videoCropRect.minX * videoSize.width, y: videoCropRect.minY * videoSize.height,
            width: videoCropRect.width * videoSize.width, height: videoCropRect.height * videoSize.height
        ))
    }

    func cancelVideoCrop() { videoCrop = nil }

    func applyVideoCrop() {
        guard let session = videoCrop else { return }
        videoCrop = nil
        let rect = session.rect
        setVideoCrop(CGRect(
            x: rect.minX / videoSize.width, y: rect.minY / videoSize.height,
            width: rect.width / videoSize.width, height: rect.height / videoSize.height
        ), actionName: "Crop Video")
    }

    /// Where the whole, uncropped video lies on a canvas of `size`, however
    /// much of it shows: while cropping, or as the edit frames it now. Nil
    /// when the screen isn't on the canvas.
    func pictureRect(onCanvas size: CGSize, cropping: Bool) -> CGRect? {
        guard size.width > 0, size.height > 0 else { return nil }
        if cropping { return RecordingStudioLayout.cropping(self, canvasSize: size).cardRect }
        let time = displayTime
        let resolver = RecordingCameraLayoutResolver(
            base: .studioCanvas(for: self, size: size), style: style, showsCamera: showsCameraLayer,
            cameraAspect: cameraVideoAspect
        )
        let frame = motionTimeline.layoutFrame(at: time, canvasSize: size)
            ?? resolver.frame(for: cameraLayoutTimeline.state(at: time), zoomProgress: zoomProgress(at: time))
        let layout = resolver.base.applying(frame)
        guard layout.screenOpacity > 0.5 else { return nil }
        return layout.frameRect(for: composedViewportFrame(at: time))
    }
}

extension RecordingStudioLayout {
    /// The canvas while cropping: the bare, whole video.
    static func cropping(_ model: RecordingStudioModel, canvasSize: CGSize) -> RecordingStudioLayout {
        make(
            canvasSize: canvasSize,
            style: model.style,
            usesUniformPadding: model.exportAspect == .original,
            contentAspect: model.sourceVideoAspect,
            contentMode: .fit,
            contentCropRect: CropGeometry.unit
        )
    }
}

/// Entering and leaving crop mode changes the canvas's size and everything on
/// it at once, which can't be animated piece by piece. The new canvas is
/// instead first shown scaled and moved so the video is exactly where it was,
/// then moves to its place as one.
struct StudioCropMove: ViewModifier {
    let model: RecordingStudioModel
    /// Where the canvas goes on the stage, while cropping or not.
    let canvasFrame: (_ cropping: Bool) -> CGRect

    private struct Displacement: Equatable {
        var scale: CGFloat = 1
        var offset = CGSize.zero
    }

    @State private var displacement = Displacement()
    @State private var moveID = 0

    func body(content: Content) -> some View {
        content
            // The window's own animations, such as its panel leaving, must
            // not take hold of a picture that is placed to stay still.
            .transaction(value: moveID) { $0.animation = nil }
            .transaction(value: model.isCroppingVideo) { $0.animation = nil }
            .scaleEffect(displacement.scale, anchor: .topLeading)
            .offset(displacement.offset)
            .onChange(of: model.isCroppingVideo) { _, cropping in
                displacement = displacement(entering: cropping)
                moveID += 1
            }
            // A second pass, so the move starts from what the first one set.
            .onChange(of: moveID) { _, _ in
                Task { withAnimation(.canvasMoveIfAllowed) { displacement = Displacement() } }
            }
    }

    private func displacement(entering cropping: Bool) -> Displacement {
        let old = canvasFrame(!cropping), new = canvasFrame(cropping)
        // After applying a crop, the old picture is still the whole video in
        // the crop layout: neither depends on the crop that was just made.
        guard let from = model.pictureRect(onCanvas: old.size, cropping: !cropping)?.offsetBy(dx: old.minX, dy: old.minY),
              let to = model.pictureRect(onCanvas: new.size, cropping: cropping),
              from.width > 0, to.width > 0 else { return Displacement() }
        let scale = from.width / to.width
        return Displacement(scale: scale, offset: CGSize(
            width: from.minX - to.minX * scale - new.minX,
            height: from.minY - to.minY * scale - new.minY
        ))
    }
}

/// Studio's crop box. One drag covers the canvas and a little around it, and
/// the session hit-tests the press, so a corner, an edge, the inside and the
/// outside each do what they do in the screenshot editor.
struct VideoCropOverlay: View {
    static let coordinateSpaceName = "VideoCropSpace"
    /// Room around the canvas for handles on its very edge.
    private static let margin: CGFloat = 14

    let model: RecordingStudioModel
    let session: CropSession
    let canvasSize: CGSize
    /// The uncropped screen-video card inside the surrounding canvas.
    let videoFrame: CGRect
    @State private var keyMonitor: Any?
    @GestureState private var isPressed = false

    var body: some View {
        CropOverlay(
            session: session,
            imageFrame: videoFrame,
            visibleRect: CGRect(origin: .zero, size: canvasSize)
        )
        .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
        .padding(Self.margin)
        .contentShape(Rectangle())
        .gesture(dragGesture)
        .onContinuousHover(coordinateSpace: .named(Self.coordinateSpaceName)) { phase in
            switch phase {
            case .active(let location): session.cursor(at: location, in: videoFrame).set()
            case .ended: NSCursor.arrow.set()
            }
        }
        .padding(-Self.margin)
        .background { VideoCropEdgeLoader(model: model, session: session) }
        .onWindowChange(installKeyMonitor)
        // A drag the system cancels never ends; letting go is what does.
        .onChange(of: isPressed) { _, pressed in
            if !pressed { session.endDrag() }
        }
        .onDisappear {
            session.endDrag()
            removeKeyMonitor()
        }
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.coordinateSpaceName))
            .updating($isPressed) { _, pressed, _ in pressed = true }
            .onChanged { value in
                if !session.isDragging { session.beginDrag(at: value.startLocation, in: videoFrame) }
                session.updateDrag(to: value.location, in: videoFrame)
                session.cursor(at: value.location, in: videoFrame).set()
            }
            .onEnded { value in
                session.endDrag()
                session.cursor(at: value.location, in: videoFrame).set()
            }
    }

    /// Arrow keys nudge the selection, ahead of the timeline's frame step.
    /// Pressing or letting go of a modifier acts on a drag held still.
    private func installKeyMonitor(in window: NSWindow?) {
        removeKeyMonitor()
        guard let window else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [model, session, weak window] event in
            guard model.videoCrop === session, let window, event.window === window else { return event }
            if event.type == .flagsChanged {
                if session.isDragging { session.updateDrag(modifiers: event.modifierFlags) }
                return event
            }
            guard !(window.firstResponder is NSTextView),
                  let delta = AnnotationKeyCommandHandlerView.arrowNudge(event) else { return event }
            session.nudge(by: delta)
            return nil
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }
}

/// Reads the lines to snap to off the frame on show. A view of its own,
/// since it follows the playhead.
private struct VideoCropEdgeLoader: View {
    let model: RecordingStudioModel
    let session: CropSession

    var body: some View {
        Color.clear.task(id: model.currentTime) {
            // The first frame right away; after that, once scrubbing rests.
            if session.edges != nil {
                session.edges = nil
                try? await Task.sleep(for: .milliseconds(200))
            }
            guard !Task.isCancelled else { return }
            let edges = await Self.edges(of: model.screenURL, at: model.sourceTime(atEditorTime: model.currentTime))
            if !Task.isCancelled { session.edges = edges }
        }
    }

    @concurrent
    private static func edges(of url: URL, at seconds: TimeInterval) async -> CropEdgeMap? {
        guard seconds.isFinite else { return nil }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        let near = CMTime(seconds: 0.1, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = near
        generator.requestedTimeToleranceAfter = near
        guard let image = try? await generator.image(at: CMTime(seconds: max(0, seconds), preferredTimescale: 600)).image
        else { return nil }
        return CropEdgeMap(image: image)
    }
}
