//
//  RecordingStudioInspector.swift
//  Screendrop
//
//  The Studio inspector is one short list: saved styles, the canvas shape,
//  the frame around the video, each feature as a section whose switch
//  folds its few controls away, and the sound. Something selected on the
//  timeline gets a page of its own, with a back link to the list; the
//  transcript has the Script pane beside the preview. Pages swap in place
//  with no transition. Export and Share stay pinned below.
//

import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

private extension ZoomAnchorMode {
    var inspectorTitle: String {
        switch self {
        case .pointerAnchor: "Pointer"
        case .smartAnchor: "Smart"
        case .pinnedAnchor: "Fixed"
        }
    }
}

/// What the inspector is showing, so the scroll position starts over when
/// it changes.
private enum StudioInspectorContent: Hashable {
    case look
    case zoom(UUID)
    case layout(UUID)
    case text(UUID)
    case redaction(UUID)
    case image(UUID)
    case audio(UUID)
}

struct StudioInspector: View {
    @Bindable var model: RecordingStudioModel
    @State private var wallpaperStore = AnnotationWallpaperStore.shared
    @State private var stylePresetStore = RecordingStudioStylePresetStore.shared
    @State private var isAudioExportOptionsPresented = false

    private enum SectionID: String {
        case frame, camera, zoom, cursor, keystrokes, captions, speedBadge, sounds, audio, clip
    }

    /// Open cards, kept across projects and launches. Comma-separated
    /// section names; a first run opens only Frame, so the list starts as
    /// one set of controls and a column of summaries.
    @AppStorage("StudioInspectorOpenCards") private var openSectionNames = SectionID.frame.rawValue
    @AppStorage(StudioScriptPaneMetrics.openKey) private var isScriptPaneOpen = false
    @Environment(\.colorScheme) private var colorScheme

