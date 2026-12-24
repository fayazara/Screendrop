//
//  RecordingStudioWindow.swift
//  Screendrop
//
//  The recording studio: the picture, one row of glass tools, and the
//  timeline, on a flat ground tinted from the video's own background. There
//  is no sidebar. What you want to change you click: the background, the
//  window's edge, a zoom's frame are all worked on the picture itself, and
//  the row under it holds the controls of whatever is in hand.
//
//  Liquid Glass is the layer of controls and nothing else: the toolbar, the
//  tool row, the settings panel and the crop bar float; the picture and the
//  timeline are content and stay plain. No surface has a gradient.
//

import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers
import VideoToolbox

struct RecordingStudioWindow: View {
    @Binding var url: URL?

    @State private var model: RecordingStudioModel?
    /// Settled as the window opens: its toolbar and title bar are set up
    /// for one layout or the other.
    @State private var usesNewLayout = ScreendropPreferences.usesNewStudio

    var body: some View {
        Group {
            if let model {
                if usesNewLayout {
                    RecordingStudioContent(model: model)
                } else {
                    ClassicRecordingStudioContent(model: model)
                }
            } else {
                ProgressView()
                    .frame(minWidth: 900, minHeight: 600)
            }
        }
        .modifier(CaptureLibraryEditorRegistration(url: url))
        .task(id: url) {
            guard let url else { return }
            model?.teardown()
            // An agent may be editing this project without a window. Hand it
            // over: its draft is flushed first, so the window opens on it.
            AgentProjects.shared.releaseAgentModel(for: url)
            let newModel = RecordingStudioModel(url: url)
            model = newModel
            await newModel.load()
            guard !Task.isCancelled else {
                newModel.teardown()
                return
            }
            if model === newModel, newModel.isLoaded {
                CaptureShelf.shared.dismissVideo(for: newModel.sessionURL)
                newModel.transcribeAutomaticallyIfNeeded()
            }
        }
        .onDisappear {
            model?.teardown()
            model = nil
        }
    }
}

private struct RecordingStudioContent: View {
    @Bindable var model: RecordingStudioModel
    @State var workspace = StudioWorkspace()
    /// The average colour of the video's background.
    @State private var tint: NSColor?
    @State private var closeGuard = EditorCloseGuard()
    @AppStorage(StudioScriptPaneMetrics.openKey) private var isScriptOpen = false
    /// The remembered open state only brings the pane back for a recording
    /// that has a script. Once it's been opened (or shown) in this window it
    /// stays put, so Transcribe, a failed attempt or Remove keep it in view.
    @State private var keepsScriptOpen = false

