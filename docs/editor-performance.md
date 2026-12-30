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

## Tests

`scripts/test.sh` runs these with the rest of the suite; name a suite to run it alone.

- `EditorResourceTests`: budgets, eviction, overlapping consumers, last-close release, stale decode rejection, redaction invalidation, and exact screen-layer copying with moving overlays and different row strides.
- `EditorCancellationTests`: normal OCR still recognizes an email, cancellation returns no regions, and thumbnails disappear on release without returning after late completions.
- `AnnotationEngineTests`: an export equals the canvas, redactions sample the right pixels when the image is offset or scaled, an edit makes one undo step, the quick shadow matches the full one, the live blurred scene matches an export through hundreds of changes, and the canvas repaints everything random edits touch. `EditFileTransactionTests`: a failed save keeps the file it was replacing.
- `MovieWriterTests`: `RecordingMovieWriter`'s timing with made-up frames: steady motion, a still screen, changes and pauses on a still screen, and stopping while paused.

Full app validation still needs repeated editor open/close cycles and representative exports under Instruments, including closing during OCR or media loading and keeping two editors open together.

`Screendrop Dev -editorLifetimeCheck <image> [-editorLifetimeCheckProject <copy of a .screendroprec>]` (Debug) opens and closes both editors' canvases out of sight and fails if a model or view outlives its window.