    /// Cards (rounded groups on a recessed panel, one full-width row per
    /// control) or the plain list: bare section headers on the panel, with
    /// related fields paired two to a row. Settings → Experimental.
    @AppStorage(ScreendropPreferences.studioCardInspectorKey) private var usesCards = false

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
                switch content {
                case .look:
                    lookPage
                case .zoom:
                    if let cue = model.selectedCue {
                        selectedZoomPage(for: cue)
                    }
                case .layout:
                    if let cue = model.selectedLayoutCue {
                        selectedLayoutPage(for: cue)
                    }
                case .text:
                    if let text = model.selectedText {
                        selectedTextPage(for: text)
                    }
                case .redaction:
                    if let redaction = model.selectedRedaction {
                        selectedRedactionPage(for: redaction)
                    }
                case .image:
                    if let image = model.selectedImage {
                        selectedImagePage(for: image)
                    }
                case .audio:
                    if let clip = model.selectedAudioClip {
                        selectedAudioPage(for: clip)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(.top, usesCards ? InspectorCardMetrics.margin : 0)
            .padding(.bottom, 12)
            .environment(\.inspectorUsesCards, usesCards)
            .environment(\.inspectorUsesListHeaders, !usesCards)
        }
        // Each page opens at its top.
        .id(content)
        .scrollContentBackground(.hidden)
        // A hard edge under the toolbar: with a soft one, a section scrolled
        // up under the Crop and Save buttons looked like it sat beneath them.
        .scrollEdgeEffectStyle(.hard, for: .top)
        // And a hard edge above the footer, closed with a hairline: a
        // control faded out halfway looked cut off rather than scrolled.
        .scrollEdgeEffectStyle(.hard, for: .bottom)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // Backed like the panel, so the list never shows through the
            // buttons as it scrolls.
            StudioActionFooter(model: model)
                .background(sidebarBackground)
                .overlay(alignment: .top) {
                    Rectangle()
                        .fill(Palette.hairline)
                        .frame(height: 1)
                        .allowsHitTesting(false)
                }
        }
        .background(sidebarBackground)
        .inspectorColumnWidth(
            min: InspectorMetrics.columnMinWidth,
            ideal: InspectorMetrics.columnIdealWidth,
            max: InspectorMetrics.columnMaxWidth
        )
        .frame(
            minWidth: InspectorMetrics.columnMinWidth,
            maxWidth: .infinity,
            maxHeight: .infinity,
            alignment: .topLeading
        )
        .task {
            await wallpaperStore.reload()
        }
    }

    /// A selected zoom wins: clicking one is always a request to edit it.
    private var content: StudioInspectorContent {
        if let cue = model.selectedCue { return .zoom(cue.id) }
        if let cue = model.selectedLayoutCue { return .layout(cue.id) }
        if let text = model.selectedText { return .text(text.id) }
        if let redaction = model.selectedRedaction { return .redaction(redaction.id) }
        if let image = model.selectedImage { return .image(image.id) }
        if let clip = model.selectedAudioClip { return .audio(clip.id) }
        return .look
    }

    private var hasCaptions: Bool {
        model.canTranscribe || model.hasSubtitles
    }

    // MARK: Look

    /// One list of cards, ordered by what they touch: the canvas and frame,
    /// how the camera moves, the pointer, text over the video, sound, and
    /// the clip under the playhead. A folded card is one line with a
    /// summary; a feature that is off is one line with its switch.
    @ViewBuilder
    private var lookPage: some View {
        VStack(alignment: .leading, spacing: usesCards ? InspectorCardMetrics.spacing : 0) {
            canvasSection
            frameSection
            if model.hasCameraVideo {
                cameraSection
            }

            zoomSection

            if model.pointerIsSynthesized {
                cursorSection
            }

            if model.hasKeystrokes { keystrokesSection }
            if hasCaptions { captionsSection }
            audioSection
            if model.hasTypingForSounds || model.hasClicksForSounds {
                inputSoundsSection
            }

            // Always the selected clip, or the one under the playhead, so the
            // card never comes and goes - the clip lane selects on every
            // scrub, and a card appearing would shove the list about.
            if let clip = shownClip {
                clipSection(for: clip)
            }

            // Only offered once some clip actually plays faster than
            // recorded, and below the Clip card: it comes and goes as a
            // speed is picked there, and must not shove that card about.
            if model.hasSpedUpClips { speedBadgeSection }
        }
        // The canvas glides to a new shape, but the panel answers at once:
        // the Fit/Fill row is simply there, and nothing below it drifts for
        // the length of the canvas move.
        .transaction { transaction in
            if transaction.animation == .canvasMove { transaction.animation = nil }
        }
    }

    /// The saved look and the canvas shape. Always open: it is two rows.
    @ViewBuilder
    private var canvasSection: some View {
        if usesCards {
            InspectorSection("Canvas") {
                VStack(alignment: .leading, spacing: InspectorMetrics.rowSpacing) {
                    RecordingStudioStyleStrip(model: model, presetStore: stylePresetStore)
                    canvasControls
                }
            }
        } else {
            // Heads the list without a title, as the look it sets is the
            // first thing the panel is about.
            VStack(alignment: .leading, spacing: InspectorMetrics.rowSpacing) {
                RecordingStudioStyleStrip(model: model, presetStore: stylePresetStore)
                canvasControls
            }
            .padding(.horizontal, InspectorMetrics.horizontalPadding)
            .padding(.top, 12)
            .padding(.bottom, 2)
        }
    }

    private var frameSection: some View {
        InspectorSection(
            "Frame",
            summary: frameSummary,
            isExpanded: expansion(.frame),
            accessory: {
                if !usesDefaultLayout {
                    InspectorResetButton(help: "Reset padding, corners and shadow") {
                        withAnimation(.morphIfAllowed) {
                            model.style.padding = 0.06
                            model.style.cornerRadius = 0.02
                            model.style.shadow = 0.45
                        }
                    }
                    .transition(.blurPop)
                }
            }
        ) {
            VStack(alignment: .leading, spacing: InspectorMetrics.rowSpacing) {
                InspectorBackgroundRow(
                    style: $model.style.background,
                    wallpaperStore: wallpaperStore,
                    onPickWallpaper: pickWallpaper,
                    onPreview: { model.previewBackground($0, isHovering: $1) },
                    onEndPreview: { model.previewBackground = nil }
                )
                frameControls
            }
        }
    }

    private var cameraSection: some View {
        InspectorSection(
            "Camera",
            summary: model.style.camera.isVisible ? cameraSummary : nil,
            isOn: $model.style.camera.isVisible,
            toggleTitle: "Show camera",
            isExpanded: expansion(.camera)
        ) {
            cameraControls
        }
    }

    private var zoomSection: some View {
        InspectorSection(
            "Zoom",
            summary: model.zoomEnabled ? zoomSummary : nil,
            isOn: $model.zoomEnabled,
            toggleTitle: "Enable zooms",
            isExpanded: expansion(.zoom)
        ) {
            zoomControls
        }
    }

    private var cursorSection: some View {
        InspectorSection(
            "Cursor",
            summary: model.style.hidesCursor ? nil : cursorSummary,
            isOn: Binding(
                get: { !model.style.hidesCursor },
                set: { model.style.hidesCursor = !$0 }
            ),
            toggleTitle: "Show mouse pointer",
            isExpanded: expansion(.cursor),
            accessory: {
                if model.style.cursorScale != RecordingStudioStyle.defaultCursorScale,
                   !model.style.hidesCursor {
                    InspectorResetButton(help: "Reset cursor size") {
                        withAnimation(.morphIfAllowed) {
                            model.style.cursorScale = RecordingStudioStyle.defaultCursorScale
                        }
                    }
                    .transition(.blurPop)
                }
            }
        ) {
            cursorControls
        }
    }

    private var keystrokesSection: some View {
        InspectorSection(
            "Keystrokes",
            summary: model.showsKeystrokes ? model.keystrokePlacement.positionTitle : nil,
            isOn: $model.showsKeystrokes,
            toggleTitle: "Show keystrokes",
            isExpanded: expansion(.keystrokes)
        ) {
            keystrokeControls
        }
    }

    private var inputSoundsSection: some View {
        InspectorSection(
            "Typing & Clicks",
            summary: inputSoundsSummary,
            isOn: Binding(
                get: { model.inputSounds.isEnabled },
                set: { isOn in
                    var settings = model.inputSounds
                    settings.typing = isOn && model.hasTypingForSounds
                    settings.clicks = isOn && model.hasClicksForSounds
                    model.inputSounds = settings
                }
            ),
            toggleTitle: "Play typing and click sounds",
            isExpanded: expansion(.sounds)
        ) {
            inputSoundControls
        }
    }

    private var speedBadgeSection: some View {
        InspectorSection(
            "Speed Badge",
            summary: model.showsSpeedBadge ? model.speedBadgePlacement.positionTitle : nil,
            isOn: $model.showsSpeedBadge,
            toggleTitle: "Show speed badge",
            isExpanded: expansion(.speedBadge)
        ) {
            speedBadgeControls
        }
        .transition(AnyTransition(.blurReplace).combined(with: .opacity))
    }

    private func clipSection(for clip: RecordingClipSegment) -> some View {
        InspectorSection(
            "Clip",
            summary: clipSummary(for: clip),
            isExpanded: expansion(.clip),
            accessory: {
                if model.canDeleteSelectedClip, model.selectedClipID == clip.id {
                    InspectorIconButton(systemName: "trash", help: "Delete Clip") {
                        withAnimation(.morphIfAllowed) { model.deleteSelectedClip() }
                    }
                    .transition(.blurPop)
                }
            }
        ) {
            clipControls(for: clip)
        }
    }

    /// Captions in the list are a status and a way in: the editor itself
    /// needs the whole panel.
    private var captionsSection: some View {
        InspectorSection(
            "Captions",
            summary: captionsToggle?.wrappedValue == false ? nil : captionsSummary,
            isOn: captionsToggle,
            toggleTitle: "Show subtitles",
            isExpanded: expansion(.captions),
            accessory: {
                if model.transcriptionState.isTranscribing {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: 24, height: 24)
                        .transition(.blurPop)
                }
            }
        ) {
            switch model.transcriptionState {
            case .transcribing:
                InspectorHint("Transcribing narration on this Mac…")
            case .failed(let failure):
                VStack(alignment: .leading, spacing: InspectorMetrics.rowSpacing) {
                    StudioTranscriptionNotice(failure: failure)
                    if failure.canRetry {
                        InspectorActionButton("Try Again", systemImage: "arrow.clockwise") {
                            model.transcribe()
                        }
                    }
                }
            case .idle:
                if model.hasSubtitles {
                    VStack(alignment: .leading, spacing: InspectorMetrics.rowSpacing) {
                        captionControls
                        InspectorActionButton("Edit Script", systemImage: "text.quote") {
                            withAnimation(.panelIfAllowed) { isScriptPaneOpen = true }
                        }
                        .help("Fix the words, or cut the video by its transcript, in the Script beside the preview")
                    }
                } else {
                    InspectorActionButton("Transcribe Narration", systemImage: "waveform") {
                        withAnimation(.morphIfAllowed) { model.transcribe() }
                    }
                    .help("Turn your microphone narration into subtitles, transcribed on this Mac")
                }
            }
        }
    }

    private var captionsSummary: String? {
        switch model.transcriptionState {
        case .transcribing: return "Transcribing…"
        case .failed(let failure): return failure.summary
        case .idle:
            return model.hasSubtitles
                ? "\(model.subtitleCues.count) Line\(model.subtitleCues.count == 1 ? "" : "s")"
                : "Transcribe"
        }
    }

    /// Captions have a switch only once there is something to show.
    private var captionsToggle: Binding<Bool>? {
        guard model.hasSubtitles, case .idle = model.transcriptionState else { return nil }
        return $model.showsSubtitles
    }

    // MARK: Folding

    private var openSections: Set<String> {
        Set(openSectionNames.split(separator: ",").map(String.init))
    }

    /// Whether a card is open; each folds on its own and stays as left.
    private func expansion(_ section: SectionID) -> Binding<Bool> {
        Binding(
            get: { openSections.contains(section.rawValue) },
            set: { isOpen in
                var open = openSections
                if isOpen { open.insert(section.rawValue) } else { open.remove(section.rawValue) }
                openSectionNames = open.sorted().joined(separator: ",")
            }
        )
    }

    private var frameSummary: String {
        let background = (model.previewBackground ?? model.style.background).displayTitle
        let padding = InspectorValueFormat.percent().displayString(for: model.style.padding)
        return "\(background) · \(padding)"
    }

    /// The default layout's name and where it puts the camera.
    private var cameraSummary: String {
        let layout = model.style.camera.layout
        return switch layout.kind {
        case .pictureInPicture: "\(layout.title) · \(layout.corner.title)"
        case .cutout: "\(layout.title) · \(layout.placement.title)"
        case .screen, .camera, .split: layout.title
        }
    }

    private var zoomSummary: String {
        let count = model.zoomTimelineBlocks.count
        return count == 0 ? "None yet" : count == 1 ? "1 zoom" : "\(count) zooms"
    }

    private var cursorSummary: String {
        let size = InspectorValueFormat.magnification(fractionDigits: 1).displayString(for: model.style.cursorScale)
        return model.canShowPressEffects && model.showsClickEffects ? "\(size) · Clicks" : size
    }

    private var inputSoundsSummary: String? {
        let settings = model.inputSounds
        let parts = [
            settings.typing ? settings.keyboard.title : nil,
            settings.clicks ? settings.mouse.title : nil,
        ].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var audioSummary: String? {
        if let replacement = model.replacementAudio { return replacement.displayName }
        guard model.hasAudio else { return nil }
        return InspectorValueFormat.percent().displayString(for: model.audioVolume)
    }

    /// The selected clip, or else the one under the playhead.
    private var shownClip: RecordingClipSegment? {
        if let selected = model.selectedClip { return selected }
        // Not `currentTime`: reading it here would redraw the whole
        // inspector on every playback tick.
        guard let playheadClipID = model.playheadClipID else {
            return model.clipTimeline.segments.first
        }
        return model.clipTimeline.segments.first { $0.id == playheadClipID }
    }

    private func clipSummary(for clip: RecordingClipSegment) -> String {
        let segments = model.clipTimeline.segments
        let speed = RecordingClipSegment.speedTitle(clip.speed)
        let sound = clip.isMuted ? "Muted" : InspectorValueFormat.percent().displayString(for: CGFloat(clip.volume))
        let settings = model.hasAudio ? "\(speed) · \(sound)" : speed
        guard segments.count > 1, let index = segments.firstIndex(where: { $0.id == clip.id }) else {
            return settings
        }
        let location = model.selectedClipID == nil ? "At playhead" : "\(index + 1) of \(segments.count)"
        return "\(location) · \(settings)"
    }

    // MARK: Pages

    /// The top of every page: a way back, the page's title, and its switch.
    private func pageHeader<Accessory: View>(
        _ title: String,
        systemImage: String,
        backTitle: String = "Look",
        isOn: Binding<Bool>? = nil,
        toggleTitle: String = "",
        onBack: @escaping () -> Void,
        @ViewBuilder accessory: () -> Accessory = { EmptyView() }
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Button(action: onBack) {
                    HStack(spacing: 3) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 10, weight: .semibold))
                        Text(backTitle)
                            .font(.inspectorValue)
                    }
                    .foregroundStyle(Palette.secondaryLabel)
                    .frame(height: 24)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Back to \(backTitle)")
                // Escape belongs to the crop bar while cropping.
                .keyboardShortcut(model.isCroppingVideo ? nil : .cancelAction)

                Spacer(minLength: 0)

                accessory()
            }

            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.label)
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.label)
                Spacer(minLength: 0)
                if let isOn {
                    InspectorToggle(
                        toggleTitle.isEmpty ? title : toggleTitle,
                        isOn: Binding(
                            get: { isOn.wrappedValue },
                            set: { value in
                                withAnimation(.foldIfAllowed) { isOn.wrappedValue = value }
                            }
                        ),
                        size: .regular
                    )
                }
            }
        }
        .padding(.horizontal, usesCards ? InspectorCardMetrics.margin + 2 : InspectorMetrics.horizontalPadding)
        .padding(.top, usesCards ? 0 : 10)
        .padding(.bottom, 4)
    }

    /// A page's controls. A feature that is switched off keeps its controls
    /// on show, dimmed, so the page still says what turning it on would do.
    @ViewBuilder
    private func pageBody<Content: View>(
        isActive: Bool = true,
        @ViewBuilder content: () -> Content
    ) -> some View {
        if usesCards {
            content()
                .padding(InspectorCardMetrics.inset)
                .frame(maxWidth: .infinity, alignment: .leading)
                .disabled(!isActive)
                .opacity(isActive ? 1 : 0.45)
                .inspectorCard()
                .padding(.top, 6)
        } else {
            content()
                .padding(.horizontal, InspectorMetrics.horizontalPadding)
                .padding(.top, InspectorMetrics.headerSpacing)
                .frame(maxWidth: .infinity, alignment: .leading)
                .disabled(!isActive)
                .opacity(isActive ? 1 : 0.45)
        }
    }

    private var audioSection: some View {
        InspectorSection(
            "Audio",
            summary: audioSummary,
            isExpanded: expansion(.audio),
            accessory: {
                if model.replacementAudio != nil {
                    Group {
                        if model.hasRecordedAudio {
                            InspectorResetButton(help: "Use the recorded audio again") {
                                withAnimation(.morphIfAllowed) { model.removeReplacementAudio() }
                            }
                        } else {
                            InspectorClearButton(help: "Remove this audio") {
                                withAnimation(.morphIfAllowed) { model.removeReplacementAudio() }
                            }
                        }
                    }
                    .transition(.blurPop)
                }
            }
        ) {
            audioControls
        }
    }

    // MARK: Style

    private var canvasControls: some View {
        VStack(alignment: .leading, spacing: InspectorMetrics.rowSpacing) {
            InspectorSegmented(
                options: ExportAspectPreset.allCases,
                isSelected: { $0 == model.exportAspect },
                onTap: { aspect in
                    withAnimation(.canvasMoveIfAllowed) { model.exportAspect = aspect }
                },
                label: { preset in
                    Text(preset.title)
                        .font(.inspectorSegment)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .help(preset.help)
                }
            )

            if model.exportAspect != .original {
                InspectorSegmented(
                    options: ExportAspectContentMode.allCases,
                    isSelected: { $0 == model.exportAspectMode },
                    onTap: { mode in
                        withAnimation(.canvasMoveIfAllowed) { model.exportAspectMode = mode }
                    },
                    label: { mode in
                        Text(mode.title)
                            .font(.inspectorSegment)
                            .help(mode.help)
                    }
                )
            }
        }
    }

    private func pickWallpaper() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.title = "Choose Video Background Wallpaper"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            wallpaperStore.addRecentWallpaper(url)
            model.style.background = .customWallpaper(AnnotationCustomWallpaper(url: url))
        }
    }

    private var frameControls: some View {
        VStack(alignment: .leading, spacing: InspectorMetrics.rowSpacing) {
            // A pair stacks as two rows in a card, and a half field fills it.
            InspectorFieldPair {
                InspectorSlider("Padding", value: $model.style.padding, range: 0...0.18, format: .percent())
            } trailing: {
                InspectorSlider("Corners", value: $model.style.cornerRadius, range: 0...0.08, format: .percent())
            }
            InspectorHalfField {
                InspectorSlider("Shadow", value: $model.style.shadow, range: 0...1, format: .percent())
                    // The shadow falls on the background; with none there
                    // is nothing for it to fall on.
                    .disabled(model.style.background == .none)
                    .opacity(model.style.background == .none ? 0.4 : 1)
            }
        }
    }

    /// The default layout. Cues on the timeline's Layout lane switch to
    /// another one for part of the video.
    private var cameraControls: some View {
        VStack(alignment: .leading, spacing: InspectorMetrics.groupSpacing) {
            StudioCameraLayoutPicker(model: model, layout: model.style.camera.layout) { layout, isContinuous in
                if isContinuous {
                    model.style.camera.layout = layout
                } else {
                    withAnimation(.morphQuickIfAllowed) { model.style.camera.layout = layout }
                }
            }

            VStack(alignment: .leading, spacing: InspectorMetrics.groupLabelSpacing) {
                InspectorGroupLabel("Touch up")
                InspectorFieldPair {
                    InspectorSlider(
                        "Face light",
                        value: $model.style.camera.beauty.faceLight,
                        range: 0...1,
                        format: .percent()
                    )
                    .help("Brightens the face's shadows and midtones, like a soft light in front of you")
                } trailing: {
                    InspectorSlider(
                        "Smooth",
                        value: $model.style.camera.beauty.skinSmoothing,
                        range: 0...1,
                        format: .percent()
                    )
                    .help("Evens out skin and softens blemishes, keeping eyes, brows and lips sharp")
                }
            }
        }
    }

    // MARK: Layout cue

    private func selectedLayoutPage(for selected: RecordingCameraLayoutCue) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            pageHeader(
                "Layout",
                systemImage: selected.layout.systemImage,
                backTitle: "Look",
                onBack: {
                    model.selectedLayoutCueID = nil
                }
            ) {
                InspectorIconButton(systemName: "trash", help: "Remove Layout") {
                    withAnimation(.morphIfAllowed) { model.removeLayoutCue(id: selected.id) }
                }
            }

            pageBody(isActive: model.showsCameraLayer) {
                VStack(alignment: .leading, spacing: InspectorMetrics.rowSpacing) {
                    if !model.showsCameraLayer {
                        InspectorHint("The camera is turned off for this recording.")
                    }
                    StudioCameraLayoutPicker(model: model, layout: selected.layout) { layout, isContinuous in
                        var updated = selected
                        updated.layout = layout
                        if isContinuous {
                            model.resizeLayoutCue(updated)
                        } else {
                            model.updateLayoutCue(updated, actionName: "Change Layout")
                        }
                    }
                    InspectorHint("Morphs in at the start of this stretch and back to the default at its end.")
                }
            }
        }
    }

    // MARK: Text and pixelate

    private func selectedTextPage(for text: RecordingTextOverlay) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            pageHeader(
                "Text",
                systemImage: "textformat",
                backTitle: "Look",
                onBack: { model.selectedTextID = nil }
            ) {
                InspectorIconButton(systemName: "trash", help: "Remove Text") {
                    withAnimation(.morphIfAllowed) { model.removeText(id: text.id) }
                }
            }

            pageBody {
                StudioTextInspectorControls(model: model, text: text)
            }
        }
    }

    private func selectedRedactionPage(for redaction: RecordingRedaction) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            pageHeader(
                redaction.style.title,
                systemImage: redaction.style.systemImage,
                backTitle: "Look",
                onBack: { model.selectedRedactionID = nil }
            ) {
                InspectorIconButton(systemName: "trash", help: "Remove \(redaction.style.title)") {
                    withAnimation(.morphIfAllowed) { model.removeRedaction(id: redaction.id) }
                }
            }

            pageBody {
                StudioRedactionInspectorControls(model: model, redaction: redaction)
            }
        }
    }

    private func selectedImagePage(for image: RecordingImageOverlay) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            pageHeader(
                image.isAnimated ? "GIF" : "Image",
                systemImage: image.isAnimated ? "photo.stack" : "photo",
                backTitle: "Look",
                onBack: { model.selectedImageID = nil }
            ) {
                InspectorIconButton(systemName: "trash", help: "Remove Image") {
                    withAnimation(.morphIfAllowed) { model.removeImage(id: image.id) }
                }
            }

            pageBody {
                StudioImageInspectorControls(model: model, image: image)
            }
        }
    }

    private func selectedAudioPage(for clip: RecordingAudioClip) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            pageHeader(
                clip.displayName,
                systemImage: "music.note",
                backTitle: "Look",
                onBack: { model.selectedAudioClipID = nil }
            ) {
                InspectorIconButton(systemName: "trash", help: "Remove Audio") {
                    withAnimation(.morphIfAllowed) { model.removeAudioClip(id: clip.id) }
                }
            }

            pageBody {
                StudioAudioClipInspectorControls(model: model, clip: clip)
            }
        }
    }

    // MARK: Motion

    private var zoomControls: some View {
        let pressCount = model.recordedPressTimes.count
        return VStack(alignment: .leading, spacing: InspectorMetrics.rowSpacing) {
            HStack(spacing: InspectorMetrics.rowSpacing) {
                InspectorActionButton("Auto Zoom", systemImage: "pointer.arrow.rays") {
                    withAnimation(.morphIfAllowed) { model.resynthesizeZoomCues() }
                }
                .disabled(pressCount == 0)
                .help(
                    pressCount == 0
                        ? "No clicks were recorded"
                        : "Turn the \(pressCount == 1 ? "recorded click" : "\(pressCount) recorded clicks") into smooth camera moves"
                )

                InspectorActionButton("Add Zoom", systemImage: "plus.viewfinder") {
                    withAnimation(.morphIfAllowed) { model.addZoomCue(at: model.currentTime) }
                }
                .help("Add a zoom at the playhead, or drag across the zoom lane")
            }
        }
    }

    private var cursorSizeSlider: some View {
        InspectorSlider(
            "Size",
            value: $model.style.cursorScale,
            range: 1...4,
            format: .magnification(fractionDigits: 1)
        )
    }

    private var cursorControls: some View {
        VStack(alignment: .leading, spacing: InspectorMetrics.rowSpacing) {
            StudioCursorStylePicker(
                selection: $model.style.cursorStyle,
                inverted: model.style.invertsCursor
            )

            if let shape = model.style.cursorStyle.shape, !shape.isCircle {
                InspectorToggleRow("Invert colors", isOn: $model.style.invertsCursor)
            }

            if model.style.cursorStyle.shape?.isCircle != true {
                InspectorSegmented(
                    options: RecordingCursorTilt.allCases,
                    isSelected: { $0 == model.style.cursorTilt },
                    onTap: { model.style.cursorTilt = $0 },
                    label: { tilt in
                        Text(tilt.title)
                            .font(.inspectorSegment)
                            .help(tilt.help)
                    }
                )
            }

            InspectorToggleRow("Hide when still", isOn: $model.style.hidesIdleCursor)
                .help("Fade the pointer out after it rests for a few seconds")

            if model.hasTypingForSounds {
                InspectorToggleRow("Hide while typing", isOn: $model.style.hidesCursorWhileTyping)
                    .help("Fade the pointer out as you start typing, until it moves again")
            }

            if usesCards {
                cursorSizeSlider
                if model.canShowPressEffects {
                    InspectorToggleRow("Highlight clicks", isOn: $model.showsClickEffects)
                        .help("Highlight each click with a ring")
                }
            } else if model.canShowPressEffects {
                InspectorFieldPair {
                    cursorSizeSlider
                } trailing: {
                    InspectorSwitchField("Clicks", isOn: $model.showsClickEffects)
                        .help("Highlight each click with a ring")
                }
            } else {
                InspectorHalfField { cursorSizeSlider }
            }
        }
    }

    // MARK: Selection

    /// A zoom clicked on the timeline. Its switch turns just this zoom on or
    /// off; going back lets go of the selection and returns to wherever the
    /// panel was, the Zoom page included.
    @ViewBuilder
    private func selectedZoomPage(for selected: ZoomCue) -> some View {
        pageHeader(
            "Zoom",
            systemImage: selected.anchorMode == .pinnedAnchor ? "scope" : "viewfinder",
            backTitle: "Look",
            isOn: Binding(
                get: { selected.isEnabled },
                set: { isEnabled in
                    var updated = selected
                    updated.isEnabled = isEnabled
                    model.updateZoomCue(updated)
                }
            ),
            toggleTitle: "Use this zoom",
            onBack: {
                model.selectedCueID = nil
            }
        ) {
            InspectorIconButton(systemName: "trash", help: "Remove Zoom") {
                withAnimation(.morphIfAllowed) { model.removeZoomCue(id: selected.id) }
            }
        }

        if !model.zoomEnabled {
            pageBody {
                HStack(spacing: InspectorMetrics.rowSpacing) {
                    InspectorHint("Zooms are off for this recording.")
                    Spacer(minLength: 0)
                    Button("Turn On") {
                        withAnimation(.morphIfAllowed) { model.zoomEnabled = true }
                    }
                    .buttonStyle(.plain)
                    .font(.inspectorValue)
                    .foregroundStyle(Palette.label)
                }
            }
        } else {
            pageBody(isActive: selected.isEnabled) {
                selectedZoomControls(for: selected)
            }
        }
    }

    private func selectedZoomControls(for selected: ZoomCue) -> some View {
        VStack(alignment: .leading, spacing: InspectorMetrics.groupSpacing) {
            VStack(alignment: .leading, spacing: InspectorMetrics.groupLabelSpacing) {
                InspectorGroupLabel("Camera focus")

                InspectorSegmented(
                    options: ZoomAnchorMode.allCases,
                    isSelected: { $0 == selected.anchorMode },
                    onTap: { anchorMode in
                        var updated = selected
                        updated.anchorMode = anchorMode
                        if anchorMode == .pinnedAnchor,
                           let pointer = model.pointerLocation(at: model.currentTime) {
                            updated.pinnedPoint = pointer
                        }
                        withAnimation(.morphIfAllowed) { model.updateZoomCue(updated) }
                    },
                    label: { Text($0.inspectorTitle).font(.inspectorSegment) }
                )
            }

            if selected.anchorMode == .pinnedAnchor {
                VStack(alignment: .leading, spacing: InspectorMetrics.rowSpacing) {
                    zoomAmountSlider(for: selected)

                    VStack(alignment: .leading, spacing: InspectorMetrics.groupLabelSpacing) {
                        HStack(spacing: 8) {
                            InspectorGroupLabel("Target position")
                            Spacer(minLength: 0)
                            Text(zoomTargetPositionText(selected.pinnedPoint))
                                .font(.inspectorNumeric)
                                .foregroundStyle(.tertiary)
                        }

                        RecordingZoomFocusPad(
                            position: Binding(
                                get: { selected.pinnedPoint },
                                set: { target in
                                    var updated = selected
                                    updated.pinnedPoint = target
                                    model.updateZoomCue(updated)
                                }
                            ),
                            magnification: selected.zoom
                        )
                    }

                    InspectorActionButton("Target Pointer", systemImage: "scope") {
                        guard let pointer = model.pointerLocation(at: model.currentTime) else { return }
                        var updated = selected
                        updated.pinnedPoint = pointer
                        withAnimation(.morphIfAllowed) { model.updateZoomCue(updated) }
                    }
                    .help("Aim the zoom at the pointer's position under the playhead")
                }
                .transition(AnyTransition(.blurReplace))
            } else {
                InspectorFieldPair {
                    zoomAmountSlider(for: selected)
                } trailing: {
                    InspectorSlider(
                        "Edge",
                        value: Binding(
                            get: { CGFloat(selected.boundsBias) },
                            set: { boundsBias in
                                var updated = selected
                                updated.boundsBias = Double(boundsBias)
                                model.updateZoomCue(updated)
                            }
                        ),
                        range: 0...1,
                        format: .percent()
                    )
                    .help("How much of the frame's edge stays in view while zoomed")
                }
                .transition(AnyTransition(.blurReplace))
            }
        }
    }

    private func zoomAmountSlider(for selected: ZoomCue) -> some View {
        InspectorSlider(
            "Zoom",
            value: Binding(
                get: { CGFloat(selected.zoom) },
                set: { newValue in
                    var updated = selected
                    updated.zoom = Double(newValue)
                    model.updateZoomCue(updated)
                }
            ),
            range: 1.1...3,
            format: .magnification(fractionDigits: 1)
        )
    }

    /// The clip's own sound: its level, muting it, and lifting it off the
    /// picture onto an audio lane.
    @ViewBuilder
    private func clipSoundControls(for clip: RecordingClipSegment) -> some View {
        let volume = InspectorSlider(
            "Volume",
            value: Binding(
                get: { CGFloat(clip.volume) },
                set: { value in
                    model.editClipSound(id: clip.id, actionName: "Change Clip Volume") {
                        $0.volume = Double(value)
                    }
                }
            ),
            range: 0...2,
            format: .percent()
        )
        .disabled(clip.isMuted)

        if usesCards {
            volume

            InspectorToggleRow("Mute", isOn: Binding(
                get: { clip.isMuted },
                set: { if $0 != clip.isMuted { model.toggleClipMuted(id: clip.id) } }
            ))
            .help("Silence this clip's own sound (V)")
        } else {
            InspectorFieldPair {
                volume
            } trailing: {
                InspectorActionButton(
                    clip.isMuted ? "Unmute" : "Mute",
                    systemImage: clip.isMuted ? "speaker.slash.fill" : "speaker.wave.2"
                ) {
                    model.toggleClipMuted(id: clip.id)
                }
                .help("Silence this clip's own sound (V)")
            }
        }

        InspectorActionButton("Detach Audio", systemImage: "waveform.badge.minus") {
            withAnimation(.morphIfAllowed) { model.detachAudio(fromClipID: clip.id) }
        }
        .disabled(!model.canDetachAudio(fromClipID: clip.id))
        .help("Move this clip's sound onto an audio lane, where it can be trimmed, moved and faded on its own. It stays linked to the video (⌥⌘B)")
    }

    private func zoomTargetPositionText(_ position: CGPoint) -> String {
        let x = Int((position.x * 100).rounded())
        let y = Int((position.y * 100).rounded())
        return "\(x), \(y)"
    }

    /// The clip under the playhead: its speed, and deleting it.
    private func clipControls(for clip: RecordingClipSegment) -> some View {
        VStack(alignment: .leading, spacing: InspectorMetrics.rowSpacing) {
            StudioClipSpeedPicker(model: model, clip: clip)

            if model.hasAudio {
                clipSoundControls(for: clip)
            }
        }
    }

    // MARK: Text

    private var keystrokeControls: some View {
        VStack(alignment: .leading, spacing: InspectorMetrics.rowSpacing) {
            StudioPlacementPicker(selection: $model.keystrokePlacement)
                .help("Shortcuts you pressed while recording appear as a caption")

            if model.hasPlainKeys {
                InspectorToggleRow("Show single keys", isOn: $model.showsSingleKeys)
                    .help("Also show keys pressed on their own, like game controls, not just shortcuts")
            }
        }
    }

    /// Picking a keyboard or a mouse plays a few seconds of it, so they
    /// can be chosen by ear.
    private var inputSoundControls: some View {
        VStack(alignment: .leading, spacing: InspectorMetrics.rowSpacing) {
            if model.hasTypingForSounds {
                InspectorToggleRow("Typing", isOn: $model.inputSounds.typing)
                if model.inputSounds.typing {
                    InspectorSegmented(
                        options: RecordingKeyboardSound.allCases,
                        isSelected: { $0 == model.inputSounds.keyboard },
                        onTap: { sound in
                            model.inputSounds.keyboard = sound
                            RecordingInputSoundPreview.shared.play(keyboard: sound, volume: model.inputSounds.volume)
                        },
                        label: { Text($0.title).font(.inspectorSegment) }
                    )
                    .help("Every key you pressed, at the pace you typed it")
                    if model.pointerCapture.keyPresses.isEmpty {
                        InspectorHint("This recording kept only shortcuts and special keys. New recordings keep the timing of all your typing.")
                    }
                }
            }

            if model.hasClicksForSounds {
                InspectorToggleRow("Clicks", isOn: $model.inputSounds.clicks)
                if model.inputSounds.clicks {
                    InspectorSegmented(
                        options: RecordingMouseSound.allCases,
                        isSelected: { $0 == model.inputSounds.mouse },
                        onTap: { sound in
                            model.inputSounds.mouse = sound
                            RecordingInputSoundPreview.shared.play(mouse: sound, volume: model.inputSounds.volume)
                        },
                        label: { Text($0.title).font(.inspectorSegment) }
                    )
                }
            }

            if model.inputSounds.isEnabled {
                InspectorHalfField {
                    InspectorSlider(
                        "Volume",
                        value: Binding(
                            get: { CGFloat(model.inputSounds.volume) },
                            set: { model.inputSounds.volume = Double($0) }
                        ),
                        range: 0...2,
                        format: .percent()
                    )
                }
            }
        }
    }

    private var speedBadgeControls: some View {
        StudioPlacementPicker(selection: $model.speedBadgePlacement)
            .help("Sped-up clips carry a “2× ›››” badge while they play")
    }

    /// How the captions look. Their words live in the Script pane.
    private var captionControls: some View {
        let verticalRange = SubtitleBarStyle.verticalRange
        let fontScaleRange = SubtitleBarStyle.fontScaleRange
        return VStack(alignment: .leading, spacing: InspectorMetrics.rowSpacing) {
            InspectorFieldPair {
                InspectorSlider(
                    "Position",
                    value: Binding(
                        get: { CGFloat(model.subtitleStyle.verticalPosition) },
                        set: { model.subtitleStyle.verticalPosition = Double($0) }
                    ),
                    range: CGFloat(verticalRange.lowerBound)...CGFloat(verticalRange.upperBound),
                    format: .percent()
                )
            } trailing: {
                InspectorSlider(
                    "Size",
                    value: Binding(
                        get: { CGFloat(model.subtitleStyle.fontScale) },
                        set: { model.subtitleStyle.fontScale = Double($0) }
                    ),
                    range: CGFloat(fontScaleRange.lowerBound)...CGFloat(fontScaleRange.upperBound),
                    format: .magnification(fractionDigits: 1)
                )
            }

            if model.hasTranscriptWords {
                InspectorToggleRow(
                    "Highlight spoken word",
                    isOn: $model.subtitleStyle.highlightsSpokenWord
                )
            }
        }
    }

    // MARK: Audio

    /// The round trip around tools that clean up speech but offer no API:
    /// write the cut's soundtrack out, run it through the tool, bring the
    /// result back in as the project's audio. Two buttons and a file chip -
    /// the explaining is left to tooltips.
    private var audioControls: some View {
        VStack(alignment: .leading, spacing: InspectorMetrics.rowSpacing) {
            // The soundtrack in use comes first: the levels and actions
            // below act on it.
            if let replacement = model.replacementAudio {
                replacementChip(for: replacement)
                    .transition(.blurPop)
            }

            if usesCards {
                if model.hasAudio {
                    InspectorSlider("Master volume", value: $model.audioVolume, range: 0...2, format: .percent())
                        .help("The level of the whole video's sound, on top of each clip's own volume")
                }
                if model.replacementAudio != nil { soundtrackSyncSlider }
            } else if model.replacementAudio != nil {
                // A replaced soundtrack's sync sits beside the volume: both
                // are levels of the video's own sound.
                InspectorFieldPair {
                    InspectorSlider("Master", value: $model.audioVolume, range: 0...2, format: .percent())
                        .help("The level of the whole video's sound, on top of each clip's own volume")
                } trailing: {
                    soundtrackSyncSlider
                }
            } else if model.hasAudio {
                InspectorHalfField {
                    InspectorSlider("Master", value: $model.audioVolume, range: 0...2, format: .percent())
                        .help("The level of the whole video's sound, on top of each clip's own volume")
                }
            }

            HStack(spacing: InspectorMetrics.rowSpacing) {
                if model.hasAudio {
                    audioExportButton
                }

                InspectorActionButton(
                    model.hasRecordedAudio ? "Replace" : "Add",
                    systemImage: "waveform.badge.plus"
                ) {
                    pickReplacementAudio()
                }
                .help(
                    model.hasRecordedAudio
                        ? "Swap in an audio file for the video's sound, lined up with the cut as it stands. Later cuts cut it with the video"
                        : "Lay an audio file over this silent recording"
                )
            }

            if model.replacementAudio != nil {
                if model.replacementAudioDrift != nil {
                    InspectorHint("It was made for a different cut. Export the audio again after your edits for a full-length replacement.")
                }
            }

            let pastEndCount = model.audioClipsPastEnd.count
            if pastEndCount > 0 {
                HStack(spacing: InspectorMetrics.rowSpacing) {
                    InspectorHint(
                        pastEndCount == 1
                            ? "1 audio clip starts after the video ends."
                            : "\(pastEndCount) audio clips start after the video ends.",
                        tint: .orange
                    )
                    InspectorActionButton("Remove", systemImage: "trash") {
                        model.removeAudioClipsPastEnd()
                    }
                }
            }

            if let message = model.replacementAudioError {
                InspectorHint(message, tint: .orange)
                    .transition(AnyTransition(.blurReplace))
            }
        }
        .motion(.morph, value: model.replacementAudio?.displayName)
    }

    /// One button carrying the whole export state, so progress and results
    /// never cost the section an extra row. The format is asked for at export
    /// time, the same way video export asks for its options.
    @ViewBuilder
    private var audioExportButton: some View {
        Group {
            switch model.audioExportState {
            case .idle:
                InspectorActionButton("Export Audio…", systemImage: "arrow.down.circle") {
                    isAudioExportOptionsPresented = true
                }
                .help("Export just the soundtrack of the current cut")
                .popover(isPresented: $isAudioExportOptionsPresented, arrowEdge: .bottom) {
                    StudioAudioExportOptions(
                        format: $model.audioExportFormat,
                        includesAddedAudio: $model.audioExportIncludesClips
                    ) {
                        isAudioExportOptionsPresented = false
                        model.exportAudio()
                    }
                }
            case .exporting(let progress):
                audioExportChrome(help: "Cancel") {
                    model.cancelAudioExport()
                } label: {
                    StudioProgressRing(progress: progress, size: 12)
                    Text("\(Int((progress * 100).rounded()))%")
                        .font(.inspectorValue.monospacedDigit())
                        .contentTransition(.numericText())
                }
            case .finished(let url):
                audioExportChrome(help: "Reveal \(url.lastPathComponent) in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                    model.audioExportState = .idle
                } label: {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Palette.success)
                    Text("Reveal")
                        .font(.inspectorValue)
                }
            case .failed(let message):
                audioExportChrome(help: message) {
                    model.exportAudio()
                } label: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Palette.warning)
                    Text("Retry")
                        .font(.inspectorValue)
                }
            }
        }
        .transition(AnyTransition(.blurReplace))
        .motion(.morphQuick, value: model.audioExportState.phase)
        // The result is a moment's offer, like the video export's flash:
        // Reveal stands a few seconds, then the button is Export Audio again.
        .task(id: model.audioExportState) {
            guard case .finished = model.audioExportState else { return }
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, case .finished = model.audioExportState else { return }
            model.audioExportState = .idle
        }
    }

    /// Matches `InspectorActionButton`'s chrome for the export button's
    /// non-idle states, which carry richer content than a symbol and a title.
    private func audioExportChrome<Label: View>(
        help: String,
        action: @escaping () -> Void,
        @ViewBuilder label: () -> Label
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                label()
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .inspectorField()
        }
        .buttonStyle(.plain)
        .help(help)
    }

    /// Slides the replaced soundtrack against the picture.
    private var soundtrackSyncSlider: some View {
        InspectorSlider(
            "Sync",
            value: Binding(
                get: { CGFloat(model.replacementAudioSync?.offset ?? 0) },
                set: { model.setReplacementAudioOffset(Double($0)) }
            ),
            range: CGFloat(-RecordingAudioSync.offsetLimit)...CGFloat(RecordingAudioSync.offsetLimit),
            format: .seconds
        )
        .help("Slide the replaced audio against the picture, if it came back from a cleanup tool a little late or early")
    }

    private func replacementChip(for replacement: RecordingReplacementAudio) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "waveform")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Palette.highlight)

            Text(Self.soundtrackTitle(replacement.displayName))
                .font(.inspectorValue)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 4)

            if let drift = model.replacementAudioDrift {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Palette.warning)
                    .help(
                        drift > 0
                            ? "Runs \(Self.spanText(drift)) longer than the cut it was added to - the tail is dropped"
                            : "Runs \(Self.spanText(-drift)) shorter than the cut it was added to - the end plays the recorded audio"
                    )
            }

            Text(Self.clockText(replacement.duration))
                .font(.inspectorLabel.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .inspectorField()
        .help(replacement.displayName)
    }

    private func pickReplacementAudio() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = RecordingAudioFormat.importContentTypes
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.title = "Choose Replacement Audio"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            model.replaceAudio(with: url)
        }
    }

    private static func clockText(_ seconds: TimeInterval) -> String {
        studioClock(seconds)
    }

    /// A soundtrack's file name without the extension or the
    /// `Screendrop_<timestamp>_<id>` stem a round trip through export leaves
    /// on it, so the chip names what the file is rather than when it was
    /// made. The full name stays in the tooltip.
    static func soundtrackTitle(_ fileName: String) -> String {
        let base = (fileName as NSString).deletingPathExtension
        let pattern = #"^Screendrop_\d{4}-\d{2}-\d{2}-\d{2}-\d{2}-\d{2}(_[A-Za-z0-9]+)?"#
        guard let range = base.range(of: pattern, options: .regularExpression) else {
            return base.isEmpty ? fileName : base
        }
        let rest = base[range.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: "-_ ."))
        return rest.isEmpty ? "Exported audio" : "Exported audio · \(rest.replacingOccurrences(of: "-", with: " "))"
    }

    /// Short spans read better in seconds than as 0:00 timecode.
    private static func spanText(_ seconds: TimeInterval) -> String {
        let value = max(0, seconds)
        return value < 60 ? String(format: "%.1fs", value) : clockText(value)
    }

    // MARK: Helpers

    private var usesDefaultLayout: Bool {
        abs(model.style.padding - 0.06) < 0.0001
            && abs(model.style.cornerRadius - 0.02) < 0.0001
            && abs(model.style.shadow - 0.45) < 0.0001
    }

    private var sidebarBackground: Color {
        usesCards
            ? InspectorControlPalette.groupedBackground
            : InspectorControlPalette.panelBackground(for: colorScheme)
    }
}