    var body: some View {
        VStack(spacing: 0) {
            if let loadError = model.loadError {
                ContentUnavailableView(
                    "Couldn't open recording",
                    systemImage: "exclamationmark.triangle",
                    description: Text(loadError)
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    StudioScriptPaneReveal(progress: showsScript ? 1 : 0, margin: StudioScriptPaneMetrics.margin) {
                        StudioScriptPane(model: model) {
                            withAnimation(.panelIfAllowed) { isScriptOpen = false }
                        }
                        .frame(width: StudioScriptPaneMetrics.width)
                        // A plain sheet like the timeline's tracks: it is
                        // content, and the window's tint shows through it.
                        .background(Color.primary.opacity(0.035))
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .padding(.leading, StudioScriptPaneMetrics.margin)
                        .padding(.bottom, StudioScriptPaneMetrics.margin)
                    }
                    stage
                }
                .motion(.panel, value: showsScript)
                .onChange(of: model.focusedItem) { _, item in workspace.itemChanged(to: item) }
                .onChange(of: showsScript) { _, shown in
                    if shown { keepsScriptOpen = true }
                }
                StudioTimelineDock(model: model, workspace: workspace)
            }
        }
        .frame(minWidth: 980, minHeight: 680)
        // The ground runs under the toolbar, so its buttons float on the
        // same surface as the row and there is no bar across the top.
        .background { ground.ignoresSafeArea() }
        .containerBackground(ground, for: .window)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .task(id: model.style.background) {
            let next = await StudioGround.tint(of: model.style.background)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.35)) { tint = next }
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button("Undo", systemImage: "arrow.uturn.backward") { model.undo() }
                    .keyboardShortcut("z", modifiers: .command)
                    .disabled(!model.canUndo)
                    .help("Undo (⌘Z)")
                Button("Redo", systemImage: "arrow.uturn.forward") { model.redo() }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                    .disabled(!model.canRedo)
                    .help("Redo (⇧⌘Z)")
            }
            ToolbarItemGroup(placement: .primaryAction) {
                if hasScript {
                    Button {
                        withAnimation(.panelIfAllowed) {
                            if showsScript {
                                isScriptOpen = false
                            } else {
                                isScriptOpen = true
                                keepsScriptOpen = true
                            }
                        }
                    } label: {
                        Label("Script", systemImage: "text.quote")
                            .labelStyle(.titleAndIcon)
                    }
                    .keyboardShortcut("t", modifiers: [.command, .option])
                    .help(showsScript ? "Hide the Script (⌥⌘T)" : "Read and edit the video by its transcript (⌥⌘T)")
                }

                Button {
                    withAnimation(.canvasMoveIfAllowed) {
                        model.beginVideoCrop()
                    }
                } label: {
                    Label("Crop", systemImage: "crop")
                        .labelStyle(.titleAndIcon)
                }
                .disabled(!model.isLoaded || model.isCroppingVideo || model.exportState.isExporting)
                .help("Crop the finished video canvas")

                if model.isProject {
                    saveButton
                }
            }

            ToolbarSpacer(.fixed, placement: .primaryAction)

            // The two ways out carry their own glass, which fills as a job
            // runs, so the toolbar's is left off.
            ToolbarItem(placement: .primaryAction) {
                StudioActionFooter(model: model, isInToolbar: true)
                    // In line with the row under the picture.
                    .padding(.trailing, 8)
            }
            .sharedBackgroundVisibility(.hidden)
        }
        .navigationTitle(windowTitle)
        .navigationSubtitle(windowSubtitle)
        .onWindowChange { window in
            guard let window else {
                closeGuard.detach()
                return
            }
            // The hidden toolbar background alone still lets AppKit lay its
            // own grey band across the top while nothing under it scrolls.
            window.titlebarAppearsTransparent = true
            configureCloseGuard()
            closeGuard.attach(to: window)
            closeGuard.refreshDocumentEdited()
        }
        .onChange(of: model.hasUnsavedChanges) {
            closeGuard.refreshDocumentEdited()
        }
        .onDeleteCommand {
            withAnimation(.morphIfAllowed) {
                if model.rangeSelection != nil {
                    model.deleteRange()
                } else if let textID = model.selectedTextID {
                    model.removeText(id: textID)
                } else if let imageID = model.selectedImageID {
                    model.removeImage(id: imageID)
                } else if let audioClipID = model.selectedAudioClipID {
                    model.removeAudioClip(id: audioClipID)
                } else if let redactionID = model.selectedRedactionID {
                    model.removeRedaction(id: redactionID)
                } else if let selectedCueID = model.selectedCueID {
                    model.removeZoomCue(id: selectedCueID)
                } else if let selectedLayoutCueID = model.selectedLayoutCueID {
                    model.removeLayoutCue(id: selectedLayoutCueID)
                } else if model.selectedClipID != nil {
                    model.deleteSelectedClip()
                }
            }
        }
        .onAppear {
            AppActivationPolicy.enter(hidePreview: true)
        }
        .onDisappear {
            closeGuard.detach()
            AppActivationPolicy.leave(restorePreview: true)
        }
    }

    private var ground: Color { StudioGround.color(for: tint) }

    /// The picture, with the glass that belongs to it: the settings panel,
    /// and the crop bar while cropping. The picture moves aside for the
    /// panel only as far as it has to.
    private var stage: some View {
        GeometryReader { proxy in
            StudioStageReserve(reserve: showsPanel ? StudioInspectorMetrics.width + StudioInspectorMetrics.margin : 0) { reserve in
                StudioCanvas(
                    model: model,
                    workspace: workspace,
                    trailingReserve: reserve,
                    bottomReserve: model.isCroppingVideo ? 60 : 0
                )
            }
            .overlay(alignment: .topTrailing) {
                if showsPanel {
                    StudioInspector(
                        model: model,
                        focus: workspace.focus(for: model),
                        maxHeight: proxy.size.height - StudioInspectorMetrics.margin
                    ) {
                        workspace.closePanel(in: model)
                    }
                    .padding(.trailing, StudioInspectorMetrics.margin)
                    .transition(.blurPop)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) {
            if model.isCroppingVideo {
                GlassCropBar(
                    aspect: model.videoCropAspect,
                    onAspectChange: { aspect in
                        withAnimation(.canvasMoveIfAllowed) { model.setVideoCropAspect(aspect) }
                    },
                    onReset: {
                        withAnimation(.canvasMoveIfAllowed) { model.resetVideoCrop() }
                    },
                    onCancel: {
                        withAnimation(.canvasMoveIfAllowed) { model.cancelVideoCrop() }
                    },
                    onApply: {
                        withAnimation(.canvasMoveIfAllowed) { model.applyVideoCrop() }
                    },
                    resetHelp: "Reset the selection to the whole video"
                )
                .padding(.bottom, 14)
                .transition(.rise)
            }
        }
        .motion(.canvasMove, value: model.isCroppingVideo)
        .motion(.panel, value: showsPanel)
    }

    private var showsPanel: Bool {
        model.isLoaded && workspace.showsPanel && !model.isCroppingVideo
    }

    /// A recording with narration to transcribe, or a transcript already.
    private var hasScript: Bool {
        model.isLoaded && (model.canTranscribe || model.hasSubtitles)
    }

    private var showsScript: Bool {
        isScriptOpen && hasScript && (model.hasSubtitles || keepsScriptOpen)
    }

    /// Save stays a toolbar button rather than a menu command: Studio is
    /// reached from a menu-bar app, where the main menu isn't a reliable
    /// place to look for ⌘S. Its glyph turns into a check when a save lands.
    private var saveButton: some View {
        Button {
            model.saveProject()
        } label: {
            Label(
                model.saveFlash ? "Saved" : "Save",
                systemImage: model.saveFlash ? "checkmark" : "square.and.arrow.down"
            )
            .labelStyle(.iconOnly)
            .contentTransition(.symbolEffect(.replace.downUp))
        }
        .keyboardShortcut("s", modifiers: .command)
        .disabled(!model.hasUnsavedChanges && !model.saveFlash)
        .help(model.hasUnsavedChanges ? "Save this project (⌘S)" : "All changes saved")
        .motion(.morphQuick, value: model.saveFlash)
    }

    /// AppKit already paints the unsaved dot in the close button; the title
    /// says it in words for anyone who reads the title bar first.
    private var windowTitle: String {
        let name = Self.friendlyTitle(for: model.projectDisplayName)
        return model.hasUnsavedChanges ? "\(name) — Edited" : name
    }

    /// Length of the edited cut and the source resolution.
    private var windowSubtitle: String {
        guard model.isLoaded else { return "" }
        let size = model.videoSize
        return "\(studioClock(model.duration)) · \(Int(size.width))×\(Int(size.height))"
    }

    /// Built once: the title is rebuilt whenever the window redraws.
    private static let fileNameDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HH-mm-ss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    /// Unrenamed recordings are named `Screendrop_<timestamp>_<id>` on disk;
    /// the title shows when it was recorded instead of the raw file name.
    private static func friendlyTitle(for name: String) -> String {
        let parts = name.split(separator: "_")
        guard parts.count >= 2, parts[0] == "Screendrop" else { return name }
        guard let date = fileNameDateFormatter.date(from: String(parts[1])) else { return name }
        return "Recording · \(date.formatted(date: .abbreviated, time: .shortened))"
    }

    private func configureCloseGuard() {
        closeGuard.hasUnsavedChanges = { [weak model] in model?.hasUnsavedChanges ?? false }
        closeGuard.offersDelete = { [weak model] in model?.hasNeverBeenSaved ?? false }
        closeGuard.projectName = { [weak model] in model?.projectDisplayName ?? "this recording" }
        closeGuard.onDecision = { [weak model] decision, done in
            guard let model else { return }
            switch decision {
            case .save:
                if model.saveProject() { done() }
            case .discard:
                Task {
                    await model.discardChanges()
                    done()
                }
            case .delete:
                model.deleteProject()
                done()
            case .cancel:
                break
            }
        }
    }
}

// MARK: - Canvas

/// Lays the stage out afresh on every frame as the panel's room opens. The
/// picture's player is an AppKit layer, which would otherwise jump to its
/// final place while the canvas around it is still on its way.
private struct StudioStageReserve<Content: View>: View, Animatable {
    var reserve: CGFloat
    @ViewBuilder let content: (CGFloat) -> Content

    var animatableData: CGFloat {
        get { reserve }
        set { reserve = newValue }
    }

    var body: some View { content(reserve) }
}

private struct StudioCanvas: View {
    @Bindable var model: RecordingStudioModel
    let workspace: StudioWorkspace
    /// Width taken by the panel at the trailing edge.
    var trailingReserve: CGFloat = 0
    /// Height kept clear under the canvas for floating stage chrome.
    var bottomReserve: CGFloat = 0

    /// A play/pause glyph that blooms in the middle of the canvas after a
    /// click toggles playback, then fades.
    private struct PlaybackFlash: Equatable {
        let id = UUID()
        let systemImage: String
    }

    @State private var playbackFlash: PlaybackFlash?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { proxy in
            let available = CGSize(
                width: max(proxy.size.width - 48 - trailingReserve, 100),
                height: max(proxy.size.height - 30 - bottomReserve, 100)
            )
            let canvasSize = Self.aspectFit(model.previewCanvasSize, into: available)
            let cropEditingLayout = RecordingStudioLayout.make(
                canvasSize: canvasSize,
                style: model.style,
                usesUniformPadding: model.exportAspect == .original,
                contentAspect: model.sourceVideoAspect,
                contentMode: .fit
            )

            ZStack(alignment: .topLeading) {
                StudioCanvasComposition(
                    model: model,
                    canvasSize: canvasSize,
                    isEditingVideoCrop: model.isCroppingVideo
                )
                // A click takes up what it lands on: the window, or the
                // backdrop behind it. While playing it pauses, and a
                // double click plays. The camera bubble and the zoom frame
                // keep their own drags.
                .contentShape(Rectangle())
                .gesture(
                    SpatialTapGesture().onEnded { tap in
                        clicked(at: tap.location, canvasSize: canvasSize)
                    },
                    including: model.isCroppingVideo ? .subviews : .all
                )

                if showsFrameHandles {
                    StudioFrameHandles(model: model, canvasSize: canvasSize)
                }

                if model.isCroppingVideo {
                    VideoCropOverlay(
                        model: model,
                        canvasSize: canvasSize,
                        videoFrame: cropEditingLayout.cardRect
                    )

                    CropResolutionBadge(size: model.videoCropPixelSize)
                        .padding(12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .allowsHitTesting(false)
                } else if let skimTime {
                    StudioSkimBadge(time: skimTime)
                        .padding(10)
                        .allowsHitTesting(false)
                        .transition(.blurPop)
                }

                if let notice = model.notice {
                    // What a key just did, when the change is hard to see.
                    StudioCanvasBadge(text: notice.text)
                        .padding(.top, 12)
                        .frame(width: canvasSize.width, alignment: .top)
                        .id(notice.id)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }

                if let playbackFlash {
                    StudioPlaybackFlashView(systemImage: playbackFlash.systemImage)
                        .frame(width: canvasSize.width, height: canvasSize.height)
                        .id(playbackFlash.id)
                        .allowsHitTesting(false)
                        .transition(.blurPop)
                }
            }
            .coordinateSpace(name: VideoCropOverlay.coordinateSpaceName)
            .frame(width: canvasSize.width, height: canvasSize.height)
            // Square like the exported video, set on the workspace the way
            // the inspector's cards sit on theirs: a hairline and a contact
            // shadow, no floating-paper drop. (A rounded mask would also
            // clip the camera bubble.)
            .clipped()
            .overlay {
                Rectangle()
                    .strokeBorder(canvasEdge, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
            .background {
                Rectangle()
                    .fill(Color.black)
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.3 : 0.06), radius: 3, y: 1)
            }
            .motion(.morphQuick, value: skimTime == nil)
            .position(
                // Centred until the panel needs the room.
                x: min(proxy.size.width / 2, proxy.size.width - trailingReserve - 24 - canvasSize.width / 2),
                y: (proxy.size.height - bottomReserve) / 2
            )
        }
    }

    /// The window can be reshaped on the picture while the Frame tool is in
    /// hand and it's standing still in the frame.
    private var showsFrameHandles: Bool {
        guard model.isLoaded, !model.isPlaying, !model.isCroppingVideo, skimTime == nil,
              workspace.focus(for: model) == .tool(.frame) else { return false }
        let kind = model.cameraLayoutTimeline.state(at: model.currentTime).settledLayout?.kind
        return !model.showsCameraLayer || kind == .screen || kind == .pictureInPicture || kind == .cutout
    }

    private func clicked(at point: CGPoint, canvasSize: CGSize) {
        guard model.isLoaded else { return }
        // Read off the click itself: a second gesture for double clicks
        // would race this one over whether the video is playing.
        if model.isPlaying || (NSApp.currentEvent?.clickCount ?? 1) == 2 {
            togglePlayback()
            return
        }
        let card = RecordingStudioLayout.studioCanvas(for: model, size: canvasSize).cardRect
        let tool: StudioTool = card.contains(point) ? .frame : .backdrop
        workspace.pick(tool, in: model)
    }

    /// The hovered timeline moment while the preview skims away from the
    /// playhead; nil when the canvas shows the playhead frame.
    private var skimTime: TimeInterval? {
        guard !model.isPlaying,
              let hover = model.hoverPreviewTime,
              abs(hover - model.currentTime) > 0.05 else { return nil }
        return hover
    }

    private var canvasEdge: Color {
        colorScheme == .dark ? Color.white.opacity(0.1) : Color.black.opacity(0.08)
    }

    private func togglePlayback() {
        guard model.isLoaded else { return }
        model.togglePlayback()
        let flash = PlaybackFlash(systemImage: model.isPlaying ? "play.fill" : "pause.fill")
        withAnimation(.morphQuickIfAllowed) {
            playbackFlash = flash
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(560))
            guard playbackFlash == flash else { return }
            withAnimation(.easeOut(duration: 0.3)) {
                playbackFlash = nil
            }
        }
    }

    private static func aspectFit(_ size: CGSize, into bounds: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0 else { return bounds }
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        return CGSize(width: size.width * scale, height: size.height * scale)
    }
}

