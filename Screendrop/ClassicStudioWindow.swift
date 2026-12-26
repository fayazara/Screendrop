//
//  ClassicStudioWindow.swift
//  Screendrop
//
//  The Studio layout from before `StudioWorkspace`: the canvas on a grey
//  workspace, a timeline dock with its own toolbar, and the inspector in a
//  sidebar. It is what opens unless New Studio is on in Settings >
//  Experimental. The model, the composited picture, the lanes and the Script
//  pane are the same ones the new layout uses.
//

import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

struct ClassicRecordingStudioContent: View {
    @Bindable var model: RecordingStudioModel
    @State private var isInspectorPresented = true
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
                    StudioScriptPaneReveal(progress: showsScript ? 1 : 0) {
                        StudioScriptPane(model: model) {
                            withAnimation(.panelIfAllowed) { isScriptOpen = false }
                        }
                        .frame(width: StudioScriptPaneMetrics.width)
                        .background(InspectorControlPalette.groupedBackground)
                        .overlay(alignment: .trailing) {
                            Rectangle()
                                .fill(Palette.hairline)
                                .frame(width: 1)
                        }
                    }
                    stage
                }
                .motion(.panel, value: showsScript)
                .onChange(of: showsScript) { _, shown in
                    if shown { keepsScriptOpen = true }
                }
                ClassicStudioTimelineDock(model: model)
            }
        }
        .frame(minWidth: 980, minHeight: 720)
        .toolbarBackgroundVisibility(.visible, for: .windowToolbar)
        .inspector(isPresented: $isInspectorPresented) {
            ClassicStudioInspector(model: model)
        }
        .toolbar {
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
                    model.beginVideoCrop()
                } label: {
                    Label("Crop", systemImage: "crop")
                        .labelStyle(.titleAndIcon)
                }
                .disabled(!model.isLoaded || model.isCroppingVideo || model.exportState.isExporting)
                .help("Crop the video (C)")

                SocialPreviewButton(action: showSocialPreview)
                    .disabled(!model.isLoaded || model.isCroppingVideo || model.exportState.isExporting)

                if model.isProject {
                    saveButton
                }

                Button {
                    withAnimation(.panelIfAllowed) {
                        isInspectorPresented.toggle()
                    }
                } label: {
                    Image(systemName: "sidebar.right")
                }
                .help(isInspectorPresented ? "Hide Inspector" : "Show Inspector")
            }
        }
        .onAppear { model.keepsRangeThroughSelection = true }
        .navigationTitle(windowTitle)
        .navigationSubtitle(windowSubtitle)
        .onWindowChange { window in
            guard let window else {
                closeGuard.detach()
                return
            }
            configureCloseGuard()
            closeGuard.attach(to: window)
            closeGuard.refreshDocumentEdited()
        }
        .onChange(of: model.hasUnsavedChanges) {
            closeGuard.refreshDocumentEdited()
        }
        .onDeleteCommand {
            withAnimation(.morphIfAllowed) {
                if let textID = model.selectedTextID {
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

    /// The workspace with the canvas, plus the floating glass that belongs
    /// to it: the crop bar while cropping, and the Share/Export actions while
    /// the inspector that normally holds them is hidden. Either one reserves
    /// a strip under the canvas so it never covers the picture.
    private var stage: some View {
        ClassicStudioCanvas(model: model, restingReserve: isInspectorPresented ? 0 : 72, cropReserve: 72)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(AnnotationEditorWorkspaceBackground(fill: InspectorControlPalette.groupedBackground))
            .overlay(alignment: .bottom) {
                // Its own animation: the picture moves by itself (StudioCropMove).
                ZStack {
                    if let crop = model.videoCrop {
                        GlassCropBar(
                            session: crop,
                            onCancel: model.cancelVideoCrop,
                            onApply: model.applyVideoCrop
                        )
                        .padding(.bottom, 18)
                        .transition(.rise)
                    }
                }
                .motion(.morph, value: model.isCroppingVideo)
            }
            .overlay(alignment: .bottomTrailing) {
                if !isInspectorPresented, !model.isCroppingVideo {
                    StudioActionFooter(model: model, showsStatus: false)
                        .frame(width: 300)
                        .padding(.trailing, 6)
                        .transition(.rise)
                }
            }
            .motion(.panel, value: isInspectorPresented)
    }

    /// A recording with narration to transcribe, or a transcript already.
    private var hasScript: Bool {
        model.isLoaded && (model.canTranscribe || model.hasSubtitles)
    }

    private var showsScript: Bool {
        isScriptOpen && hasScript && (model.hasSubtitles || keepsScriptOpen)
    }

    /// Previews the frame under the playhead. The window asks again whenever
    /// it comes forward, so the model is held weakly.
    private func showSocialPreview() {
        model.pause()
        SocialPreviewWindowController.show(key: model.sessionURL) { [weak model] in
            guard let model else { return nil }
            let image = try await model.previewStill()
            return SocialPreviewMedia(
                image: image,
                kind: .video(duration: model.duration),
                title: SocialPreviewMedia.title(fileName: model.projectDisplayName)
            )
        }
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

private struct ClassicStudioCanvas: View {
    @Bindable var model: RecordingStudioModel
    /// Height kept clear under the canvas for floating stage chrome.
    var restingReserve: CGFloat = 0
    /// The same while cropping, for the crop bar.
    var cropReserve: CGFloat = 0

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
            // Where the canvas goes, while cropping or not.
            let canvasFrame = { (cropping: Bool) -> CGRect in
                let bottomReserve = cropping ? cropReserve : restingReserve
                let size = Self.aspectFit(model.previewCanvasSize(cropping: cropping), into: CGSize(
                    width: max(proxy.size.width - 68, 100),
                    height: max(proxy.size.height - 56 - bottomReserve, 100)
                ))
                return CGRect(
                    x: (proxy.size.width - size.width) / 2,
                    y: (proxy.size.height - bottomReserve - size.height) / 2,
                    width: size.width, height: size.height
                )
            }
            let frame = canvasFrame(model.isCroppingVideo)
            let canvasSize = frame.size

            ZStack(alignment: .topLeading) {
                StudioCanvasComposition(
                    model: model,
                    canvasSize: canvasSize,
                    isEditingVideoCrop: model.isCroppingVideo,
                    usesClassicZoomTarget: true
                )
                // Clicking the picture plays or pauses, like a player.
                // The camera bubble and zoom target keep their own drags.
                .contentShape(Rectangle())
                .gesture(
                    TapGesture().onEnded(togglePlayback),
                    including: model.isCroppingVideo ? .subviews : .all
                )

                if !model.isCroppingVideo, let skimTime {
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
            // Outside the canvas's clip, so handles on its very edge show whole.
            .overlay(alignment: .topLeading) {
                if let crop = model.videoCrop {
                    VideoCropOverlay(
                        model: model,
                        session: crop,
                        canvasSize: canvasSize,
                        videoFrame: RecordingStudioLayout.cropping(model, canvasSize: canvasSize).cardRect
                    )
                    .transition(.identity)
                }
            }
            .coordinateSpace(name: VideoCropOverlay.coordinateSpaceName)
            .modifier(StudioCropMove(model: model, canvasFrame: canvasFrame))
            .position(x: frame.midX, y: frame.midY)
        }
        // On its way into crop mode a zoomed picture can be larger than the stage.
        .clipped()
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

/// Where the selected zoom will look, drawn over the unzoomed frame with
/// everything outside it dimmed. Fixed zooms can be dragged to re-aim them;
/// pointer and smart zooms follow the pointer, so their target is shown at
/// the pointer's position under the playhead and can't be moved.
struct ClassicStudioZoomTargetOverlay: View {
    @Bindable var model: RecordingStudioModel
    let cue: ZoomCue
    let layout: RecordingStudioLayout
    let canvasSize: CGSize

    @State private var dragStartPoint: CGPoint?
    /// Falls back by itself when the system cancels the drag, which then
    /// closes the edit.
    @GestureState private var isPressed = false
    @State private var isHovering = false

    private var isMovable: Bool {
        cue.anchorMode == .pinnedAnchor
    }

    private var target: CGPoint {
        if isMovable { return cue.pinnedPoint }
        return model.pointerLocation(at: model.displayTime) ?? CGPoint(x: 0.5, y: 0.5)
    }

    var body: some View {
        let card = layout.cardRect
        let content = layout.contentFillSize
        let magnification = max(CGFloat(cue.zoom), 1)
        let size = CGSize(width: card.width / magnification, height: card.height / magnification)
        let center = CGPoint(
            x: card.midX + content.width * (target.x - 0.5),
            y: card.midY + content.height * (target.y - 0.5)
        )
        let rect = CGRect(
            x: min(max(center.x - size.width / 2, card.minX), card.maxX - size.width),
            y: min(max(center.y - size.height / 2, card.minY), card.maxY - size.height),
            width: size.width,
            height: size.height
        )
        let isActive = isHovering || dragStartPoint != nil

        ZStack(alignment: .topLeading) {
            Path { path in
                path.addRoundedRect(
                    in: card,
                    cornerSize: CGSize(width: layout.cardCornerRadius, height: layout.cardCornerRadius),
                    style: .continuous
                )
                path.addRect(rect)
            }
            .fill(Color.black.opacity(0.38), style: FillStyle(eoFill: true))
            .allowsHitTesting(false)

            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(
                    Color.white.opacity(isActive ? 1 : 0.9),
                    style: StrokeStyle(lineWidth: isActive ? 2.5 : 2, dash: isMovable ? [] : [6, 4])
                )
                .background(Color.white.opacity(0.001))
                .shadow(color: .black.opacity(0.35), radius: 2)
                .overlay(alignment: .topLeading) {
                    StudioCanvasBadge(
                        text: isMovable
                            ? InspectorValueFormat.magnification(fractionDigits: 1).displayString(for: magnification)
                            : "Follows pointer"
                    )
                    .padding(6)
                    .allowsHitTesting(false)
                }
                .frame(width: rect.width, height: rect.height)
                .contentShape(Rectangle())
                .onHover { isHovering = $0 && isMovable }
                .pointerStyle(isMovable ? (dragStartPoint == nil ? PointerStyle.grabIdle : .grabActive) : nil)
                .onTapGesture {}
                .gesture(moveGesture(contentSize: content), including: isMovable ? .all : .none)
                .help(isMovable ? "Drag to aim this zoom" : "Switch Camera Focus to Fixed to aim this zoom by hand")
                .offset(x: rect.minX, y: rect.minY)
        }
        .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
        .onChange(of: isPressed) { _, pressed in
            if !pressed { finish() }
        }
        .onDisappear(perform: finish)
    }

    private func moveGesture(contentSize: CGSize) -> some Gesture {
        // Global coordinates: the target moves under the pointer, so local
        // translations would chase their own updates.
        DragGesture(coordinateSpace: .global)
            .updating($isPressed) { _, pressed, _ in pressed = true }
            .onChanged { value in
                if dragStartPoint == nil {
                    dragStartPoint = cue.pinnedPoint
                    model.beginZoomCueEdit()
                }
                guard let start = dragStartPoint,
                      contentSize.width > 0,
                      contentSize.height > 0 else { return }
                var updated = cue
                updated.pinnedPoint = CGPoint(
                    x: min(max(start.x + value.translation.width / contentSize.width, 0), 1),
                    y: min(max(start.y + value.translation.height / contentSize.height, 0), 1)
                )
                model.updateZoomCue(updated)
            }
            .onEnded { _ in finish() }
    }

    private func finish() {
        guard dragStartPoint != nil else { return }
        dragStartPoint = nil
        model.endZoomCueEdit(actionName: "Aim Zoom")
    }
}
