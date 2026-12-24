#!/bin/zsh
# Compiles the annotation engine with its check and runs it. Run from the repo root.
set -e
out="${TMPDIR:-/tmp}/screendrop-annotation-check"
mkdir -p "$out"
engine=(Screendrop/Engine/*.swift)
engine=(${engine:#*(AnnoCanvasLayerView|AnnoTextEditorOverlay).swift})
xcrun swiftc -parse-as-library -Onone -default-isolation MainActor -module-cache-path "$out/modules" \
  $engine \
  Screendrop/{AnnoRedactionPreviewCache,BoundedCGImageCache,RedactionStrength,AnnotationRenderer,AnnotationTool,AnnotationSwatch,AnnotationMetrics,AnnotationPointer,RecordingPointerShapes,AnnotationBackgroundRenderer,AnnotationBackground,AnnotationMockupEffectsRenderer,ImageResolutionMetadata,ScreendropPreferences,AnnotationBackgroundLayout,AnnotationShadowStyle,PointerCaptureFile,RecordingPointerArtworkCapture,LiquidGlassCursor,AnnotationCameraGeometry,AnnotationScreenshotFrameGeometry,AnnotationWallpaperPreviewCache,PerCornerRadii,AnnotationProgressiveBlurGeometry,RecordingAreaAspect,ScreenshotFileNaming,CaptureSource}.swift \
  scripts/check-annotation-engine.swift -o "$out/check"
"$out/check"