/// Small dark capsule for transient canvas status.
struct StudioCanvasBadge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Capsule().fill(Color.black.opacity(0.62)))
    }
}

/// The paused-preview time while skimming the timeline, on clear glass so
/// the frame underneath stays readable.
struct StudioSkimBadge: View {
    let time: TimeInterval

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "eye")
                .font(.system(size: 10, weight: .semibold))
            Text(studioPreciseTimecode(time))
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .frame(height: 24)
        .glassEffect(.clear.tint(.black.opacity(0.25)), in: .capsule)
    }
}

struct StudioPlaybackFlashView: View {
    let systemImage: String

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 22, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 60, height: 60)
            .glassEffect(.clear.tint(.black.opacity(0.2)), in: .circle)
    }
}

/// The complete canvas composition. A video crop changes only the screen card
/// layout and viewport; background, camera and captions remain in canvas space.
/// Original sizes that canvas to the visible source plus an equal border.
///
/// The camera layout timeline moves the card and the camera every frame, the
/// same way the exporter resolves them. An edit made while paused (picking a
/// layout, adding a cue) morphs from what was on screen into the new frame
/// instead of jumping.
struct StudioCanvasComposition: View {
    @Bindable var model: RecordingStudioModel
    let canvasSize: CGSize
    let isEditingVideoCrop: Bool
    /// The classic layout only aims a zoom on the picture; its size is set
    /// in the sidebar.
    var usesClassicZoomTarget = false

    private struct LayoutMorph: Equatable {
        let id = UUID()
        let from: RecordingCameraLayoutFrame
        let fromViewport: ViewportFrame
        let start: Date
    }

    /// The viewport last drawn, which a morph starts from. A reference, so
    /// recording it while drawing doesn't draw the canvas again.
    private final class ShownViewport {
        private(set) var frame = ViewportFrame.identity

        func show(_ frame: ViewportFrame) -> ViewportFrame {
            self.frame = frame
            return frame
        }
    }

    private static let editMorphDuration: TimeInterval = 0.45

    @State private var layoutMorph: LayoutMorph?
    /// The layout timeline the canvas draws. An edit reaches the model a
    /// pass before onChange can start its morph; drawing the edit's layout
    /// for that pass would drop a cutout's layer, and its readiness with
    /// it, so the framed camera would show in full all the way to a split.
    @State private var shownTimeline: RecordingCameraLayoutTimeline?
    @State private var shownViewport = ShownViewport()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var baseLayout: RecordingStudioLayout {
        guard isEditingVideoCrop else { return .studioCanvas(for: model, size: canvasSize) }
        return RecordingStudioLayout.make(
            canvasSize: canvasSize,
            style: model.style,
            usesUniformPadding: model.exportAspect == .original,
            contentAspect: model.sourceVideoAspect,
            contentMode: .fit,
            contentCropRect: CropGeometry.unit
        )
    }

    private var resolver: RecordingCameraLayoutResolver {
        RecordingCameraLayoutResolver(
            base: baseLayout, style: model.style, showsCamera: model.showsCameraLayer,
            cameraAspect: model.cameraVideoAspect
        )
    }

    /// Where the layout timeline puts everything at the playhead. Cropping
    /// works on the bare screen.
    private func targetFrame(
        _ resolver: RecordingCameraLayoutResolver,
        timeline: RecordingCameraLayoutTimeline,
        at time: TimeInterval
    ) -> RecordingCameraLayoutFrame {
        if !isEditingVideoCrop, timeline == model.cameraLayoutTimeline,
           let frame = model.motionTimeline.layoutFrame(at: time, canvasSize: canvasSize) {
            return frame
        }
        return isEditingVideoCrop
            ? resolver.frame(for: .screenOnly)
            : resolver.frame(
                for: timeline.state(at: time),
                zoomProgress: model.zoomProgress(at: time)
            )
    }

