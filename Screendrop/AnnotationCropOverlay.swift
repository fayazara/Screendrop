//
//  AnnotationCropOverlay.swift
//  Screendrop
//
//  Crop mode's drawing: the dimmed outside, the box, its handles, the line an
//  edge is held to and, while dragging, a rule-of-thirds grid. It takes no
//  input; presses go to the session, which hit-tests the same geometry
//  (CropSession.swift).
//
//  The handles straddle the box's edge and carry a dark outline, so they read
//  on a white window as well as on a black one. Every layer is an animatable
//  shape over the same rects, so the box moves as one piece with the picture.
//

import SwiftUI

/// Shared coordinate-space name for the canvas's viewport points.
enum AnnotationCanvasCoordinateSpace {
    static let name = "AnnotationCanvasSpace"
}

/// The crop box over a picture, shared by the screenshot editor and Studio.
struct CropOverlay: View {
    let session: CropSession
    /// Where the whole picture is drawn, in view points.
    let imageFrame: CGRect
    /// The part of the view not covered by floating chrome. Edge handles sit
    /// in the middle of the part of their edge that is in it.
    let visibleRect: CGRect

    var body: some View {
        let cropFrame = session.viewRect(in: imageFrame)
        let isDragging = session.isDragging

        ZStack(alignment: .topLeading) {
            CropDimShape(imageFrame: imageFrame, cropFrame: cropFrame)
                .fill(Color.black.opacity(0.55), style: FillStyle(eoFill: true))

            CropGridShape(cropFrame: cropFrame)
                .stroke(Color.black.opacity(0.14), lineWidth: 1.25)
                .opacity(isDragging ? 1 : 0)
            CropGridShape(cropFrame: cropFrame)
                .stroke(Color.white.opacity(0.6), lineWidth: 0.75)
                .opacity(isDragging ? 1 : 0)

            CropBorderShape(cropFrame: cropFrame)
                .stroke(Color.black.opacity(0.4), lineWidth: 2)
            CropBorderShape(cropFrame: cropFrame)
                .stroke(Color.white, lineWidth: 1)

            CropSnapShape(
                cropFrame: cropFrame,
                holdsLeft: session.snappedX.map { $0 == session.rect.minX } ?? false,
                holdsRight: session.snappedX.map { $0 == session.rect.maxX } ?? false,
                holdsTop: session.snappedY.map { $0 == session.rect.minY } ?? false,
                holdsBottom: session.snappedY.map { $0 == session.rect.maxY } ?? false
            )
            .stroke(Palette.accent, lineWidth: 2)

            CropHandlesShape(cropFrame: cropFrame, visibleRect: visibleRect)
                .stroke(Color.black.opacity(0.34), style: CropHandlesShape.stroke(outline: 1))
                .shadow(color: .black.opacity(0.3), radius: 2, y: 0.5)
            CropHandlesShape(cropFrame: cropFrame, visibleRect: visibleRect)
                .stroke(Color.white, style: CropHandlesShape.stroke(outline: 0))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }
}

/// The image with the crop box cut out, in view points.
private struct CropDimShape: Shape {
    var imageFrame: CGRect
    var cropFrame: CGRect

    var animatableData: AnimatablePair<CGRect.AnimatableData, CGRect.AnimatableData> {
        get { AnimatablePair(imageFrame.animatableData, cropFrame.animatableData) }
        set {
            imageFrame.animatableData = newValue.first
            cropFrame.animatableData = newValue.second
        }
    }

    func path(in _: CGRect) -> Path {
        var path = Path()
        path.addRect(imageFrame)
        path.addRect(cropFrame)
        return path
    }
}

/// Rule-of-thirds lines across the crop box.
private struct CropGridShape: Shape {
    var cropFrame: CGRect

    var animatableData: CGRect.AnimatableData {
        get { cropFrame.animatableData }
        set { cropFrame.animatableData = newValue }
    }

    func path(in _: CGRect) -> Path {
        var path = Path()
        let rect = cropFrame
        for index in 1...2 {
            let x = rect.minX + rect.width * CGFloat(index) / 3
            path.move(to: CGPoint(x: x, y: rect.minY))
            path.addLine(to: CGPoint(x: x, y: rect.maxY))

            let y = rect.minY + rect.height * CGFloat(index) / 3
            path.move(to: CGPoint(x: rect.minX, y: y))
            path.addLine(to: CGPoint(x: rect.maxX, y: y))
        }
        return path
    }
}

/// The box's outline, on its edge.
private struct CropBorderShape: Shape {
    var cropFrame: CGRect

