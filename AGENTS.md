# AGENTS.md

## Project overview

Screendrop is a native macOS screenshot and screen recording tool. Its Library window opens on normal launch; login launches remain in the menu bar (`LSUIElement = YES`). `AppActivationPolicy` uses `.regular` while Library, Settings, or editor windows are open, and returns to `.accessory` when they close. The opt-in `ScreendropPreferences.hideDockIcon` setting keeps it `.accessory` throughout. Built with SwiftUI + AppKit and no test target.

**Deployment target:** macOS 26.0.
**Bundle ID:** `com.fayazahmed.Screendrop`

## Build

Use `xcodebuild` from the command line. The project requires the Xcode 26.4 beta toolchain:

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild build \
  -project Screendrop.xcodeproj \
  -scheme Screendrop \
  -configuration Debug \
  -destination "platform=macOS" \
  2>&1 | grep -E "(BUILD SUCCEEDED|BUILD FAILED|error:)" | head -20
```

There are two shared schemes, both building the same target:

- `Screendrop` - `Debug` configuration, produces `Screendrop.app` (`com.fayazahmed.Screendrop`).
- `Screendrop Dev` - `Debug Dev` configuration, produces `Screendrop Dev.app` (`com.fayazahmed.Screendrop.dev`) in `Build/Products/Debug Dev`. It runs alongside an installed release build and keeps its own permissions, so use it for running and testing the app.

`-configuration` overrides the scheme's own, so build the Dev scheme with `-configuration "Debug Dev"` (or leave the flag off). With `-configuration Debug` it quietly builds `Screendrop.app` instead and leaves `Screendrop Dev.app` stale.

No test target exists. Build success is the only automated verification.

When Xcode has the project open on the default DerivedData, `xcodebuild` can report `BUILD SUCCEEDED` without compiling your changes. Pass `-derivedDataPath` with a scratch folder to get a real build, and use a separate folder per parallel worktree.

Standalone checks and benchmarks live in `scripts/` (run them from the repo root); `docs/export-performance.md` and `docs/editor-performance.md` explain them.

## Swift concurrency settings

The project uses **strict concurrency** settings that are easy to violate:

- `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` - every type is implicitly `@MainActor` unless explicitly opted out.
- `SWIFT_APPROACHABLE_CONCURRENCY = YES` - a plain `nonisolated async` function runs on its **caller's** actor, so called from a model it blocks the main thread. Mark one that reads files, decodes or waits on a process `@concurrent` (or do the work in `Task.detached`).
- `SWIFT_UPCOMING_FEATURE_MEMBER_IMPORT_VISIBILITY = YES` - imports in one file do not leak to other files.

When adding new types, assume `@MainActor` isolation by default. If a type must be `Sendable` or `nonisolated`, mark it explicitly.

## Architecture

All source is in `Screendrop/`, flat except for the annotation engine in `Screendrop/Engine/`. The project uses a synchronized folder group, so new files are picked up without editing the `.pbxproj`, and so is any loose file left in that folder: it ends up in the app bundle. Key flow:

1. **App entry** - `ScreendropApp.swift`: the App struct. It creates the `MenuBarExtra`, the Library `Window`, and `WindowGroup`s for the annotation editor (`ANNOTATION_EDITOR`) and Recording Studio (`VIDEO_EDITOR`), both keyed by file URL. `ScreendropMain` is the real entry point: it handles `--mcp` before SwiftUI starts. Settings is an AppKit window (`SettingsWindowController.swift` + `SettingsView.swift`, one `Settings*Pane.swift` per sidebar item).
2. **Hotkeys** - `HotkeyManager.swift` + `CaptureHotkeys.swift`: global Carbon hotkeys for the five `CaptureHotkeyAction`s (full screen, window, area, recording picker, text capture). They default to Option+1…5 and can be rebound in Settings → Shortcuts.
3. **Capture** - `CaptureCoordinator.swift` → `ScreenshotManager.swift`: Fullscreen uses `ScreenCaptureKit`; window/area use `/usr/sbin/screencapture` CLI.
4. **Capture shelf** - `CaptureShelfPresenter.swift` + `CaptureShelfView.swift` + `CaptureShelfCard.swift`: a borderless, card-wide `NSPanel` against the docked screen edge showing recent captures. `CaptureShelf` (an `@Observable` model) owns the cards and their actions; tucking slides them out through the edge and leaves a handle.
5. **Annotation** - `AnnotationEditorWindow.swift` + `AnnotationEditorModel.swift` + `AnnotationCanvas.swift` host the editor. Shapes, hit-testing, arrows, strokes and drawing come from `Screendrop/Engine/`, a Swift port of tldraw's engine (`AnnoEditor`, `AnnoDocument`, `Shape`, `StrokePipeline`, ...). `AnnotationEditorModel.engine` is the live `AnnoEditor`. Edits persist as an `AnnotationDocument` (version 2: engine shapes) in a `<image>.screendrop` sidecar next to an untouched base image. Version-1 sidecars (the old normalized items) are ignored. Backgrounds, mockup effects, crop and progressive blur live in the other `Annotation*` files.
   The editor has two layouts over the same model, canvas and window. The new one is behind Settings → Experimental → New screenshot editor (`ScreendropPreferences.usesNewScreenshotEditor`, off by default, read as a window opens): `AnnotationStage.swift` (canvas on a ground tinted from the backdrop, and the glass over it), `AnnotationToolRow.swift` (every drawing tool one click away, with the controls of the tool in hand or of the selection above), `AnnotationLookPanel.swift` (the Look card: `AnnotationEditorInspector`'s own list floating in glass, open or closed as it was left) and `AnnotationFrameHandles.swift` (padding and corners dragged on the screenshot). Settings of the look never need a tool in hand first; splitting them into tools cost too many clicks. The classic one is `AnnotationToolDock` and `AnnotationEditorInspector`. Keep both working until the classic one is removed.
6. **Rendering** - `AnnotationRenderer.swift` composites the background, the image and the engine's shapes at full pixel resolution. It uses the same draw routine as the canvas, so the screen and the export can't disagree. Pass the engine's `bindings` along with its shapes everywhere: arrows attached to shapes are drawn from them. On screen `AnnoCanvasLayer` draws by `Role`, in panes: shapes being dragged get a pane of their own, so the rest isn't redrawn (`AnnoDocument.hasChanged(_:since:)` says what changed). A blurred scene is drawn by `AnnotationLiveScene`, on the GPU and off the main actor, from the same parts as an export (`AnnotationBackgroundRenderer.Scene`); each part it keeps is keyed by the settings that show in it, so a new setting that changes the backdrop or the card must be in those keys. `AnnotationProgressiveBlurPreview` is for the clipped mode only. Card shadows come from `SoftShadow`. Check: `scripts/check-annotation-engine.sh` (export equals canvas and live scene, redactions, shadows, repainting, saving, undo steps).
7. **Preferences** - `ScreendropPreferences.swift`: `UserDefaults` keys and accessors, with `@AppStorage` in the settings panes. Don't remove a key's persisted raw values; old installs still have them.
8. **Library** - `CaptureLibraryView.swift` + `CaptureLibraryModel.swift`: Single native sidebar/detail/inspector scene. `CaptureLibraryCollection.swift` reuses AppKit cells for grid/list layouts; `CaptureLibraryThumbnails.swift` bounds decoded image memory and concurrency. The model merges History metadata with recording packages by standardized package path. Existing capture storage and editable sidecars remain authoritative. `CaptureLibraryActions.swift` handles batch operations and prevents trashing captures while their editors are open.
9. **Library index** - `CaptureLibraryIndex.swift` + `CaptureLibraryAnalyzer.swift`: background, on-device analysis of every capture (Vision OCR with line boxes, a feature print for Similar, and a Foundation Models category/title/keywords, falling back to `CaptureCategoryRules`). One JSON file per capture lives in `Application Support/Screendrop/Library Index`, keyed by a hash of the item ID and invalidated by `thumbnailKey`; bump `CaptureAnalysis.currentVersion` to re-index. Similar compares feature prints in `Feature Prints.pack`, a memory-mapped, append-only copy of the per-capture `.print` archives (which stay authoritative). Work runs in two passes: `read` (OCR, feature print, rules category) for every capture, then `sort` (the model) for captures made after `ScreendropPreferences.libraryAutoSortSince`, or for all of them once the user opts in (`librarySortExisting`). `libraryAnalyzeCaptures` is the master switch. `CaptureLibrarySearch.swift` folds and matches the search text. `CaptureSource.swift` records the app a capture came from (stored in history.json and the recording manifest).

10. **Agent (MCP) server** - `AgentRelay.swift` + `AgentServer.swift` + `AgentTools.swift` + `AgentToolHandlers.swift` + `AgentProjects.swift`: lets MCP clients (Claude Code, Codex, ...) edit and export recordings. Agents launch the app binary with `--mcp` (`ScreendropMain` branches before SwiftUI starts); that relay copies newline-delimited JSON-RPC between stdio and a Unix socket in `Application Support/Screendrop` (`agent.sock`, or `agent-dev.sock` for the Dev build), opening the app in the background if needed. `AgentServer` speaks MCP over the socket on the main actor. Edits always go through a `RecordingStudioModel`: the open Studio window's model when there is one, otherwise a windowless one (`isAgentSession`) that a window takes over when it opens. Most edits transform `editDocument` as JSON and call `applyAgentDocument` inside `performAgentEdit`, which makes each one a single undo step (socket-driven edits get no UI event to close an undo group). Tool descriptions are the agent's only documentation; keep them accurate when model fields change. Toggle: `ScreendropPreferences.agentServerEnabled` (Settings → MCP, `SettingsMCPPane.swift`).

11. **Studio sound** - `StudioAudioEngine.swift` + `StudioAudioComposer.swift` + `RecordingAudioClip.swift`: the video is a list of clips (`RecordingClipTimeline`); each clip's own sound (the recording's audio, or an imported soundtrack tied to the recording's clock by `RecordingAudioSync`) is cut exactly where its picture is, and has its own volume and mute. Audio clips sit on lanes on the edited clock; `StudioAudioConform` carries them through every change to the video's clips (linked clips are cut, trimmed and retimed with the video above them, unlinked ones stay whole and keep their starting moment). Every clip edit goes through `RecordingStudioModel.applyClipTimeline`, which changes video and audio in one undo step. `StudioAudioComposer` builds the sound for playback, the video export and the audio-only export, so they cannot disagree; levels and fades are applied by a sample-accurate tap (`RecordingAudioGain.makeEnvelopeTap`) because AVAudioMix volume ramps smear across cuts. Clips can be reordered; `RecordingClipTimeline.hardCuts` marks cuts that jump back in the recording, where zoom and pointer motion snap instead of easing, and `editorSpan` draws a source-clock item as its longest touching run. Bare-letter editor keys live in `StudioKeyCommands.swift`; anything with ⌘ or ⌥ is a menu item in `StudioCommands.swift` (Clip and Playback menus, fed by the `studioModel` focused value). Soundtrack and media files are never deleted while editing; `saveProject` removes the ones nothing refers to. Headless checks (Debug): `-benchmarkExport <project>` renders, `-studioEngineCheck <project copy>` drives the model through split/delete/link/detach/undo/redo.
    Typing and click sounds (`RecordingInputSounds.swift`, setting `inputSounds` in the edit document) are rendered from the input sidecar (`PointerCaptureFile.keyPresses`: timing and kind of every key, never which key; and the click presses) into one lossless track on the edited clock, cached in `Caches/Screendrop/Input Sounds` by content, and added by `StudioAudioComposer` like any other track. Samples are Josh Comeau's MIT button-sounds in `Screendrop/InputSounds/`. Sped-up clips never speed sounds up: runs faster than natural typing are replaced by a natural-paced run. Bump `RecordingInputSoundRenderer.renderVersion` when the planner changes. Check: `-inputSoundsCheck <folder>` (Debug) renders sample takes into the folder.

12. **Screen recording** - `ScreenRecordingManager.swift` drives a recording: an SCStream (`ScreenRecordingCapture`) and a fragmented `AVAssetWriter` (`RecordingMovieWriter`, one class for the screen and the camera, with pauses kept by `RecordingPauseLedger`), plus `CameraRecordingManager` (its own session), pointer/click capture (`RecordingPointerCapture`), keystrokes and the teleprompter. Each recording is a session package (`RecordingSession`): screen and camera masters, input timelines and a `CaptureManifest`. While recording, `RecordingCheckpoint` saves the manifest and input timelines every ten seconds or so. A package with no manifest means the recording was interrupted, and `RecordingRecoveryCoordinator` imports it at launch, from its checkpoint when there is one. Check: `scripts/check-recording-writer.swift`. Sample callbacks run on capture queues while state lives on the main actor (see *Robustness patterns*).
13. **Recording Studio** - `RecordingStudioWindow.swift` (window, preview canvas) + `RecordingStudioModel.swift` (the single `@Observable` source of truth: clips, cues, overlays, transcript, undo, autosaved draft) + `RecordingStudioTimelineDock.swift` / `StudioTimelineBlocks.swift` / `RecordingClipTimelineView.swift` (timeline) + `RecordingStudioInspector.swift` and the other `*Inspector.swift` (the settings panel). The transcript is edited in `StudioScriptPane.swift`, a pane beside the preview: correcting words, cutting and restoring them, search and Replace All, and reviewing suggested cuts (fillers, long pauses, retakes) planned in `RecordingTranscriptEditing.swift`. Rendering for export happens in `RecordingStudioExporter.swift`: an `AVAssetReader` feeds a fixed-clock frame loop through `StudioFrameCompositor` (Core Graphics, with Metal for motion blur and camera effects) into an `AVAssetWriter`. Zooms, text, redactions, layouts and captions are stored on the **source** clock and follow their footage through cuts; audio clips are on the **edited** clock. Mapping many times between the clocks goes through `RecordingClipLookup` (binary search), never a scan of the clips per item. Every change that moves the camera calls `rebuildMotion()`. Players are moved by `StudioPlayerSeeker` (one seek at a time, newest target next), drafts are written in the background by `StudioDraftWriter`, and exporting, sharing and audio export share `runExport`.
    Studio has two layouts. The new one, described next, is behind Settings → Experimental → New Studio (`ScreendropPreferences.usesNewStudio`, off by default, read as a window opens). The classic one, with the sidebar inspector and the dock's own toolbar, is `ClassicStudioWindow.swift`, `ClassicStudioTimelineDock.swift` and `ClassicStudioInspector.swift`; both share the model, `StudioCanvasComposition`, the lanes and the Script pane. Keep both working until the classic one is removed.
    The new layout has no sidebar. `StudioWorkspace.swift` holds the tool in hand; `StudioToolRow.swift` is the one row of Liquid Glass between the picture and the timeline (transport, tools, the picked tool's or item's controls, editing buttons); the rest of a tool's settings open in a floating panel over the stage. Everything in the row is a pill or a circle (`inspectorUsesPills`), never a rounded box. The tools are bare glyphs that keep their place; the options capsule beside them starts with the tool's name and is what changes width. A picked clip has its own controls there and is not a tool. The tool in hand is marked by one bead of clear, accent-tinted glass that slides between tools (`GlassToolPicker.swift`, shared with the screenshot editor: a single view with an offset; `glassEffectID` leaves a ghost on the old tool). Glass is for controls only and otherwise never sits on glass; the timeline and the Script pane are plain fills. No gradients in the interface: the window is one flat tone tinted from the video's background (`StudioGround`).
    Zooms are hills on the camera line (`StudioCameraLine.swift`), which runs along the film's top edge on the same track ground: up and down is depth, sideways is time, the feet are start and end, a click on the flat adds one. The zoom's frame and the window's margin and corners are dragged on the picture (`StudioCanvasHandles.swift`). Cutting is one gesture: a drag on the film or the words, or a click on a phrase or pause, sets `rangeSelection`, whose Cut button removes it; the seam left behind restores it (`cutSeams` / `restoreSeam`, drawn in `StudioFilmOverlays.swift`). Text, effects, layouts and audio get a track only once they have something on it.
14. **Camera touch-up** - `StudioCameraBeauty.swift` + `StudioCameraBeauty.metal`: face light and the Smooth slider, run by one renderer for the camera player and the export. Smooth heals blemishes first (`spots(on:in:)` finds dark and red spots by closing a small copy of the face along eight directions, which fills spots and leaves creases, contours and hairs; the kernel adds that back), then blurs, gently. Tune it on real footage: `-beautyCheck <camera.mov or image> -beautyCheckOutput <folder> [-beautyCheckTime <seconds>]` (Debug) writes the frame at each Smooth level and prints the cost per frame.

### Singletons

Most managers are `static let shared` singletons: `ScreenshotManager`, `CaptureCoordinator`, `HotkeyManager`, `CaptureShelfPresenter`, `CaptureShelf`, `PreviewWindowCaptureExclusion`. Follow this pattern for new services.

### Annotation coordinate system

The engine's page space is the source image's pixel space. Shapes store page coordinates with their own transforms. The canvas maps page to screen through its viewport (`AnnotationCanvasViewport.swift`), and the renderer draws page space directly at full resolution. Don't add a second coordinate space in the model layer.

### Robustness patterns

These patterns are already used throughout the codebase. Follow them in new code:

- **Playhead-driven views.** Observation tracks reads per property, so any view body that reads `RecordingStudioModel.currentTime` re-runs on every playback tick. Keep such bodies tiny: split the playhead-reading part into its own small view, and never sort, filter or scan clips/words/cues inside one. Derived values that scan the transcript or presses against every clip (`markerEditorTimes`, `visibleRecordedPressTimes`, `removableFillerWordCount`, ...) are memoized in the model's `DerivedMemo` and cleared in the `didSet` of each input. When you add a derived value, clear it the same way.
- **Async results.** Work that finishes later (export, share, transcription, waveforms, history reloads) checks a generation or run ID before writing back, so a stale result can't overwrite newer state. Check that ID in progress callbacks too, not only in the final result.
- **Drags.** A drag the system cancels (a context menu, a view disappearing) never fires `onEnded`. Hold drag state in `@GestureState`, or end the drag when it resets, so a flag or an undo group can't stay open. Measure every step from the value at the press, not from the current one: the gesture's closures are rebuilt as the value changes.
- **Cross-queue callbacks.** A callback set on the main actor and called from a capture or writer queue is stored behind a lock. Slow `async` start steps check that they are still the current start after every `await`, and tear down whatever they brought up if they aren't.
- **Clip math.** Divide by `RecordingClipSegment.rate`, not `speed`: `rate` is floored and always finite. Guard non-finite times before they reach `CMTime`, `CGRect` or `Int(...)`, since those trap or misbehave on NaN.
- **Persisted data.** history.json rows decode one at a time, and an unreadable file is copied to `history.json.corrupt` before it is rewritten. Never make a Codable change that would make old files fail to decode.
- **Files that replace others.** Write through `FileReplacement`, which stages the new file beside the old one and swaps them, so a failure never costs the original.
- **Shadows in Core Graphics.** Offsets and blur are in base units: use `CGContext.shadowOffset` / `shadowBlur` (`ShadowSpace.swift`), never `convertToDeviceSpace`.

### Memory

`MemoryPressureMonitor` empties caches when the Mac runs short; add a new decoded-image cache to it. `-editorLifetimeCheck <image>` (Debug) checks that closed editors are released. Activity Monitor's figure is the heap's high-water mark: malloc keeps the pages a burst of small allocations leaves behind, and `malloc_zone_pressure_relief` returns nothing. Keep long-lived data in few allocations (one string per capture, not one per OCR line), map large read-only data from disk, and avoid `URL.resourceValues` on URLs that are kept (the values stay cached on them). `MallocLargeCache=0` is set through `LSEnvironment` in Info.plist and in the schemes.

## Conventions

- **Dependencies:** the only Swift packages are Sparkle (updates) and DockProgress. Don't add more; everything else is Apple frameworks.
- **`@Observable` macro** (Observation framework) is used for state - not `ObservableObject`/`@Published`.
- **App sandbox is disabled** (`ENABLE_APP_SANDBOX = NO`) - the app needs screen capture permissions and direct filesystem access.
- Screenshots are captured as lossless PNG into `NSTemporaryDirectory()`, then imported into the History directory (`ScreenshotHistoryStore.importScreenshot`) before any after-capture action runs. JPEG happens only on export.
- Video encoding is all AVFoundation; ffmpeg is no longer used.

## Commits

Make atomic commits. Each commit should represent exactly one logical change (e.g. one feature, one bug fix, one refactor). Do not bundle unrelated changes into a single commit. If a task touches multiple concerns, split it into separate commits. Verify the build passes before committing.

## Entitlements / permissions

- Screen recording permission (`NSScreenCaptureUsageDescription` in Info.plist) is required.
- Hardened runtime is enabled.
- No App Sandbox - do not add sandbox entitlements.