    var body: some View {
        let resolver = resolver

        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !model.isPlaying && layoutMorph == nil)) { context in
            // One read per frame: while playing, the time comes from the
            // player, and every layer should draw the same moment.
            let time = model.displayTime
            let target = targetFrame(resolver, timeline: shownTimeline ?? model.cameraLayoutTimeline, at: time)
            let progress = layoutMorph.map { morph in
                CGFloat(RecordingCameraLayoutTimeline.ease(
                    context.date.timeIntervalSince(morph.start) / Self.editMorphDuration
                ))
            } ?? 1
            let frame = layoutMorph.map { morph in
                RecordingCameraLayoutFrame.interpolate(morph.from, target, progress: progress)
            } ?? target
            let layout = resolver.base.applying(frame)
            let zoomTarget = zoomTargetCue
            // While a zoom's target is on show the frame stays unzoomed, so
            // the target reads against the whole picture.
            let viewport = isEditingVideoCrop || zoomTarget != nil
                ? ViewportFrame.identity
                : model.previewViewportFrame(at: time)
            // The viewport follows an edit as soon as the model has it: a
            // split's side-aligned crop in a card still the old width would
            // slide the screen off one side. It holds until the morph
            // starts, then blends along with the card.
            let isEditPending = shownTimeline != nil && shownTimeline != model.cameraLayoutTimeline
            let state = shownViewport.show(
                isEditPending
                    ? shownViewport.frame
                    : layoutMorph.map { $0.fromViewport.blended(to: viewport, progress) } ?? viewport
            )

            // What the text and image overlays show at this moment, found
            // once for both the picture layer and the editing layer.
            let timedTexts = isEditingVideoCrop ? [] : model.texts(atEditorTime: time)
            let timedImages = isEditingVideoCrop ? [] : model.images(atEditorTime: time)

            ZStack {
                StudioBackgroundView(style: model.previewBackground ?? model.style.background)
                    .frame(width: canvasSize.width, height: canvasSize.height)
                    .clipped()

                screenCard(layout: layout, state: state, time: time)
                    .opacity(layout.screenOpacity)

                if model.showsCameraLayer, layout.bubbleRect.width > 0, layout.cameraOpacity > 0.001 {
                    let settled = model.cameraLayoutTimeline.state(at: time).settledLayout
                    StudioCameraBubble(
                        model: model,
                        layout: layout,
                        isMovable: !isEditingVideoCrop && !model.isPlaying && frame == target
                            && settled?.kind == .pictureInPicture,
                        destination: { corner in
                            var moved = settled ?? model.style.camera.layout
                            moved.corner = corner
                            let destination = resolver.frame(
                                for: moved,
                                zoomProgress: model.zoomProgress(at: model.displayTime)
                            )
                            return (destination.cameraRect, destination.cameraCornerRadius)
                        },
                        onDrop: { dropped, corner in
                            dropCamera(at: dropped, into: corner, from: frame)
                        }
                    )
                    .opacity(layout.cameraOpacity)
                }

                // Images and text sit on the canvas above the camera and
                // under the subtitles, as in the export.
                if !isEditingVideoCrop {
                    let images = overlayImages(from: timedImages)
                    if !timedTexts.isEmpty || !images.isEmpty {
                        StudioCanvasOverlayLayer(
                            images: images,
                            texts: timedTexts,
                            sourceTime: model.sourceTime(atEditorTime: time),
                            canvasSize: canvasSize
                        )
                    }
                }

                if let subtitle = model.subtitleText(at: time) {
                    StudioSubtitleBarView(
                        text: subtitle,
                        karaokeLine: model.subtitleKaraokeLine(at: time),
                        style: model.subtitleStyle,
                        canvasSize: canvasSize
                    )
                }

                if let zoomTarget, layout.screenOpacity > 0.5 {
                    if usesClassicZoomTarget {
                        ClassicStudioZoomTargetOverlay(
                            model: model, cue: zoomTarget, layout: layout, canvasSize: canvasSize
                        )
                    } else {
                        StudioZoomTargetOverlay(
                            model: model, cue: zoomTarget, layout: layout, canvasSize: canvasSize
                        )
                    }
                }

                // Regions and texts can be picked and arranged while paused;
                // playing, a click on the picture still means pause.
                if !isEditingVideoCrop, !model.isPlaying {
                    if layout.screenOpacity > 0.5 {
                        let regions = model.redactions(atEditorTime: time)
                        if !regions.isEmpty {
                            StudioRedactionEditingLayer(
                                model: model,
                                redactions: regions,
                                pictureRect: layout.frameRect(for: state),
                                canvasSize: canvasSize
                            )
                        }
                    }
                    if !timedImages.isEmpty {
                        StudioImageEditingLayer(model: model, images: timedImages, canvasSize: canvasSize)
                    }
                    if !timedTexts.isEmpty {
                        StudioTextEditingLayer(model: model, texts: timedTexts, canvasSize: canvasSize)
                    }
                }
            }
            .frame(width: canvasSize.width, height: canvasSize.height)
            // The canvas animates layout changes itself, frame by frame. An
            // animated edit from the inspector would otherwise also spring
            // the card and camera toward each frame, overshooting the morph.
            .transaction { $0.animation = nil }
        }
        .frame(width: canvasSize.width, height: canvasSize.height)
        .onAppear { shownTimeline = model.cameraLayoutTimeline }
        .onChange(of: model.cameraLayoutTimeline) { old, new in
            shownTimeline = new
            morphFromEdit(previous: targetFrame(resolver, timeline: old, at: model.displayTime), resolver: resolver)
        }
        .onChange(of: model.showsCameraLayer) { old, _ in
            let previous = RecordingCameraLayoutResolver(
                base: resolver.base, style: model.style, showsCamera: old, cameraAspect: model.cameraVideoAspect
            )
            morphFromEdit(
                previous: targetFrame(previous, timeline: model.cameraLayoutTimeline, at: model.displayTime),
                resolver: resolver
            )
        }
    }

    /// Moves the corner camera to `corner` of whichever layout is showing,
    /// settling from where it was let go.
    private func dropCamera(at dropped: CGRect, into corner: RecordingCameraLayout.Corner, from frame: RecordingCameraLayoutFrame) {
        if !reduceMotion {
            var from = frame
            from.cameraRect = dropped
            startMorph(from: from)
        }
        model.editLayout(atEditorTime: model.displayTime, actionName: "Move Camera") { $0.corner = corner }
    }

    private func startMorph(from: RecordingCameraLayoutFrame) {
        let morph = LayoutMorph(from: from, fromViewport: shownViewport.frame, start: Date())
        layoutMorph = morph
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.editMorphDuration))
            if layoutMorph == morph { layoutMorph = nil }
        }
    }

    /// Starts a short morph from what the canvas showed before an edit.
    /// Playback already moves through the timeline's own morphs.
    private func morphFromEdit(previous: RecordingCameraLayoutFrame, resolver: RecordingCameraLayoutResolver) {
        guard !model.isPlaying, !reduceMotion else { return }
        let now = Date()
        // Mid-morph, start from where the canvas is rather than where the
        // interrupted morph began.
        let from = layoutMorph.map { morph in
            RecordingCameraLayoutFrame.interpolate(
                morph.from,
                previous,
                progress: CGFloat(RecordingCameraLayoutTimeline.ease(
                    now.timeIntervalSince(morph.start) / Self.editMorphDuration
                ))
            )
        } ?? previous
        guard from != targetFrame(resolver, timeline: model.cameraLayoutTimeline, at: model.displayTime) else { return }
        startMorph(from: from)
    }

    /// The recording's size in points: large enough that the picture is
    /// only ever scaled down, so it stays sharp.
    private static func playerLayerSize(for videoSize: CGSize) -> CGSize {
        guard videoSize.width.isFinite, videoSize.height.isFinite,
              videoSize.width >= 2, videoSize.height >= 2 else {
            return CGSize(width: 1920, height: 1080)
        }
        let scale = max(NSScreen.main?.backingScaleFactor ?? 2, 1)
        return CGSize(width: max(videoSize.width / scale, 160), height: max(videoSize.height / scale, 90))
    }

    private func screenCard(layout: RecordingStudioLayout, state: ViewportFrame, time: TimeInterval) -> some View {
        // The player layer keeps one size and is scaled to the picture.
        // A video layer can't be animated: resized during a canvas morph
        // (a new aspect, say) it jumps to the end size and shows black
        // while it re-lays out. A scale animates with everything else.
        let playerSize = Self.playerLayerSize(for: model.videoSize)
        let fill = layout.contentFillSize
        return StudioPlayerLayerView(player: model.screenPlayer, gravity: .resize) { model.screenPlayerView = $0 }
            .frame(width: playerSize.width, height: playerSize.height)
            .scaleEffect(
                x: fill.width / playerSize.width,
                y: fill.height / playerSize.height
            )
            .frame(width: fill.width, height: fill.height)
            .scaleEffect(state.magnification)
            .offset(
                x: (0.5 - state.anchor.x) * state.magnification * layout.contentFillSize.width,
                y: (0.5 - state.anchor.y) * state.magnification * layout.contentFillSize.height
            )
            .frame(width: layout.cardRect.width, height: layout.cardRect.height)
            .clipShape(RoundedRectangle(cornerRadius: layout.cardCornerRadius, style: .continuous))
            .shadow(
                color: .black.opacity((model.previewBackground ?? model.style.background) == .none ? 0 : 0.55 * model.style.shadow),
                radius: min(canvasSize.width, canvasSize.height) * 0.045 * model.style.shadow,
                y: min(canvasSize.width, canvasSize.height) * 0.016 * model.style.shadow
            )
            .overlay {
                if model.style.border.isVisible {
                    StudioScreenBorderView(
                        settings: model.style.border, layout: layout,
                        background: model.previewBackground ?? model.style.background
                    )
                    .offset(
                        x: canvasSize.width / 2 - layout.cardRect.midX,
                        y: canvasSize.height / 2 - layout.cardRect.midY
                    )
                }
            }
            // Above the card and outside its clip and shadow, so a pointer
            // near the edge hangs over onto the background.
            .overlay {
                if let pointer = model.pointerFrame(at: time) {
                    StudioCursorOverlay(
                        pointer: pointer,
                        artwork: model.artwork(id: pointer.artworkID),
                        state: state,
                        cardSize: layout.cardRect.size,
                        contentSize: layout.contentFillSize,
                        cursorScale: model.style.cursorScale,
                        showsClickEffect: model.showsPressEffects,
                        cardCornerRadius: layout.cardCornerRadius
                    )
                }
            }
            // Card-space chrome sits over the pointer, as in the export.
            .overlay {
                if let caption = model.keystrokeCaption(at: time) {
                    StudioKeystrokeCaptionView(
                        caption: caption,
                        placement: $model.keystrokePlacement,
                        isMovable: !model.isPlaying && !isEditingVideoCrop && zoomTargetCue == nil,
                        cardSize: layout.cardRect.size
                    )
                }
            }
            .overlay {
                if let badge = model.speedBadge(at: time) {
                    StudioSpeedBadgeView(
                        badge: badge,
                        placement: model.speedBadgePlacement,
                        cardSize: layout.cardRect.size
                    )
                }
            }
            .position(x: layout.cardRect.midX, y: layout.cardRect.midY)
    }

    /// The showing images whose files have been decoded. Reading the
    /// revision redraws the canvas as decoding finishes.
    private func overlayImages(
        from showing: [RecordingImageOverlay]
    ) -> [(overlay: RecordingImageOverlay, image: RecordingOverlayImage)] {
        _ = model.overlayImageRevision
        return showing.compactMap { overlay in
            guard let url = model.overlayImageURL(for: overlay),
                  let image = model.overlayImages.cachedImage(at: url) else { return nil }
            return (overlay, image)
        }
    }

    /// The selected zoom, shown as a target on the paused canvas.
    private var zoomTargetCue: ZoomCue? {
        guard !isEditingVideoCrop,
              !model.isPlaying,
              model.zoomEnabled,
              let cue = model.selectedCue,
              cue.isEnabled else { return nil }
        return cue
    }
}

