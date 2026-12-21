//
//  StudioCameraBeautyCheck.swift
//  Screendrop
//
//  Debug-only headless look at the camera touch-up. Launch the binary with
//  `-beautyCheck <camera movie or image> -beautyCheckOutput <folder>
//  [-beautyCheckTime <seconds>]` and it writes that frame as PNGs - as
//  recorded, and with Smooth at 25%, 50%, 75% and 100% - to compare by eye,
//  then prints what a frame costs the export at 50%.
//

#if DEBUG
import AVFoundation
import CoreImage
import Foundation

enum StudioCameraBeautyCheck {
    static func runIfRequested() -> Bool {
        let defaults = UserDefaults.standard
        guard let path = defaults.string(forKey: "beautyCheck"),
              let output = defaults.string(forKey: "beautyCheckOutput") else { return false }
        Task {
            let ok = await run(
                source: URL(fileURLWithPath: path),
                output: URL(fileURLWithPath: output, isDirectory: true),
                time: defaults.double(forKey: "beautyCheckTime")
            )
            exit(ok ? 0 : 1)
        }
        return true
    }

    private static func run(source: URL, output: URL, time: TimeInterval) async -> Bool {
        guard let image = await frame(of: source, time: time) else {
            FileHandle.standardError.write(Data("beautyCheck: could not read a frame\n".utf8))
            return false
        }
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let context = CIContext(options: [.cacheIntermediates: false])
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return false }
        for percent in [0, 25, 50, 75, 100] {
            // A renderer each, so no take steadies its face on another's.
            let renderer = StudioCameraBeautyRenderer()
            let beauty = StudioCameraBeauty(faceLight: 0, skinSmoothing: CGFloat(percent) / 100)
            let result = renderer.apply(beauty, to: image, time: time)
            let url = output.appendingPathComponent("smooth-\(percent).png")
            do {
                try context.writePNGRepresentation(of: result, to: url, format: .RGBA8, colorSpace: colorSpace)
            } catch {
                FileHandle.standardError.write(Data("beautyCheck: \(error.localizedDescription)\n".utf8))
                return false
            }
            print("beautyCheck smooth=\(percent)% \(url.path)")
        }
        if let milliseconds = frameCost(of: image, context: context) {
            print("beautyCheck frame=\(Int(image.extent.width))x\(Int(image.extent.height))"
                + " ms=\(String(format: "%.1f", milliseconds))")
        }
        return true
    }

    /// The milliseconds a frame takes through the export's filter, over a
    /// run of frames once it has warmed up.
    private static func frameCost(of image: CIImage, context: CIContext) -> Double? {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(
            kCFAllocatorDefault, Int(image.extent.width), Int(image.extent.height), kCVPixelFormatType_32BGRA,
            [
                kCVPixelBufferMetalCompatibilityKey as String: true,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()
            ] as CFDictionary,
            &buffer
        )
        guard let buffer,
              let filter = StudioCameraBeautyFrameFilter(beauty: StudioCameraBeauty(faceLight: 0, skinSmoothing: 0.5))
        else { return nil }
        context.render(image, to: buffer)
        let frames = 60
        var started = CFAbsoluteTimeGetCurrent()
        for frame in 0..<frames + 5 {
            if frame == 5 { started = CFAbsoluteTimeGetCurrent() }
            _ = filter.apply(to: buffer, time: Double(frame) / 30)
        }
        return (CFAbsoluteTimeGetCurrent() - started) * 1000 / Double(frames)
    }

    private static func frame(of url: URL, time: TimeInterval) async -> CIImage? {
        if let image = CIImage(contentsOf: url) { return image }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let moment = CMTime(seconds: time.isFinite ? max(time, 0) : 0, preferredTimescale: 600)
        guard let frame = try? await generator.image(at: moment).image else { return nil }
        return CIImage(cgImage: frame)
    }
}
#endif
