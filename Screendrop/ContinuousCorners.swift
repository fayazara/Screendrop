//
//  ContinuousCorners.swift
//  Screendrop
//
//  Apple's continuous ("squircle") corner, as one shape for every surface
//  that rounds the recording or the camera: the Studio preview clips with
//  SwiftUI's `.continuous` rounded rectangle, the export clips with this
//  path, and the Metal pass uses a fitted match (`roundedRectDistance` in
//  StudioMotionBlur.metal). Corners drawn three different ways disagree by
//  a pixel or two, which shows as a dark sliver on the curve.
//

import CoreGraphics
import SwiftUI

nonisolated enum ContinuousCorners {
    /// `rect` with continuous corners of `radius`, clamped as SwiftUI does.
    static func path(_ rect: CGRect, radius: CGFloat) -> CGPath {
        let radius = min(radius, min(rect.width, rect.height) / 2)
        guard radius > 0.5 else { return CGPath(rect: rect, transform: nil) }
        return Path(roundedRect: rect, cornerRadius: radius, style: .continuous).cgPath
    }
}