/// Studio's crop: the screenshot editor's box and interaction over the
/// uncropped video. One drag covers the canvas and the model hit-tests the
/// press, so a corner, an edge, the inside and the outside each do what they
/// do in the editor.
struct VideoCropOverlay: View {
    static let coordinateSpaceName = "VideoCropSpace"

    @Bindable var model: RecordingStudioModel
    let canvasSize: CGSize
    /// The uncropped screen-video card inside the surrounding canvas.
    let videoFrame: CGRect
    @State private var keyMonitor: Any?
    @GestureState private var isPressed = false

    var body: some View {
        CropOverlay(
            imageFrame: videoFrame,
            cropFrame: model.videoCropViewRect(in: videoFrame),
            visibleRect: CGRect(origin: .zero, size: canvasSize),
            isDragging: model.isVideoCropDragging
        )
        .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
        .contentShape(Rectangle())
        .gesture(dragGesture)
        .onContinuousHover(coordinateSpace: .named(Self.coordinateSpaceName)) { phase in
            switch phase {
            case .active(let location): cursor(at: location).set()
            case .ended: NSCursor.arrow.set()
            }
        }
        .onWindowChange(installKeyMonitor)
        // A drag the system cancels never ends; letting go is what does.
        .onChange(of: isPressed) { _, pressed in
            if !pressed { model.endVideoCropDrag() }
        }
        .onDisappear {
            model.endVideoCropDrag()
            removeKeyMonitor()
        }
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.coordinateSpaceName))
            .updating($isPressed) { _, pressed, _ in pressed = true }
            .onChanged { value in
                if !model.isVideoCropDragging {
                    model.beginVideoCropDrag(at: value.startLocation, in: videoFrame)
                }
                model.updateVideoCropDrag(to: value.location, in: videoFrame)
                cursor(at: value.location).set()
            }
            .onEnded { value in
                model.endVideoCropDrag()
                cursor(at: value.location).set()
            }
    }

    /// The drag's own cursor while dragging, so a fast pointer can't flicker
    /// it through other zones; otherwise whatever a press would grab.
    private func cursor(at location: CGPoint) -> NSCursor {
        switch model.videoCropDrag?.target ?? model.videoCropTarget(at: location, in: videoFrame) {
        case .handle(let handle): .frameResize(position: handle.frameResizePosition, directions: .all)
        case .move: model.isVideoCropDragging ? .closedHand : .openHand
        case .newSelection: .crosshair
        }
    }

    /// Arrow keys nudge the selection, ahead of the timeline's frame step.
    private func installKeyMonitor(in window: NSWindow?) {
        removeKeyMonitor()
        guard let window else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [model, weak window] event in
            guard model.isCroppingVideo,
                  let window, event.window === window,
                  !(window.firstResponder is NSTextView),
                  let delta = AnnotationKeyCommandHandlerView.arrowNudge(event) else {
                return event
            }
            model.nudgeVideoCrop(by: delta)
            return nil
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }
}

/// Recorded pointer artwork, placed through the same viewport transform the
/// video card uses (see RecordingPointerTimeline for why it is reconstructed).
/// The card's rounded shape when the pointer must be clipped to it, and
/// otherwise room enough for it to hang well past every edge.
private struct StudioCursorClip: Shape {
    let clips: Bool
    let cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        clips
            ? RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).path(in: rect)
            : Path(rect.insetBy(dx: -max(rect.width, rect.height), dy: -max(rect.width, rect.height)))
    }
}

private struct StudioCursorOverlay: View {
    let pointer: PointerFrame
    let artwork: PointerArtwork?
    let state: ViewportFrame
    let cardSize: CGSize
    /// The video's draw size at magnification 1 - equal to the card
    /// normally, larger when a reframe aspect-fills it.
    var contentSize: CGSize?
    let cursorScale: CGFloat
    let showsClickEffect: Bool
    var cardCornerRadius: CGFloat = 0

