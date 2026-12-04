# Cinematic camera

A 3D camera over the screen card: the screen turns in perspective, the camera pushes in until it fills the frame, and what falls away from the subject goes soft. No device mockup: only the screen plane moves.

## How angles are chosen

The zoom spring is still the only camera. It decides where the frame looks and how far it zooms. The cinematic camera only turns the plane, and takes its angle from the spring's output:

- **Direction.** The side of the screen the spring is looking at comes towards the camera, and the rest recedes. A zoom on the sidebar swings the left edge forward. A zoom on the message box tips the top away. Near the middle, the side is kept from the last shot, so a centred subject never faces the camera square on.
- **Unzoomed.** The screen faces the camera square on and holds still (no drift, no blur). The angle, the drift and the softness all come in with a zoom and leave with it.
- **Push.** As the spring zooms in, the card scales up until it covers the canvas (computed exactly, with a little overscan), so close shots have no edges. The push is linear in the spring's magnification and never goes through its own easing or spring. A second timing on top of the zoom's makes the move stall, then lurch.
- **Pivot.** The camera turns and pushes in about the pointer (eased like the angle, and kept 20% in from the card's edges), so the subject stays in frame even when the zoom is held against an edge.
- **Strength.** How far the screen turns and how far it pushes in are both linear in the zoom spring's progress towards the active zoom's magnification, so they follow the zoom's own curve going in and coming out. Only the facing direction (which side comes forward) glides.
- **Easing.** The direction follows the target through a critically damped spring (no overshoot). `glide` sets how long it takes to settle: about 0.7 s at 0 and 2.4 s at 1. The default is about 1.5 s.
- **Drift.** An optional slow orbit (periods of 11 s, 14.5 s and 17 s) while a shot holds. 0 keeps the camera still.
- **One angle per shot.** A shot runs from zooming in to zooming fully out. The angle is picked as the zoom lands and then held for the rest of the shot, so a run of clicks never swings the screen around. Zooms less than 1.5 s apart don't zoom out between them (`ViewportTimeline.bridgedGap`), so they play as one shot.
- **Zoom aim (all zooms, not just cinematic).** A Pointer zoom holds its aim while the pointer or an upcoming click stays inside a comfort area (40% of the visible half extent either way). Past its edge, the aim is drawn along just enough to keep the pointer on the edge. It never jumps, and the hold carries across bridged zooms.
- **Per-zoom override.** `ZoomCue.cinematicAngle` ([x, y], -1...1) holds a chosen angle for that zoom's edited span.

## Code

- `CinematicCamera.swift`: settings (`RecordingCinematicCamera`, stored as `cinematicCamera` in edit.json), `CinematicAngle`, `CinematicPose`, `CinematicProjection` (one homography for the card, also exposed as a `CATransform3D`), and `CinematicCameraTimeline` (integrated at 60 Hz from `RecordingStudioMotionTimeline.viewport(at:)`).
- `RecordingStudioModel`: `cinematicCamera`, `cinematicTimeline` (rebuilt whenever `motionTimeline` changes), `cinematicPose(at:)`, `suggestedCinematicAngle(for:)`.
- Preview (`RecordingStudioWindow.screenCard`): `projectionEffect` on the finished card, so the pointer and card captions turn with it. There is no depth of field in the preview. A second `AVPlayerLayer` with a Core Image blur and a SwiftUI mask was tried: it showed a stale frame in a hard-edged rectangle over the live one, so the picture looked cut off. Depth of field belongs in the export's Metal pass, and the Depth slider is hidden until that exists.
- Inspector: a **Cinematic** section (Angle, Glide, Drift), and **Camera angle** (Auto/Custom with `CinematicAnglePad`) on a selected zoom.

## Not done yet

- **Export.** The exporter does not draw the camera yet. Plan: when it is on, draw the card and its card-space overlays flat into a card-sized texture. Then a Metal pass warps that texture through the inverse homography onto the backdrop. For depth of field, it samples a mipmapped copy at a level of detail from `|depth|`. Camera, text, images and subtitles are drawn flat after the warp. `RecordingSessionRenderer` needs the same timeline.
- **Paused editing overlays.** Redaction and text editing handles are drawn without the projection.
- **Split layouts.** A pushed-in card covers the whole canvas, including a split's camera half (the camera still draws on top).
