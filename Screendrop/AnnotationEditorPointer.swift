//
//  AnnotationEditorPointer.swift
//  Screendrop
//
//  The Pointer section's controls. The pointer is an ordinary shape once it
//  is shown, so moving, resizing, undo and export come from the engine; this
//  adds it where the capture recorded it and keeps its tip in place when the
//  inspector changes its look or size.
//

import Foundation

extension AnnotationEditorModel {
    /// The pointer, when it is shown. There is only ever one.
    var pointerShape: AnnoShape? {
        _ = revision
        return engine.shapes.last { $0.isPointer }
    }

    var isPointerShown: Bool { pointerShape != nil }

    /// Where the capture recorded the pointer, when it belongs to this image.
    /// A crop or a different file leaves it out.
    private var recordedPointer: CapturedPointer? {
        guard let sourceURL,
              let pointer = ScreenshotHistoryStore.shared.capturedPointer(for: sourceURL),
              pointer.imageWidth == Int(imageSize.width),
              pointer.imageHeight == Int(imageSize.height) else { return nil }
        return pointer
    }

    /// Page pixels per pointer point at 1×: the capture's display scale, or
    /// a Retina display's when nothing was recorded.
    var pointerBaseScale: Double {
        ScreenshotHistoryStore.shared.capturedPointer(for: sourceURL ?? URL(fileURLWithPath: "/"))?.scale ?? 2
    }

    /// Shows the pointer where the capture left it (the hand if it was over a
    /// link), or in the middle of an image with nothing recorded, selected so
    /// it can be dragged and resized straight away. Hiding removes it.
    func setPointerShown(_ shown: Bool) {
        if shown {
            guard pointerShape == nil, imageSize.width > 0, imageSize.height > 0 else { return }
            AnnoPointerArtwork.prepare()
            let recorded = recordedPointer
            var props = PointerProps()
            props.style = recorded?.kind == .hand ? .hand : .macOS
            props.scale = recorded?.scale ?? pointerBaseScale
            let tip = recorded.map { Vec($0.x, $0.y) }
                ?? Vec(Double(imageSize.width) / 2, Double(imageSize.height) / 2)
            let hotSpot = props.hotSpot
            let shape = AnnoShape(x: tip.x - hotSpot.x, y: tip.y - hotSpot.y, kind: .pointer(props))

            engine.markUndo()
            engine.document.add(shape)
            selectedTool = .select
            engine.tool = .select
            engine.selectedIds = [shape.id]
            engine.notifyChanged()
        } else {
            let ids = Set(engine.shapes.filter(\.isPointer).map(\.id))
            guard !ids.isEmpty else { return }
            engine.markUndo()
            engine.document.delete(ids)
            engine.selectedIds.subtract(ids)
            engine.notifyChanged()
        }
    }

    var pointerStyle: AnnoPointerStyle {
        pointerShape?.pointerProps?.style ?? .macOS
    }

    func setPointerStyle(_ style: AnnoPointerStyle) {
        updatePointer { $0.style = style }
    }

    /// The pointer's size as a multiple of how big it was on screen.
    var pointerMagnification: Double {
        guard let props = pointerShape?.pointerProps else { return 1 }
        return props.scale / max(0.01, pointerBaseScale)
    }

    func setPointerMagnification(_ magnification: Double) {
        let range = PointerProps.scaleRange
        let scale = min(range.upperBound, max(range.lowerBound, magnification * pointerBaseScale))
        updatePointer { $0.scale = scale }
    }

    /// Changes the pointer's props as one undo step, moving it so its tip
    /// stays where it points.
    private func updatePointer(_ change: (inout PointerProps) -> Void) {
        guard let shape = pointerShape, var props = shape.pointerProps else { return }
        let tip = shape.pageTransform.applyToPoint(props.hotSpot)
        change(&props)
        guard props != shape.pointerProps else { return }
        let turnedHotSpot = Mat.compose(x: 0, y: 0, rotation: shape.rotation).applyToPoint(props.hotSpot)

        engine.markUndo()
        engine.document.update(shape.id) { shape in
            shape.x = tip.x - turnedHotSpot.x
            shape.y = tip.y - turnedHotSpot.y
            shape.kind = .pointer(props)
        }
        engine.notifyChanged()
    }
}