private extension RecordingStudioExportState {
    /// The state's kind without its payload, so progress ticks don't count
    /// as a change of state.
    var phase: Int {
        switch self {
        case .idle: 0
        case .exporting: 1
        case .finished: 2
        case .failed: 3
        }
    }
}


// MARK: - Audio export options

/// Asks for the soundtrack format at export time.
private struct StudioAudioExportOptions: View {
    @Binding var format: RecordingAudioFormat
    @Binding var includesAddedAudio: Bool
    let onExport: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        InspectorPopover(
            title: "Export Audio",
            confirmTitle: "Export",
            width: 260,
            onCancel: { dismiss() },
            onConfirm: onExport
        ) {
            VStack(alignment: .leading, spacing: InspectorMetrics.rowSpacing) {
                InspectorSegmented(
                    options: RecordingAudioFormat.allCases,
                    isSelected: { $0 == format },
                    onTap: { format = $0 },
                    label: { Text($0.title).font(.inspectorSegment) }
                )

                InspectorHint(
                    format == .m4a
                        ? "Compact AAC audio, accepted by most enhancement tools."
                        : "Uncompressed, for tools that accept nothing else."
                )

                InspectorToggleRow("Include added audio", isOn: $includesAddedAudio)
                InspectorHint(
                    includesAddedAudio
                        ? "Music and sound on the audio lanes are mixed in."
                        : "Just the video's own sound, ready to clean up and bring back with Replace."
                )
            }
        }
    }
}

