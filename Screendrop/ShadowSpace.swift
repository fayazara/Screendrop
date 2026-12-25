//
//  ShadowSpace.swift
//  Screendrop
//
//  Core Graphics measures a shadow's offset and blur in the context's base
//  space, whatever has been done to its coordinates since. That is what the
//  current transform maps to - not `convertToDeviceSpace`, which turns a
//  bitmap upside down (an export's shadows fell upward) and counts a Retina
//  canvas's pixels (the preview's came out twice the size).
//

import CoreGraphics

nonisolated extension CGContext {
    /// A vector in the current coordinates, as `setShadow` measures offsets.
    func shadowOffset(_ vector: CGSize) -> CGSize {
        let transform = ctm
        return CGSize(
            width: vector.width * transform.a + vector.height * transform.c,
            height: vector.width * transform.b + vector.height * transform.d
        )
    }

    /// A length in the current coordinates, as `setShadow` measures blur.
    func shadowBlur(_ length: CGFloat) -> CGFloat {
        let vector = shadowOffset(CGSize(width: length, height: 0))
        return hypot(vector.width, vector.height)
    }
}
