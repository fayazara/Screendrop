//
//  StudioToolRow.swift
//  Screendrop
//
//  The one row of Liquid Glass between the picture and the timeline. Play
//  and the time on the left; the tools in the middle, with the controls of
//  whichever is in hand in a second capsule beside them; editing on the
//  right. It takes the place of a sidebar: only one tool's controls show at
//  a time, and the ones that don't fit open in a panel over the stage.
//
//  Glass is one layer here. The capsules float on the window's flat ground,
//  and the fields inside one are plain fills. The one exception is the bead
//  of clear, tinted glass that marks the tool in hand. All of it shares a
//  `GlassEffectContainer`, so the
//  options capsule melts from one tool's width into the next.
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum StudioToolRowMetrics {
    static let height: CGFloat = 44
    /// From a capsule's edge to the chip inside it, which keeps the chip's
    /// round ends concentric with the capsule's.
    static let inset: CGFloat = 4
    /// Between two capsules: wider than the container's spacing, so they
    /// settle apart.
    static let gap: CGFloat = 10
}

/// How much the row can show at the window's width.
enum StudioToolRowDensity: Comparable {
    /// Only the most-used controls, without the tool's name.
    case tight
    /// The tool's name and nearly every control.
    case compact
    /// Everything, with roomier fields.
    case full

    init(width: CGFloat) {
        self = width >= 1230 ? .full : width >= 1080 ? .compact : .tight
    }
}

struct StudioToolRow<Editing: View>: View {
    @Bindable var model: RecordingStudioModel
    let workspace: StudioWorkspace
    /// The buttons on the right, which act on the timeline.
    @ViewBuilder let editing: (Namespace.ID) -> Editing

    @State private var width: CGFloat = 1360
    @Namespace private var glass

