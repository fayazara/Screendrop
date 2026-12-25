#!/bin/zsh
# Compiles the annotation engine, canvas and compositor with their check and runs it. Run from the repo root.
set -e
out="${TMPDIR:-/tmp}/screendrop-annotation-check"
mkdir -p "$out"
xcrun swiftc -parse-as-library -O -wmo -num-threads 8 -default-isolation MainActor -module-cache-path "$out/modules" \
  Screendrop/Engine/*.swift \
  Screendrop/{AnnoRedactionPreviewCache,BoundedCGImageCache,RedactionStrength,AnnotationRenderer,AnnotationTool,AnnotationSwatch,AnnotationMetrics,AnnotationPointer,RecordingPointerShapes,AnnotationBackgroundRenderer,AnnotationBackground,AnnotationMockupEffectsRenderer,ImageResolutionMetadata,ScreendropPreferences,AnnotationBackgroundLayout,AnnotationShadowStyle,PointerCaptureFile,RecordingPointerArtworkCapture,LiquidGlassCursor,AnnotationCameraGeometry,AnnotationScreenshotFrameGeometry,AnnotationWallpaperPreviewCache,PerCornerRadii,AnnotationProgressiveBlurGeometry,RecordingAreaAspect,SoftShadow,ShadowSpace,FileReplacement,AnnotationLiveScene,AnnotationProgressiveBlurPreview,ScreenshotFileNaming,CaptureSource,AnnotationCanvasViewport,AnnotationDocument,AnnotationPresetStore}.swift \
  scripts/check-annotation-engine.swift scripts/check-annotation-interaction.swift -o "$out/check"
"$out/check"