    var body: some View {
        let content = contentSize ?? cardSize
        let tip = CGPoint(
            x: cardSize.width / 2 + content.width * state.magnification * (pointer.location.x - state.anchor.x),
            y: cardSize.height / 2 + content.height * state.magnification * (pointer.location.y - state.anchor.y)
        )
        let card = RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
        // Overflows the card while the tip is on the screen; a zoom that
        // leaves the tip outside clips it to the card like the pixels.
        let tipIsOnCard = card.path(in: CGRect(origin: .zero, size: cardSize)).contains(tip)

        ZStack(alignment: .topLeading) {
            if showsClickEffect, let press = pointer.press {
                let pressTip = CGPoint(
                    x: cardSize.width / 2
                        + content.width * state.magnification * (press.location.x - state.anchor.x),
                    y: cardSize.height / 2
                        + content.height * state.magnification * (press.location.y - state.anchor.y)
                )
                let effect = PointerPressEffectStyle.geometry(
                    progress: press.progress,
                    referenceHeight: content.height,
                    cursorScale: cursorScale
                )
                let accent = PointerPressEffectStyle.color
                Circle()
                    .fill(
                        Color(red: accent.red, green: accent.green, blue: accent.blue)
                            .opacity(effect.impactOpacity)
                    )
                    .frame(width: effect.impactRadius * 2, height: effect.impactRadius * 2)
                    .position(x: pressTip.x, y: pressTip.y)
                Circle()
                    .stroke(
                        Color(red: accent.red, green: accent.green, blue: accent.blue)
                            .opacity(effect.rippleOpacity),
                        lineWidth: effect.rippleLineWidth
                    )
                    .frame(width: effect.rippleRadius * 2, height: effect.rippleRadius * 2)
                    .position(x: pressTip.x, y: pressTip.y)
            }

            if let artwork {
                let anchor = artwork.normalizedAnchor
                let height = content.height
                    * PointerArtworkMetrics.heightRatio
                    * cursorScale
                    * artwork.intrinsicScale
                let size = CGSize(
                    width: height * artwork.aspectRatio,
                    height: height
                )
                Group {
                    if PointerShape(artworkID: artwork.artworkID) == .liquidGlass {
                        // Keep the native material at the size used to calibrate
                        // the exporter, including during click animations.
                        let diameter = height * PointerShape.circleRadiusRatio * 2
                        Color.clear
                            .frame(width: 40, height: 40)
                            .glassEffect(.clear, in: .circle)
                            .scaleEffect(diameter * CGFloat(pointer.magnification) / 40)
                            .position(tip)
                    } else if let image = StudioCursorImageCache.image(for: artwork) {
                        Image(nsImage: image)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: size.width, height: size.height)
                            .scaleEffect(
                                CGFloat(pointer.magnification),
                                anchor: UnitPoint(x: anchor.x, y: anchor.y)
                            )
                            .rotationEffect(
                                .degrees(artwork.leans ? pointer.tiltDegrees : 0),
                                anchor: UnitPoint(x: anchor.x, y: anchor.y)
                            )
                            .position(
                                x: tip.x + (0.5 - anchor.x) * size.width,
                                y: tip.y + (0.5 - anchor.y) * size.height
                            )
                    }
                }
                .opacity(pointer.opacity)
                .blur(radius: CGFloat(pointer.blurRadius))
            }
        }
        .frame(width: cardSize.width, height: cardSize.height)
        .clipShape(StudioCursorClip(clips: !tipIsOnCard, cornerRadius: cardCornerRadius))
        .allowsHitTesting(false)
    }
}

/// The keystroke caption pill: one rounded container with the chord's
/// modifiers and key. Geometry comes from KeystrokeCaptionMetrics so the
/// exporter draws the identical pill.
private struct StudioKeystrokeCaptionView: View {
    let caption: KeystrokeCaptionFrame
    @Binding var placement: RecordingKeystrokePlacement
    let isMovable: Bool
    @GestureState private var dragPosition: CGPoint?
    let cardSize: CGSize

    var body: some View {
        let metrics = KeystrokeCaptionMetrics(cardHeight: cardSize.height)
        let (modifiers, key) = KeystrokeCaptionMetrics.text(for: caption)

        let dimmed = Text(modifiers).foregroundStyle(.white.opacity(KeystrokeCaptionMetrics.modifierAlpha))
        let bright = Text(key).foregroundStyle(.white)
        Text("\(dimmed)\(bright)")
            .font(.system(size: metrics.fontSize, weight: .semibold, design: .rounded))
            .lineLimit(1)
            .padding(.horizontal, metrics.paddingHorizontal)
            .padding(.vertical, metrics.paddingVertical)
            .background(
                RoundedRectangle(cornerRadius: metrics.cornerRadius, style: .continuous)
                    .fill(.black.opacity(KeystrokeCaptionMetrics.backgroundAlpha))
            )
            .scaleEffect(caption.scale)
            .opacity(caption.opacity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(coordinateSpace: .named("keystrokeCard"))
                    .updating($dragPosition) { drag, point, _ in point = drag.location }
                    .onEnded { drag in
                        guard isMovable else { return }
                        placement = destination(at: drag.location)
                    }
            )
            .help("Drag to change the position of all keystrokes")
            .allowsHitTesting(isMovable && caption.opacity > 0.1)
            .frame(maxWidth: .infinity, maxHeight: .infinity,
                   alignment: (dragPosition.map(destination(at:)) ?? placement).alignment)
            .padding(metrics.margin)
            .frame(width: cardSize.width, height: cardSize.height)
            .coordinateSpace(name: "keystrokeCard")
    }

    private func destination(at point: CGPoint) -> RecordingKeystrokePlacement {
        let top = point.y < cardSize.height / 2
        if point.x < cardSize.width / 3 { return top ? .topLeft : .bottomLeft }
        if point.x > cardSize.width * 2 / 3 { return top ? .topRight : .bottomRight }
        return top ? .topCenter : .bottomCenter
    }
}

/// The "2× ›››" badge over a sped-up clip. Geometry comes from
/// SpeedBadgeMetrics and its animation from the editor time, so the exporter
/// draws the identical badge on the identical frame.
private struct StudioSpeedBadgeView: View {
    let badge: SpeedBadgeFrame
    let placement: RecordingKeystrokePlacement
    let cardSize: CGSize

    var body: some View {
        let metrics = SpeedBadgeMetrics(cardHeight: cardSize.height)

        HStack(spacing: metrics.textGap) {
            Text(badge.title)
                .font(.system(size: metrics.fontSize, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(1)
                .fixedSize()

            Canvas { context, size in
                for index in 0..<SpeedBadgeMetrics.chevronCount {
                    let path = Path(metrics.chevronPath(
                        minX: metrics.chevronLineWidth / 2 + metrics.chevronAdvance * CGFloat(index),
                        midY: size.height / 2
                    ))
                    context.stroke(
                        path,
                        with: .color(.white.opacity(badge.chevronAlpha(index))),
                        style: StrokeStyle(
                            lineWidth: metrics.chevronLineWidth,
                            lineCap: .round,
                            lineJoin: .round
                        )
                    )
                }
            }
            .frame(
                width: metrics.chevronsWidth + metrics.chevronLineWidth,
                height: metrics.chevronHeight + metrics.chevronLineWidth
            )
        }
        .padding(.horizontal, metrics.paddingHorizontal)
        .padding(.vertical, metrics.paddingVertical)
        .background(
            RoundedRectangle(cornerRadius: metrics.cornerRadius, style: .continuous)
                .fill(.black.opacity(SpeedBadgeMetrics.backgroundAlpha))
        )
        .scaleEffect(badge.scale)
        .opacity(badge.opacity)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: placement.alignment)
        .padding(metrics.margin)
        .frame(width: cardSize.width, height: cardSize.height)
        .allowsHitTesting(false)
    }
}

/// The narration subtitle bar: rounded black bar, white text, center-locked
/// horizontally at the style's vertical position on the full canvas
/// (background included). Geometry comes from SubtitleBarMetrics so the
/// exporter draws the identical bar.
private struct StudioSubtitleBarView: View {
    let text: String
    var karaokeLine: KaraokeTimeline.Line?
    let style: SubtitleBarStyle
    let canvasSize: CGSize