    var body: some View {
        let focus = workspace.focus(for: model)
        let density = StudioToolRowDensity(width: width)
        GlassEffectContainer(spacing: GlassMetrics.containerSpacing) {
            HStack(spacing: StudioToolRowMetrics.gap) {
                StudioTransport(model: model, showsDuration: density > .tight)
                    .padding(.trailing, density > .tight ? 14 : 2)

                // The tools never move: the options grow away from them, so
                // the next one is still under the pointer after a pick.
                StudioToolPicker(model: model, workspace: workspace, focus: focus, groupGap: density > .tight ? 12 : 6)
                    .glassEffect(.regular, in: .capsule)
                    .glassEffectID("tools", in: glass)

                StudioToolOptions(model: model, workspace: workspace, focus: focus, density: density)
                    .glassEffect(.regular, in: .capsule)
                    .glassEffectID("options", in: glass)

                Spacer(minLength: 0)

                HStack(spacing: GlassMetrics.gap) {
                    editing(glass)
                }
            }
            .frame(height: StudioToolRowMetrics.height)
        }
        .disabled(!model.isLoaded)
        .motion(.morph, value: focus)
        .motion(.morph, value: density)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

// MARK: - Transport

/// Play, and where in the video it is. The one solid control on the row.
private struct StudioTransport: View {
    @Bindable var model: RecordingStudioModel
    let showsDuration: Bool

    var body: some View {
        HStack(spacing: 10) {
            GlassIconButton(
                systemImage: model.isPlaying ? "pause.fill" : "play.fill",
                help: model.isPlaying ? "Pause (Space)" : "Play (Space)",
                size: 40,
                symbolSize: 15
            ) {
                model.togglePlayback()
            }
            .keyboardShortcut(.space, modifiers: [])
            .motion(.morphQuick, value: model.isPlaying)

            VStack(alignment: .leading, spacing: 1) {
                StudioTimecodeField(model: model)
                    .frame(width: 62, alignment: .leading)
                if showsDuration {
                    // J/K/L speed takes the length's place while it isn't
                    // plain forward play.
                    Text(
                        model.isPlaying && model.shuttleRate != 1
                            ? RecordingStudioModel.shuttleTitle(model.shuttleRate)
                            : studioPreciseTimecode(model.duration)
                    )
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(Palette.secondaryLabel)
                }
            }
        }
        .fixedSize()
    }
}

// MARK: - Tools

private struct StudioToolPicker: View {
    let model: RecordingStudioModel
    let workspace: StudioWorkspace
    let focus: StudioFocus
    let groupGap: CGFloat

    @State private var hovered: StudioTool?
    @Environment(\.colorScheme) private var colorScheme

    // An accent glyph on a faint tint reads well on light glass but
    // disappears on dark, which takes a stronger bead and a white glyph.
    private var litGlyph: Color { colorScheme == .dark ? .white : .accentColor }
    private var beadTint: Double { colorScheme == .dark ? 0.62 : 0.14 }

    private let side = StudioToolRowMetrics.height - StudioToolRowMetrics.inset * 2
    private let spacing: CGFloat = 2

    var body: some View {
        let tools = StudioTool.available(for: model)
        HStack(spacing: spacing) {
            ForEach(tools) { tool in
                button(tool)
                    .padding(.leading, tool.startsGroup ? groupGap : 0)
            }
        }
        .background(alignment: .leading) {
            // One bead that slides. Glass that changes owner through
            // `glassEffectID` cross-fades here instead, and leaves its rim
            // behind on the old tool for a moment.
            if let lit = focus.tool, let x = beadOffset(of: lit, in: tools) {
                Color.clear
                    .frame(width: side, height: side)
                    .glassEffect(.clear.tint(Color.accentColor.opacity(beadTint)), in: .circle)
                    .offset(x: x)
            }
        }
        .padding(StudioToolRowMetrics.inset)
        .frame(height: StudioToolRowMetrics.height)
        .fixedSize()
        .motion(.morphQuick, value: focus.tool)
    }

    private func beadOffset(of lit: StudioTool, in tools: [StudioTool]) -> CGFloat? {
        guard let index = tools.firstIndex(of: lit) else { return nil }
        let gaps = tools[...index].count { $0.startsGroup }
        return CGFloat(index) * (side + spacing) + CGFloat(gaps) * groupGap
    }

    private func button(_ tool: StudioTool) -> some View {
        let isLit = focus.tool == tool
        return Button {
            workspace.pick(tool, in: model)
        } label: {
            Image(systemName: tool.systemImage)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(isLit ? litGlyph : Palette.secondaryLabel)
                .frame(width: side, height: side)
                .background {
                    if !isLit, hovered == tool {
                        Circle().fill(Color.primary.opacity(0.05))
                    }
                }
                .contentShape(Circle())
                .onHover { isOver in
                    if isOver { hovered = tool } else if hovered == tool { hovered = nil }
                }
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .help(tool.title)
        .accessibilityLabel(tool.title)
        .accessibilityAddTraits(isLit ? .isSelected : [])
    }
}

// MARK: - Options

/// The controls of the tool in hand, or of what's picked: the few used most,
/// right here, and a button for the rest.
private struct StudioToolOptions: View {
    @Bindable var model: RecordingStudioModel
    let workspace: StudioWorkspace
    let focus: StudioFocus
    let density: StudioToolRowDensity

    @State private var wallpaperStore = AnnotationWallpaperStore.shared

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 10) {
                if density > .tight, let name {
                    Text(name)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Palette.label)
                        .fixedSize()
                        .padding(.leading, 2)
                }
                controls
            }
            .id(contentKey)
            .transition(AnyTransition(.blurReplace))

            StudioRowButton(
                systemImage: "slider.horizontal.3",
                help: workspace.showsPanel ? "Close Settings" : "All \(panelName) Settings",
                isOpen: workspace.showsPanel
            ) {
                if workspace.showsPanel {
                    workspace.closePanel(in: model)
                } else {
                    withAnimation(.panelIfAllowed) { workspace.isPanelPinned = true }
                }
            }
        }
        // Every control is a pill as far from the glass at its end as from
        // the glass above it, so all the round ends share one centre.
        .environment(\.inspectorUsesPills, true)
        .padding(.leading, density > .tight && name != nil ? 14 : 6)
        .padding(.trailing, 6)
        .frame(height: StudioToolRowMetrics.height)
        .fixedSize()
    }

    private var panelName: String { name ?? "Item" }

    /// What the controls are about: the tools themselves are only glyphs.
    /// Text, effects, images and audio lead with their own name.
    private var name: String? {
        switch focus {
        case .tool(let tool): tool.title
        case .zoom: "Zoom"
        case .layout: "Layout"
        case .clip: "Clip"
        case .audio, .text, .redaction, .image: nil
        }
    }

    /// One kind of thing keeps its controls while another of the kind is
    /// picked, so a slider being dragged is never swapped out.
    private var contentKey: String {
        switch focus {
        case .tool(let tool): tool.rawValue
        case .zoom: "zoomCue"
        case .layout: "layoutCue"
        case .audio: "audioClip"
        case .text: "text"
        case .redaction: "redaction"
        case .image: "image"
        case .clip: "clip"
        }
    }

    @ViewBuilder
    private var controls: some View {
        switch focus {
        case .tool(let tool): toolControls(tool)
        case .zoom: zoomCueControls
        case .layout: layoutCueControls
        case .audio: audioClipControls
        case .clip: clipControls
        case .text: itemName("Text", systemImage: "textformat")
        case .redaction:
            itemName(
                model.selectedRedaction?.style.title ?? "Pixelate",
                systemImage: model.selectedRedaction?.style.systemImage ?? "squareshape.split.3x3"
            )
        case .image:
            itemName(model.selectedImage?.isAnimated == true ? "GIF" : "Image", systemImage: "photo")
        }
    }

    @ViewBuilder
    private func toolControls(_ tool: StudioTool) -> some View {
        switch tool {
        case .backdrop: backdropControls
        case .frame: frameControls
        case .camera: cameraControls
        case .zoom: zoomControls
        case .cursor: cursorControls
        case .captions: captionControls
        case .sound: soundControls
        }
    }

    private func itemName(_ title: String, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Palette.label)
            .padding(.leading, 4)
    }

    // MARK: Backdrop

    /// Flat colours only: one tap for a clean ground. Everything else is in
    /// the picker behind the first button.
    private static let quickColors: [AnnotationBackgroundColor] = [.white, .graphite, .sky, .sage, .peach]

    private var backdropControls: some View {
        HStack(spacing: 8) {
            InspectorBackgroundRow(
                style: $model.style.background,
                wallpaperStore: wallpaperStore,
                onPickWallpaper: { model.pickBackgroundWallpaper(into: wallpaperStore) },
                onPreview: { model.previewBackground($0, isHovering: $1) },
                onEndPreview: { model.previewBackground = nil },
                arrowEdge: .top
            )
            .frame(width: 140)
            .task { await wallpaperStore.reload() }

            if density == .full {
                HStack(spacing: 6) {
                    ForEach(Self.quickColors) { color in
                        swatch(color)
                    }
                }
                .padding(.horizontal, 2)
            }

            Menu {
                Picker("Shape", selection: Binding(
                    get: { model.exportAspect },
                    set: { aspect in
                        withAnimation(.canvasMoveIfAllowed) { model.exportAspect = aspect }
                    }
                )) {
                    ForEach(ExportAspectPreset.allCases, id: \.self) { preset in
                        Text(preset.title).tag(preset)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                if model.exportAspect != .original {
                    Picker("Video", selection: Binding(
                        get: { model.exportAspectMode },
                        set: { mode in
                            withAnimation(.canvasMoveIfAllowed) { model.exportAspectMode = mode }
                        }
                    )) {
                        ForEach(ExportAspectContentMode.allCases, id: \.self) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.inline)
                }
            } label: {
                StudioRowMenuLabel(title: model.exportAspect.title, systemImage: "aspectratio")
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .fixedSize()
            .help("The shape of the finished video")
        }
    }

    private func swatch(_ color: AnnotationBackgroundColor) -> some View {
        let isPicked = model.style.background == .solid(color)
        return Button {
            model.previewBackground = nil
            model.style.background = .solid(color)
        } label: {
            Circle()
                .fill(color.color)
                .overlay { Circle().strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.5) }
                .frame(width: 20, height: 20)
                .padding(3)
                .overlay {
                    if isPicked { Circle().strokeBorder(Palette.accent, lineWidth: 2) }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { model.previewBackground(.solid(color), isHovering: $0) }
        .help(color.title)
        .accessibilityLabel(color.title)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }

    // MARK: Frame

    private var frameControls: some View {
        HStack(spacing: 8) {
            InspectorSlider("Margin", value: $model.style.padding, range: 0...0.18, format: .percent())
                .frame(width: fieldWidth)
            InspectorSlider("Corners", value: $model.style.cornerRadius, range: 0...0.08, format: .percent())
                .frame(width: fieldWidth)
            if density > .tight {
                InspectorSlider("Shadow", value: $model.style.shadow, range: 0...1, format: .percent())
                    .frame(width: fieldWidth)
                    // The shadow falls on the background; with none there is
                    // nothing for it to fall on.
                    .disabled(model.style.background == .none)
                    .opacity(model.style.background == .none ? 0.4 : 1)
            }
        }
    }

    private var fieldWidth: CGFloat { density == .full ? 126 : density == .compact ? 118 : 112 }

    // MARK: Camera

    private var cameraControls: some View {
        HStack(spacing: 8) {
            InspectorToggle("Show camera", isOn: $model.style.camera.isVisible)
            layoutMenu(model.style.camera.layout) { model.style.camera.layout = $0 }
                .disabled(!model.style.camera.isVisible)
                .opacity(model.style.camera.isVisible ? 1 : 0.4)
            if density > .tight {
                StudioRowButton(
                    title: "Change Here",
                    systemImage: "plus",
                    help: "Switch to another layout from the playhead on"
                ) {
                    model.addLayoutCue(at: model.currentTime)
                }
                .disabled(!model.style.camera.isVisible)
            }
        }
    }

    @ViewBuilder
    private var layoutCueControls: some View {
        if let cue = model.selectedLayoutCue {
            layoutMenu(cue.layout) { layout in
                var updated = cue
                updated.layout = layout
                model.updateLayoutCue(updated, actionName: "Change Layout")
            }
        }
    }

    private func layoutMenu(
        _ layout: RecordingCameraLayout,
        onPick: @escaping (RecordingCameraLayout) -> Void
    ) -> some View {
        Menu {
            ForEach(RecordingCameraLayout.presets, id: \.self) { preset in
                Toggle(isOn: Binding(
                    get: { layout.matches(preset: preset) },
                    set: { _ in onPick(layout.adopting(preset)) }
                )) {
                    Label(preset.title, systemImage: preset.systemImage)
                }
            }
        } label: {
            StudioRowMenuLabel(title: layout.title, systemImage: layout.systemImage)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .help("How the camera and the screen share the frame")
    }

    // MARK: Zoom

    private var zoomControls: some View {
        HStack(spacing: 8) {
            InspectorToggle("Use zooms", isOn: $model.zoomEnabled)
            StudioRowButton(title: "Add Zoom", systemImage: "plus", help: "Zoom in at the playhead") {
                model.addZoomCue(at: model.currentTime)
            }
            .disabled(!model.zoomEnabled)
            StudioRowButton(
                title: density > .tight ? "Zoom on Clicks" : nil,
                systemImage: "cursorarrow.click",
                help: model.recordedPressTimes.isEmpty
                    ? "No clicks were recorded"
                    : "Place a zoom wherever you clicked while recording"
            ) {
                model.resynthesizeZoomCues()
            }
            .disabled(!model.zoomEnabled || model.recordedPressTimes.isEmpty)
        }
    }

    @ViewBuilder
    private var zoomCueControls: some View {
        if let cue = model.selectedCue {
            HStack(spacing: 8) {
                InspectorSlider(
                    density > .tight ? "Level" : "Zoom",
                    value: Binding(
                        get: { CGFloat(cue.zoom) },
                        set: { zoom in
                            var updated = cue
                            updated.zoom = Double(zoom)
                            model.updateZoomCue(updated)
                        }
                    ),
                    range: 1.1...3,
                    format: .magnification(fractionDigits: 1)
                )
                .frame(width: fieldWidth)

                InspectorSegmented(
                    options: ZoomAnchorMode.allCases,
                    isSelected: { $0 == cue.anchorMode },
                    onTap: { mode in
                        var updated = cue
                        model.focus(&updated, on: mode)
                        model.beginZoomCueEdit()
                        model.updateZoomCue(updated)
                        model.endZoomCueEdit(actionName: "Change Camera Focus")
                    },
                    label: { Text($0.focusTitle).font(.inspectorSegment) }
                )
                .frame(width: density > .tight ? 180 : 160)
                .help("What the zoom looks at: the pointer, wherever it settles, or one place. Drag the frame on the picture to choose a place.")
            }
            .disabled(!cue.isEnabled)
            .opacity(cue.isEnabled ? 1 : 0.45)
        }
    }

    // MARK: Cursor

    private var cursorControls: some View {
        HStack(spacing: 8) {
            if model.pointerIsSynthesized {
                InspectorToggle("Show pointer", isOn: Binding(
                    get: { !model.style.hidesCursor },
                    set: { model.style.hidesCursor = !$0 }
                ))
                InspectorSlider(
                    "Size",
                    value: $model.style.cursorScale,
                    range: 1...4,
                    format: .magnification(fractionDigits: 1)
                )
                .frame(width: fieldWidth)
                .disabled(model.style.hidesCursor)
                .opacity(model.style.hidesCursor ? 0.4 : 1)
                if model.canShowPressEffects {
                    StudioRowButton(
                        title: density > .tight ? "Clicks" : nil,
                        systemImage: "cursorarrow.rays",
                        help: "Ring each click",
                        isOn: model.showsClickEffects
                    ) {
                        model.showsClickEffects.toggle()
                    }
                }
            }
            if model.hasKeystrokes {
                StudioRowButton(
                    title: density > .tight ? "Keys" : nil,
                    systemImage: "keyboard",
                    help: "Show the shortcuts you pressed",
                    isOn: model.showsKeystrokes
                ) {
                    model.showsKeystrokes.toggle()
                }
            }
        }
    }

    // MARK: Captions

    @ViewBuilder
    private var captionControls: some View {
        switch model.transcriptionState {
        case .transcribing:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Transcribing on this Mac…")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.secondaryLabel)
            }
        case .failed(let failure):
            HStack(spacing: 8) {
                Text(failure.summary)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.warning)
                if failure.canRetry {
                    StudioRowButton(title: "Try Again", systemImage: "arrow.clockwise", help: "Transcribe again") {
                        model.transcribe()
                    }
                }
            }
        case .idle:
            if model.hasSubtitles {
                HStack(spacing: 8) {
                    InspectorToggle("Show captions", isOn: $model.showsSubtitles)
                    InspectorSlider(
                        "Size",
                        value: Binding(
                            get: { CGFloat(model.subtitleStyle.fontScale) },
                            set: { model.subtitleStyle.fontScale = Double($0) }
                        ),
                        range: CGFloat(SubtitleBarStyle.fontScaleRange.lowerBound)...CGFloat(SubtitleBarStyle.fontScaleRange.upperBound),
                        format: .magnification(fractionDigits: 1)
                    )
                    .frame(width: fieldWidth)
                    InspectorSlider(
                        density == .full ? "Position" : "Place",
                        value: Binding(
                            get: { CGFloat(model.subtitleStyle.verticalPosition) },
                            set: { model.subtitleStyle.verticalPosition = Double($0) }
                        ),
                        range: CGFloat(SubtitleBarStyle.verticalRange.lowerBound)...CGFloat(SubtitleBarStyle.verticalRange.upperBound),
                        format: .percent()
                    )
                    .frame(width: fieldWidth)
                }
            } else {
                StudioRowButton(
                    title: "Transcribe Narration",
                    systemImage: "waveform",
                    help: "Turn your narration into captions, on this Mac"
                ) {
                    model.transcribe()
                }
            }
        }
    }

    // MARK: Sound

    private var soundControls: some View {
        HStack(spacing: 8) {
            if model.hasAudio {
                InspectorSlider("Volume", value: $model.audioVolume, range: 0...2, format: .percent())
                    .frame(width: fieldWidth)
                    .help("The level of the whole video's sound, on top of each clip's own volume")
            } else {
                Text("No sound recorded")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.secondaryLabel)
            }
            if model.hasTypingForSounds || model.hasClicksForSounds {
                StudioRowButton(
                    title: density > .tight ? "Typing & Clicks" : nil,
                    systemImage: "keyboard",
                    help: "Play a sound for the keys and clicks you pressed",
                    isOn: model.inputSounds.isEnabled
                ) {
                    model.toggleInputSounds()
                }
            }
        }
    }

    @ViewBuilder
    private var audioClipControls: some View {
        if let clip = model.selectedAudioClip {
            HStack(spacing: 8) {
                Label(clip.displayName, systemImage: "music.note")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.label)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 170, alignment: .leading)
                StudioRowButton(
                    systemImage: clip.isMuted ? "speaker.slash.fill" : "speaker.wave.2",
                    help: clip.isMuted ? "Unmute (V)" : "Mute (V)",
                    isOn: clip.isMuted
                ) {
                    model.toggleAudioClipMuted(id: clip.id)
                }
            }
        }
    }

    // MARK: Clip

    @ViewBuilder
    private var clipControls: some View {
        if let clip = model.selectedClip {
            HStack(spacing: 8) {
                StudioClipSpeedPicker(model: model, clip: clip)
                    .frame(width: 236)
                if model.hasAudio {
                    StudioRowButton(
                        systemImage: clip.isMuted ? "speaker.slash.fill" : "speaker.wave.2",
                        help: clip.isMuted ? "Unmute this clip (V)" : "Mute this clip (V)",
                        isOn: clip.isMuted
                    ) {
                        model.toggleClipMuted(id: clip.id)
                    }
                }
            }
        }
    }
}