/// Every pointer in one track, like the other choices in the panel. Each
/// keeps its size relative to the others, so they compare like the video,
/// and sits centered by what it draws: the macOS arrow's image is mostly
/// empty padding.
private struct StudioCursorStylePicker: View {
    @Binding var selection: RecordingCursorStyle
    /// Shows the vector arrows black inside a white outline.
    let inverted: Bool

    private struct Preview {
        var image: NSImage
        var size: CGSize
        /// The drawn part of the image, as fractions of its size.
        var glyph: CGRect
    }

    private struct PreviewKey: Hashable {
        var style: RecordingCursorStyle
        var inverted: Bool
    }

    private static let previews: [PreviewKey: Preview] = {
        var previews: [PreviewKey: Preview] = [:]
        for style in RecordingCursorStyle.allCases {
            for inverted in [false, true] {
                let artwork = style.shape?.artwork(inverted: inverted) ?? PointerArtworkCapture.defaultArtwork()
                if let artwork, let image = NSImage(data: artwork.imageData) {
                    let size = CGSize(width: artwork.referenceSize.width, height: artwork.referenceSize.height)
                    previews[PreviewKey(style: style, inverted: inverted)] = Preview(
                        image: downsampled(artwork.imageData, toPoints: size) ?? image,
                        size: size,
                        glyph: opaqueBounds(of: image)
                    )
                }
            }
        }
        return previews
    }()