    var animatableData: CGRect.AnimatableData {
        get { cropFrame.animatableData }
        set { cropFrame.animatableData = newValue }
    }

    func path(in _: CGRect) -> Path {
        Path(cropFrame)
    }
}

/// The sides of the box that are held to a line in the picture.
private struct CropSnapShape: Shape {
    var cropFrame: CGRect
    let holdsLeft: Bool
    let holdsRight: Bool
    let holdsTop: Bool
    let holdsBottom: Bool

    var animatableData: CGRect.AnimatableData {
        get { cropFrame.animatableData }
        set { cropFrame.animatableData = newValue }
    }

    func path(in _: CGRect) -> Path {
        var path = Path()
        func line(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) {
            path.move(to: CGPoint(x: x1, y: y1))
            path.addLine(to: CGPoint(x: x2, y: y2))
        }
        let box = cropFrame
        if holdsLeft { line(box.minX, box.minY, box.minX, box.maxY) }
        if holdsRight { line(box.maxX, box.minY, box.maxX, box.maxY) }
        if holdsTop { line(box.minX, box.minY, box.maxX, box.minY) }
        if holdsBottom { line(box.minX, box.maxY, box.maxX, box.maxY) }
        return path
    }
}

/// Corner brackets and mid-edge bars along the box's edge, for stroking.
private struct CropHandlesShape: Shape {
    var cropFrame: CGRect
    let visibleRect: CGRect

    static let thickness: CGFloat = 4.5
    static let armLength: CGFloat = 19
    static let barLength: CGFloat = 24

    static func stroke(outline: CGFloat) -> StrokeStyle {
        StrokeStyle(lineWidth: thickness + 2 * outline, lineCap: .round, lineJoin: .round)
    }

    var animatableData: CGRect.AnimatableData {
        get { cropFrame.animatableData }
        set { cropFrame.animatableData = newValue }
    }

    func path(in _: CGRect) -> Path {
        let box = cropFrame.standardized
        guard box.width > 0, box.height > 0 else { return Path() }
        // Arms shrink on a small box so the brackets never meet.
        let arm = min(Self.armLength, box.width / 3, box.height / 3)

        var path = Path()
        for handle in CropHandle.allCases where handle.isCorner {
            let corner = CGPoint(
                x: handle.xDirection < 0 ? box.minX : box.maxX,
                y: handle.yDirection < 0 ? box.minY : box.maxY
            )
            path.move(to: CGPoint(x: corner.x - handle.xDirection * arm, y: corner.y))
            path.addLine(to: corner)
            path.addLine(to: CGPoint(x: corner.x, y: corner.y - handle.yDirection * arm))
        }

        // A bar needs room clear of both brackets on the visible stretch.
        let clearance = Self.barLength + 2 * (arm + 12)
        let half = Self.barLength / 2
        for handle in CropHandle.allCases where !handle.isCorner {
            if handle.yDirection != 0 {
                let y = handle.yDirection < 0 ? box.minY : box.maxY
                let lower = max(box.minX, visibleRect.minX)
                let upper = min(box.maxX, visibleRect.maxX)
                guard (visibleRect.minY...visibleRect.maxY).contains(y), upper - lower >= clearance else { continue }
                path.move(to: CGPoint(x: (lower + upper) / 2 - half, y: y))
                path.addLine(to: CGPoint(x: (lower + upper) / 2 + half, y: y))
            } else {
                let x = handle.xDirection < 0 ? box.minX : box.maxX
                let lower = max(box.minY, visibleRect.minY)
                let upper = min(box.maxY, visibleRect.maxY)
                guard (visibleRect.minX...visibleRect.maxX).contains(x), upper - lower >= clearance else { continue }
                path.move(to: CGPoint(x: x, y: (lower + upper) / 2 - half))
                path.addLine(to: CGPoint(x: x, y: (lower + upper) / 2 + half))
            }
        }
        return path
    }
}
