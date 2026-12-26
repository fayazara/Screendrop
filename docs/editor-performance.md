# Editor resource lifetime and performance

Closing an editor explicitly releases its working image data, rather than relying on SwiftUI to destroy the scene immediately. These are source-level retention and repeated-work fixes; they are not a claim that every allocation reported by Instruments is a leak or that the app has a measured idle-memory target.

## Image budgets

| Cache | Decoded-pixel budget | Lifetime |
| --- | --- | --- |
| Wallpaper thumbnails/previews | 32 MiB, at most 48 images | Shared by visible wallpaper views; last consumer releases all entries. |
| Wallpapers used by the renderer | 64 MiB, at most 4 images | Shared by active screenshot/recording editors and in-progress loads. |
| Processed blur/pixelation previews | 32 MiB, at most 32 crops per canvas | Released when the canvas is dismantled or the source changes. |

`BoundedCGImageCache` enforces both byte and count limits with LRU eviction. Images larger than the budget can still render at the existing resolution, but are not cached. A generation token prevents an old decode from refilling a cache after its last consumer closes. Wallpaper preview decoding runs serially, with duplicate requests coalesced; obsolete queued decodes are skipped. The budgets apply to cache-owned pixels, not the entire app's memory: visible images, current decoding, AVFoundation, and Core Image have their own allocations.

Redaction preview keys include the sampled bounds, density, and blur/pixelation kind. Source-image identity and display geometry invalidate the cache. Selecting a shape or repainting unrelated UI reuses the exact processed image. Export still samples the composed context and processes every redaction, preserving overlapping-redaction behavior.

When the system reports memory pressure, `MemoryPressureMonitor` empties the wallpaper and Library thumbnail caches and Core Image's own. Everything in them can be made again; images on screen and work under way are kept.

## Drawing the screenshot canvas

- **Shapes.** `AnnoCanvasNSView` draws in panes. When the same shapes change twice in a row and what stays put is costly to draw, the changing ones get a pane of their own and a drag step redraws only that. On a 5K screenshot with 30 pen strokes and a large blur, a step went from about 6 ms to 0.3 ms (M4 Pro, 1400 pt wide at 2x). A drawing is painted after `draw(_:)` returns, so timing `draw(_:)` says nothing about its cost.
- **Blurred scene.** `AnnotationLiveScene` renders the scene with the exporter's own parts and filters and shows it as an `IOSurface`. It keeps the backdrop, the card and the shapes, and redoes only what changed. At 2600 px wide a frame takes about 10 ms while dragging a shape, 4 ms for the blur and camera sliders and 35 ms for padding.
- **Shadow.** `SoftShadow` blurs a small copy and scales it up. Composing a 5K screenshot went from 830-2000 ms to about 22 ms, within 4 of 255 levels of the full-size blur.

## Cancellation and close behavior

- Screenshot editor closure cancels its tracked Smart Redact task and Vision request. Results from a replaced or closed document are ignored, and the task does not hold the editor alive while awaiting recognition.
- Recording Studio saves its loaded draft before clearing state. It cancels background tasks and active sharing, removes playback observers and player items, clears timeline thumbnails, assets, undo history, and derived timelines, and releases the window's model reference.
- Loading media and restoring saved audio check cancellation/teardown after suspension points, so late work cannot recreate a closed player's resources.
- Thumbnail task cancellation reaches `AVAssetImageGenerator`; released stores ignore late completions. Core Image caches are cleared after screenshot rendering and canvas teardown.

## Standalone checks

These checks use synthetic data and do not launch Screendrop. Run from the repository root with Xcode selected:

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swiftc \
  -O -swift-version 6 -strict-concurrency=complete -default-isolation MainActor \
  -module-cache-path /tmp/screendrop-metal-module-cache -parse-as-library \
  Screendrop/BoundedCGImageCache.swift Screendrop/AnnoRedactionPreviewCache.swift \
  Screendrop/StudioScreenLayerCache.swift scripts/check-editor-resources.swift \
  -o /tmp/screendrop-editor-resources-check
/tmp/screendrop-editor-resources-check
```

This checks budgets, eviction, overlapping consumers, last-close release, stale decode rejection, redaction invalidation, and exact screen-layer copying with moving overlays and different row strides.

First run the [export harness](export-performance.md#standalone-check) with `--encode-only` to create the synthetic thumbnail movie. Then, with access to the Mac's Vision/media services:

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swiftc \
  -O -swift-version 6 -strict-concurrency=complete -default-isolation MainActor \
  -module-cache-path /tmp/screendrop-metal-module-cache -parse-as-library \
  Screendrop/SmartRedactionRecognizer.swift Screendrop/RecordingTimelineThumbnails.swift \
  scripts/check-editor-cancellation.swift -o /tmp/screendrop-editor-cancellation-check
/tmp/screendrop-editor-cancellation-check
```

This checks that normal OCR still recognizes an email, cancellation returns no regions, and thumbnails disappear on release without returning after late completions. Full app validation still needs repeated editor open/close cycles and representative exports under Instruments, including closing during OCR or media loading and keeping two editors open together.

## Annotation engine and recording writer checks

`scripts/check-annotation-engine.sh` (run from the repo root) builds the real engine and renderer, and checks that an export equals the canvas, that redactions sample the right pixels when the image is offset or scaled, that an edit makes one undo step, that a failed save keeps the file it was replacing, that the quick shadow matches the full one, that the live blurred scene matches an export through hundreds of changes, and that the canvas repaints everything random edits touch.

`Screendrop Dev -editorLifetimeCheck <image> [-editorLifetimeCheckProject <copy of a .screendroprec>]` (Debug) opens and closes both editors' canvases out of sight and fails if a model or view outlives its window.

`scripts/check-recording-writer.swift` drives `RecordingMovieWriter` with made-up frames and checks its timing: steady motion, a still screen, changes and pauses on a still screen, and stopping while paused. The compile command is at the top of the file.