    var body: some View {
        InspectorSegmented(
            options: RecordingCursorStyle.allCases,
            isSelected: { $0 == selection },
            onTap: { selection = $0 },
            label: { style in
                preview(style)
                    .frame(width: Self.tileSide, height: Self.tileSide)
                    .help(style.title)
                    .accessibilityLabel(style.title)
            }
        )
    }

    private func preview(_ style: RecordingCursorStyle) -> some View {
        GeometryReader { proxy in
            if let preview = Self.previews[PreviewKey(style: style, inverted: inverted)] {
                let scale = proxy.size.width / 40
                let size = CGSize(width: preview.size.width * scale, height: preview.size.height * scale)
                Image(nsImage: preview.image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: size.width, height: size.height)
                    .offset(
                        x: proxy.size.width / 2 - preview.glyph.midX * size.width,
                        y: proxy.size.height / 2 - preview.glyph.midY * size.height
                    )
            }
        }
    }

    /// The tiles show each pointer at about a twentieth of its artwork's
    /// pixels. Shrunk that far on the fly the edges come out jagged and
    /// broken, so each is resampled once, smoothly, to its tile size.
    private static let tileSide: CGFloat = 26

    private static func downsampled(_ data: Data, toPoints size: CGSize) -> NSImage? {
        let points = CGSize(width: size.width * tileSide / 40, height: size.height * tileSide / 40)
        let pixels = max(points.width, points.height) * 3
        guard pixels >= 1,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: Int(pixels.rounded(.up)),
                kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: points)
    }

    private static func opaqueBounds(of image: NSImage) -> CGRect {
        let full = CGRect(x: 0, y: 0, width: 1, height: 1)
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let context = CGContext(
                data: nil,
                width: cgImage.width,
                height: cgImage.height,
                bitsPerComponent: 8,
                bytesPerRow: cgImage.width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue
              ) else {
            return full
        }
        let width = cgImage.width
        let height = cgImage.height
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return full }

        // Rows run top-down in memory, matching the view's top-left origin.
        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in 0..<height {
            for x in 0..<width where pixels[y * width + x] > 64 {
                minX = min(minX, x)
                maxX = max(maxX, x)
                minY = min(minY, y)
                maxY = max(maxY, y)
            }
        }
        guard maxX >= minX, maxY >= minY else { return full }
        return CGRect(
            x: CGFloat(minX) / CGFloat(width),
            y: CGFloat(minY) / CGFloat(height),
            width: CGFloat(maxX - minX + 1) / CGFloat(width),
            height: CGFloat(maxY - minY + 1) / CGFloat(height)
        )
    }
}

