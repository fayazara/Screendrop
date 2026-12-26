//
//  MemoryPressureMonitor.swift
//  Screendrop
//
//  Gives back what can be made again when the Mac runs short of memory,
//  before the system starts swapping or closing apps.
//

import Dispatch
import Foundation

final class MemoryPressureMonitor {
    static let shared = MemoryPressureMonitor()

    private var source: DispatchSourceMemoryPressure?

    private init() {}

    func start() {
        guard source == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { Self.releaseCaches() } }
        source.resume()
        self.source = source
    }

    /// Only caches: everything here is decoded or rendered again when needed.
    static func releaseCaches() {
        AnnotationBackgroundRenderer.releaseMemory()
        AnnotationWallpaperPreviewCache.releaseMemory()
        AnnotationMockupEffectsRenderer.clearCaches()
        AnnoShapeDrawing.clearCaches()
        SocialPreviewNeighbour.releaseMemory()
        Task { await CaptureLibraryThumbnails.shared.removeAll() }
    }
}