    var body: some View {
        let metrics = SubtitleBarMetrics(canvasSize: canvasSize, style: style)

        barText
            .font(.system(size: metrics.fontSize, weight: .semibold, design: .rounded))
            // Long lines wrap into centered lines on narrow canvases,
            // matching the exporter's framesetter layout; the scale
            // factor only kicks in past the shared line cap.
            .lineLimit(SubtitleBarMetrics.maximumLineCount)
            .multilineTextAlignment(.center)
            .lineSpacing(metrics.fontSize * (SubtitleBarMetrics.lineSpacingFactor - 1))
            .minimumScaleFactor(0.4)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, metrics.paddingHorizontal)
            .padding(.vertical, metrics.paddingVertical)
            .background(
                RoundedRectangle(cornerRadius: metrics.cornerRadius, style: .continuous)
                    .fill(.black.opacity(SubtitleBarMetrics.backgroundAlpha))
            )
            // Invisible width cap: constrains where the text wraps while
            // the pill above hugs the text, so the bar never spans the
            // canvas.
            .frame(
                maxWidth: metrics.maximumTextWidth(canvasWidth: canvasSize.width)
                    + metrics.paddingHorizontal * 2
            )
            .position(
                x: canvasSize.width / 2,
                y: canvasSize.height * CGFloat(style.clampedVerticalPosition)
            )
            .frame(width: canvasSize.width, height: canvasSize.height)
            .allowsHitTesting(false)
    }

    /// Plain white cue text, or karaoke-colored words matching the
    /// exporter's palette exactly (SubtitleBarMetrics.karaoke*).
    private var barText: Text {
        guard let karaokeLine, !karaokeLine.words.isEmpty else {
            return Text(text).foregroundStyle(.white)
        }
        var combined = Text(verbatim: "")
        for (index, word) in karaokeLine.words.enumerated() {
            let color: Color
            if index == karaokeLine.activeIndex {
                color = Color(cgColor: SubtitleBarMetrics.karaokeAccent)
            } else if index < karaokeLine.spokenCount {
                color = .white
            } else {
                color = .white.opacity(SubtitleBarMetrics.karaokeUpcomingAlpha)
            }
            let piece = Text(verbatim: index > 0 ? " \(word)" : word)
                .foregroundStyle(color)
            combined = Text("\(combined)\(piece)")
        }
        return combined
    }
}


extension RecordingKeystrokePlacement {
    var alignment: Alignment {
        switch self {
        case .topLeft: .topLeading
        case .topCenter: .top
        case .topRight: .topTrailing
        case .bottomLeft: .bottomLeading
        case .bottomCenter: .bottom
        case .bottomRight: .bottomTrailing
        }
    }
}

@MainActor
private enum StudioCursorImageCache {
    private static var capturedImages: [String: (data: Data, image: NSImage)] = [:]

    /// Runs every frame while the pointer is on screen, so the lookup
    /// compares the bytes (a memcmp) rather than hashing them each time.
    static func image(for artwork: PointerArtwork) -> NSImage? {
        let key = "\(artwork.artworkID)-\(artwork.imageData.count)"
        if let cached = capturedImages[key], cached.data == artwork.imageData {
            return cached.image
        }
        guard let image = NSImage(data: artwork.imageData) else { return nil }
        capturedImages[key] = (artwork.imageData, image)
        return image
    }
}

/// The camera on the canvas. A corner camera can be picked up and dropped
/// anywhere; it settles into whichever corner of the screen card it was let
/// go nearest, with that corner previewed while dragging. Other layouts
/// place the camera themselves, so there it takes no clicks at all.
///
/// A cutout draws the person into a layer over the framed picture, which
/// fades out as far as the camera is cut out. Until the cutout's first
/// frame is ready the framed picture stays, so the camera never blinks out.
private struct StudioCameraBubble: View {
    @Bindable var model: RecordingStudioModel
    let layout: RecordingStudioLayout
    let isMovable: Bool
    /// Where the camera would land in each corner.
    let destination: (RecordingCameraLayout.Corner) -> (rect: CGRect, radius: CGFloat)
    /// Called with the rect it was let go at and the corner it snaps to.
    let onDrop: (CGRect, RecordingCameraLayout.Corner) -> Void

    private static let hoverRingPadding: CGFloat = 3

    /// Falls back by itself when the system cancels the drag.
    @GestureState private var dragOffset: CGSize?
    @State private var isHovering = false
    @State private var isCutoutReady = false

    var body: some View {
        let rect = layout.bubbleRect.offsetBy(dx: dragOffset?.width ?? 0, dy: dragOffset?.height ?? 0)
        let canvas = layout.canvasSize
        let isActive = isMovable && (isHovering || dragOffset != nil)
        let radius = layout.bubbleCornerRadius
        let cutout = layout.cameraCutout
        let showsCutout = cutout > 0.001
        let framedOpacity = showsCutout && isCutoutReady ? 1 - cutout : 1
        let frameStyle = layout.cameraFrameStyle(for: shownStyle)
        let minDimension = min(canvas.width, canvas.height)

        ZStack(alignment: .topLeading) {
            if dragOffset != nil {
                let target = destination(corner(for: rect))
                RoundedRectangle(cornerRadius: target.radius, style: .continuous)
                    .fill(Palette.highlight.opacity(0.14))
                    .overlay {
                        RoundedRectangle(cornerRadius: target.radius, style: .continuous)
                            .strokeBorder(Palette.highlight.opacity(0.8), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    }
                    .frame(width: target.rect.width, height: target.rect.height)
                    .offset(x: target.rect.minX, y: target.rect.minY)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            ZStack(alignment: .topLeading) {
                StudioPlayerLayerView(player: model.cameraPlayer, gravity: .resizeAspectFill)
                    .frame(width: rect.width, height: rect.height)
                    .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .strokeBorder(.white.opacity(frameStyle.borderAlpha), lineWidth: 1)
                    }
                    .overlay {
                        if isActive {
                            // Nested radius: the ring sits `hoverRingPadding` outside.
                            RoundedRectangle(
                                cornerRadius: radius + Self.hoverRingPadding,
                                style: .continuous
                            )
                            .strokeBorder(Palette.highlight, lineWidth: 2)
                            .padding(-Self.hoverRingPadding)
                            .allowsHitTesting(false)
                        }
                    }
                    .shadow(
                        color: .black.opacity(frameStyle.shadowAlpha),
                        radius: minDimension * frameStyle.shadowBlur,
                        y: minDimension * frameStyle.shadowOffset
                    )
                    .opacity(framedOpacity)
                    .animation(.fade, value: isCutoutReady)
                    .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                    .onHover { isHovering = $0 }
                    .pointerStyle(isMovable ? (dragOffset == nil ? PointerStyle.grabIdle : .grabActive) : nil)
                    // Swallow clicks so they don't toggle playback underneath.
                    .onTapGesture {}
                    .gesture(dragGesture, including: isMovable ? .all : .none)
                    .help(isMovable ? "Drag the camera to another corner" : "")
                    // A camera the layout places (full frame, split) lets clicks
                    // through to the canvas, which plays and pauses.
                    .allowsHitTesting(isMovable)
                    .offset(x: rect.minX, y: rect.minY)

                if showsCutout {
                    StudioCameraCutoutView(
                        player: model.cameraPlayer,
                        parameters: cutoutParameters(rect: rect, radius: radius, cutout: cutout),
                        onReady: { isCutoutReady = true }
                    )
                    .frame(width: rect.width, height: rect.height)
                    .allowsHitTesting(false)
                    .offset(x: rect.minX, y: rect.minY)
                }
            }
            .frame(width: canvas.width, height: canvas.height, alignment: .topLeading)
            // A cutout can stand wider than the canvas, which crops it as
            // the export does.
            .clipShape(StudioCanvasClip(clips: showsCutout))
        }
        .frame(width: canvas.width, height: canvas.height, alignment: .topLeading)
        .onChange(of: showsCutout) { _, shows in
            if !shows { isCutoutReady = false }
        }
    }

    /// The style as the canvas shows it, with a background being previewed.
    private var shownStyle: RecordingStudioStyle {
        var style = model.style
        if let background = model.previewBackground { style.background = background }
        return style
    }

    /// The export's feather and shadow for where the picture sits now.
    private func cutoutParameters(rect: CGRect, radius: CGFloat, cutout: CGFloat) -> StudioCutoutLayerParameters {
        let aspect = model.cameraVideoAspect
        let fill = max(rect.width / aspect, rect.height)
        let picture = CGRect(
            x: rect.midX - fill * aspect / 2, y: rect.midY - fill / 2, width: fill * aspect, height: fill
        )
        return StudioCutoutLayerParameters(
            cornerRadius: radius,
            feather: StudioCutoutStyle.feather(picture: picture, canvas: layout.canvasSize),
            shadowAlpha: StudioCutoutStyle.shadowAlpha * cutout
        )
    }

    /// The card corner nearest the camera's center.
    private func corner(for rect: CGRect) -> RecordingCameraLayout.Corner {
        let card = layout.cardRect
        switch (rect.midX < card.midX, rect.midY < card.midY) {
        case (true, true): return .topLeading
        case (false, true): return .topTrailing
        case (true, false): return .bottomLeading
        case (false, false): return .bottomTrailing
        }
    }

    private var dragGesture: some Gesture {
        // Global coordinates: the camera moves under the pointer, so local
        // translations would chase their own updates.
        DragGesture(coordinateSpace: .global)
            .updating($dragOffset) { value, offset, _ in offset = value.translation }
            .onEnded { value in
                let dropped = layout.bubbleRect.offsetBy(dx: value.translation.width, dy: value.translation.height)
                onDrop(dropped, corner(for: dropped))
            }
    }
}

/// The canvas when `clips`; otherwise far past it, so a corner camera
/// dragged over the edge still shows whole. One shape either way keeps the
/// camera's player layer in place when a cutout comes and goes.
private struct StudioCanvasClip: Shape {
    var clips: Bool