// MARK: - Pieces

/// A button inside a glass capsule: a plain fill the height of the fields
/// beside it, solid while it stands for something that's on.
struct StudioRowButton: View {
    var title: String?
    let systemImage: String
    let help: String
    /// The setting it stands for is on.
    var isOn = false
    /// What it opens is open: lit like a picked tool, since nothing about
    /// the video is switched on.
    var isOpen = false
    let action: () -> Void

    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .medium))
                    .contentTransition(.symbolEffect(.replace))
                if let title {
                    Text(title)
                        .font(.inspectorSegment)
                        .fixedSize()
                }
            }
            .foregroundStyle(isOn ? Palette.onAccent : Palette.label)
            .padding(.horizontal, title == nil ? 0 : 12)
            .frame(minWidth: 32, minHeight: 32, maxHeight: 32)
            .background { Capsule().fill(fill) }
            .contentShape(Capsule())
            .opacity(isEnabled ? 1 : 0.4)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { isHovering = $0 }
        .animation(.hover, value: isHovering)
        .help(help)
        .accessibilityLabel(title ?? help)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var fill: Color {
        if isOn { return Palette.accent.opacity(isHovering ? 0.85 : 1) }
        if isOpen { return Color.primary.opacity(0.13) }
        return isHovering && isEnabled
            ? Color.primary.opacity(0.1) : InspectorControlPalette.trackFill(for: colorScheme)
    }
}