private extension RecordingKeystrokePlacement {
    var positionTitle: String {
        "\(isTop ? "Top" : "Bottom") \(title.lowercased())"
    }
}

/// Where a caption-like badge sits: a row like every other, its value a
/// small 3×2 grid of the spots along the video's top and bottom edges,
/// the chosen one filled.
private struct StudioPlacementPicker: View {
    @Binding var selection: RecordingKeystrokePlacement

    @State private var hovered: RecordingKeystrokePlacement?

    private static let rows: [[RecordingKeystrokePlacement]] = [
        [.topLeft, .topCenter, .topRight],
        [.bottomLeft, .bottomCenter, .bottomRight],
    ]
    /// Between the row's edge and the grid's well.
    private static let inset: CGFloat = 4
    /// Between the well's edge and its spots.
    private static let wellPadding: CGFloat = 2
    /// Each spot's click target; the drawn bar sits inside it.
    private static let cell = CGSize(width: 20, height: 10)

    var body: some View {
        HStack(spacing: 8) {
            Text("Position")
                .font(.inspectorLabel)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            grid
        }
        // Lines up with the labels of the switch and slider rows.
        .padding(.leading, 8)
        .padding(.trailing, Self.inset)
        .frame(height: InspectorMetrics.sliderHeight)
        .inspectorField()
    }