    func path(in rect: CGRect) -> Path {
        Path(clips ? rect : rect.insetBy(dx: -100_000, dy: -100_000))
    }
}

private extension ViewportFrame {
    func blended(to other: ViewportFrame, _ t: CGFloat) -> ViewportFrame {
        ViewportFrame(
            magnification: magnification + (other.magnification - magnification) * Double(t),
            anchor: CGPoint(
                x: anchor.x + (other.anchor.x - anchor.x) * t,
                y: anchor.y + (other.anchor.y - anchor.y) * t
            )
        )
    }
}

/// Renders an AnnotationBackgroundStyle as a live SwiftUI layer.
struct StudioBackgroundView: View {
    let style: AnnotationBackgroundStyle

    var body: some View {
        switch style {
        case .none:
            Color(white: 0.04)
        case .solid(let color):
            color.color
        case .gradient(let gradient):
            LinearGradient(
                colors: gradient.colors.map(\.color),
                startPoint: gradient.startPoint,
                endPoint: gradient.endPoint
            )
        case .customWallpaper(let wallpaper):
            StudioWallpaperView(url: wallpaper.url)
        }
    }
}

/// A wallpaper at the size a Retina canvas needs, decoded off the main
/// actor. The last one stays until the next is ready, so changing it never
/// shows a blank canvas.
private struct StudioWallpaperView: View {
    let url: URL

    @State private var image: CGImage?
    @State private var lease = AnnotationWallpaperPreviewCache.beginUse()

    private static let maximumPixelSize: CGFloat = 2880

    var body: some View {
        // The color sizes the view; the picture only covers it.
        Color(white: 0.04)
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                }
            }
            .clipped()
            .task(id: url) {
                let loaded = await AnnotationWallpaperPreviewCache.shared.image(
                    for: url, maxPixelSize: Self.maximumPixelSize
                )
                guard !Task.isCancelled else { return }
                image = loaded
            }
    }
}

/// The Script pane opening from the window's leading edge. Its width is laid
/// out afresh on every frame of the animation rather than interpolated at
/// render time: the preview's player is an AppKit layer, which SwiftUI would
/// otherwise move straight to its final frame while the canvas around it is
/// still on its way, leaving a dark band beside the video for a moment.
struct StudioScriptPaneReveal<Pane: View>: View, Animatable {
    var progress: CGFloat
    /// Room between the window's edge and the pane.
    var margin: CGFloat = 0
    @ViewBuilder let pane: () -> Pane

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        if progress > 0.001 {
            pane()
                .frame(width: (StudioScriptPaneMetrics.width + margin) * progress, alignment: .trailing)
                .clipped()
        }
    }
}

/// AVPlayerLayer host for the preview canvas.
private struct StudioPlayerLayerView: NSViewRepresentable {
    let player: AVPlayer
    let gravity: AVLayerVideoGravity
    /// Hands over the view, for an owner that swaps the player's item.
    var onMake: ((StudioPlayerContainerView) -> Void)?

    func makeNSView(context: Context) -> StudioPlayerContainerView {
        let view = StudioPlayerContainerView()
        onMake?(view)
        view.playerLayer.player = player
        view.playerLayer.videoGravity = gravity
        return view
    }

    func updateNSView(_ nsView: StudioPlayerContainerView, context: Context) {
        if nsView.playerLayer.player !== player {
            nsView.playerLayer.player = player
        }
        nsView.playerLayer.videoGravity = gravity
    }
}

final class StudioPlayerContainerView: NSView {
    let playerLayer = AVPlayerLayer()
    /// The last picture, over the player while it loads its next item.
    private let heldLayer = CALayer()
    private var holdTask: Task<Void, Never>?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer = CALayer()
        // No backing colour under the video. The card's rounded clip can be
        // applied to the backing and the video separately, and two
        // antialiased edges on one curve leave a dark line along it.
        playerLayer.backgroundColor = nil
        playerLayer.frame = bounds
        layer?.addSublayer(playerLayer)
        heldLayer.isHidden = true
        layer?.addSublayer(heldLayer)
    }

    /// Keeps the picture up through a change of player item. Every edit to
    /// the cut or its sound is a new item, and a player layer shows nothing
    /// from the moment it gets one until that item's first frame is ready:
    /// without this, turning on a sound blinks the video.
    func holdPicture() {
        // None while a hold is already up for an item that never got to
        // show: the picture held then is still the right one.
        if let buffer = playerLayer.displayedPixelBuffer() {
            var picture: CGImage?
            VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &picture)
            if let picture { setHeldPicture(picture) }
        }
        guard heldLayer.contents != nil else { return }
        holdTask?.cancel()
        holdTask = Task { [weak self] in
            // Never longer than a second, should the item fail to load.
            for _ in 0..<120 {
                try? await Task.sleep(for: .milliseconds(8))
                guard let self, !Task.isCancelled else { return }
                if self.isShowingPlayerItem { break }
            }
            self?.setHeldPicture(nil)
        }
    }

    private var isShowingPlayerItem: Bool {
        playerLayer.player?.currentItem?.status == .readyToPlay && playerLayer.isReadyForDisplay
    }

    private func setHeldPicture(_ picture: CGImage?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        heldLayer.contents = picture
        heldLayer.isHidden = picture == nil
        CATransaction.commit()
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        heldLayer.frame = bounds
        CATransaction.commit()
    }
}