/// A round glass button that opens a menu.
struct StudioGlassMenu<Content: View>: View {
    let systemImage: String
    let help: String
    var size: CGFloat = GlassMetrics.buttonSize
    @ViewBuilder let content: () -> Content

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Menu {
            content()
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: GlassMetrics.symbolSize, weight: .semibold))
                .foregroundStyle(isEnabled ? Palette.label : Palette.disabledLabel)
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .glassEffect(.regular.interactive(isEnabled), in: .circle)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// The face of a menu inside a glass capsule.
struct StudioRowMenuLabel: View {
    let title: String
    let systemImage: String

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.system(size: 11.5, weight: .medium))
            Text(title)
                .font(.inspectorSegment)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(Palette.secondaryLabel)
        }
        .foregroundStyle(Palette.label)
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background { Capsule().fill(InspectorControlPalette.trackFill(for: colorScheme)) }
        .contentShape(Capsule())
    }
}

extension RecordingStudioModel {
    /// Turns typing and click sounds on or off together, for whichever the
    /// recording has.
    func toggleInputSounds() {
        var settings = inputSounds
        let isOn = !settings.isEnabled
        settings.typing = isOn && hasTypingForSounds
        settings.clicks = isOn && hasClicksForSounds
        inputSounds = settings
    }

    func pickBackgroundWallpaper(into store: AnnotationWallpaperStore) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.title = "Choose Video Background Wallpaper"
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            store.addRecentWallpaper(url)
            self?.style.background = .customWallpaper(AnnotationCustomWallpaper(url: url))
        }
    }
}