    private var grid: some View {
        // Concentric with the row: its radius less the inset.
        let well = RoundedRectangle(
            cornerRadius: InspectorMetrics.fieldRadius - Self.inset,
            style: .continuous
        )
        return VStack(spacing: 0) {
            ForEach(Self.rows, id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(row) { spot($0) }
                }
            }
        }
        .padding(Self.wellPadding)
        .background(well.fill(InspectorControlPalette.cardFill))
    }

    private func spot(_ placement: RecordingKeystrokePlacement) -> some View {
        let isSelected = placement == selection
        let opacity = isSelected ? 0.85 : hovered == placement ? 0.32 : 0.14
        return Button {
            selection = placement
        } label: {
            // Nested in the well: its radius less the padding and the gap
            // around the bar.
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(Color.primary.opacity(opacity))
                .padding(.horizontal, 2)
                .padding(.vertical, 2)
                .frame(width: Self.cell.width, height: Self.cell.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { isHovering in
            if isHovering {
                hovered = placement
            } else if hovered == placement {
                hovered = nil
            }
        }
        .help(placement.positionTitle)
        .accessibilityLabel(placement.positionTitle)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The clip's speed: five presets and a last segment for any other speed.
/// That segment shows the custom speed when there is one (an ellipsis
/// otherwise), and clicking it turns it into a small text box in place,
/// so the row never changes height.
private struct StudioClipSpeedPicker: View {
    let model: RecordingStudioModel
    let clip: RecordingClipSegment

    private enum Slot: Hashable {
        case preset(Double)
        case custom
    }

    private static let presets: [Double] = [1, 1.5, 2, 3, 4]
    private static let customWidth: CGFloat = 54
    private static let format = InspectorValueFormat.magnification(fractionDigits: 2)

    @State private var isEditing = false
    @State private var draft = ""
    @State private var selection: TextSelection?
    @FocusState private var isFieldFocused: Bool

    private var customSpeed: Double? {
        Self.presets.contains { abs($0 - clip.speed) < 0.001 } ? nil : clip.speed
    }

    var body: some View {
        InspectorSegmented(
            options: Self.presets.map(Slot.preset) + [.custom],
            isSelected: { slot in
                switch slot {
                case .preset(let speed): !isEditing && abs(speed - clip.speed) < 0.001
                case .custom: isEditing || customSpeed != nil
                }
            },
            onTap: { slot in
                switch slot {
                case .preset(let speed):
                    endEditing(commit: false)
                    model.setClipSpeed(speed, forClipID: clip.id)
                case .custom:
                    beginEditing()
                }
            },
            label: { slot in
                switch slot {
                case .preset(let speed):
                    Text(RecordingClipSegment.speedTitle(speed))
                        .font(.inspectorSegment)
                case .custom:
                    // Wider than the presets, and the same width in every
                    // state, so "2.22×" has room and nothing shifts as it
                    // turns into a text box and back.
                    customLabel
                        .frame(minWidth: Self.customWidth)
                }
            }
        )
        .help("Speed of the clip under the playhead. Audio speeds up with it. The last segment takes any speed from 1× to 8×.")
        // Moving to another clip drops a half-typed speed rather than
        // landing it on the wrong clip.
        .onChange(of: clip.id) { _, _ in endEditing(commit: false) }
        .onChange(of: isFieldFocused) { _, focused in
            if !focused, isEditing { endEditing(commit: true) }
        }
    }

    @ViewBuilder
    private var customLabel: some View {
        if isEditing {
            TextField("Speed", text: $draft, selection: $selection)
                .textFieldStyle(.plain)
                .font(.inspectorSegment.monospacedDigit())
                .multilineTextAlignment(.center)
                .padding(.horizontal, 4)
                .focused($isFieldFocused)
                // Focused once it exists: asking before it's in the
                // hierarchy does nothing.
                .onAppear { isFieldFocused = true }
                .onSubmit { endEditing(commit: true) }
                .onExitCommand { endEditing(commit: false) }
                .accessibilityLabel("Custom speed")
        } else if let customSpeed {
            Text(RecordingClipSegment.speedTitle(customSpeed))
                .font(.inspectorSegment.monospacedDigit())
                .accessibilityLabel("Custom speed, \(RecordingClipSegment.speedTitle(customSpeed))")
        } else {
            Image(systemName: "ellipsis")
                .font(.system(size: 11, weight: .semibold))
                .accessibilityLabel("Custom speed")
        }
    }

    private func beginEditing() {
        guard !isEditing else { return }
        let text = Self.format.editingString(for: CGFloat(clip.speed))
        draft = text
        selection = TextSelection(range: text.startIndex..<text.endIndex)
        isEditing = true
    }

    private func endEditing(commit: Bool) {
        guard isEditing else { return }
        isEditing = false
        isFieldFocused = false
        guard commit, let parsed = Self.format.parse(draft) else { return }
        let speed = (Double(parsed) * 100).rounded() / 100
        guard speed.isFinite else { return }
        model.setClipSpeed(speed, forClipID: clip.id)
    }
}
