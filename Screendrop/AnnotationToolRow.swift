//
//  AnnotationToolRow.swift
//  Screendrop
//
//  The new screenshot editor's tools: what draws on the screenshot in one
//  glass capsule, what changes its look in another, and above them the
//  controls of the tool in hand or of what is picked on the canvas.
//  Everything in it is a pill or a circle, as in Studio's row.
//

import SwiftUI

struct AnnotationToolRow: View {
    @Bindable var model: AnnotationEditorModel
    let workspace: AnnotationWorkspace
    let wallpaperStore: AnnotationWallpaperStore
    let presetStore: AnnotationBackgroundPresetStore
    let focusedField: FocusState<AnnotationEditorFocusedField?>.Binding
    let onEditorAction: () -> Void
    let onPickWallpaper: () -> Void
    /// Shared with the crop bar, so the tools fold into it and back.
    let glass: Namespace.ID

    var body: some View {
        let lit = workspace.lit(in: model)
        let isStylingSelection = workspace.isStylingSelection(in: model)
        VStack(spacing: 10) {
            // Select has nothing to set until something is picked.
            if lit != .select || isStylingSelection {
                AnnotationToolOptions(
                    model: model,
                    workspace: workspace,
                    wallpaperStore: wallpaperStore,
                    presetStore: presetStore,
                    focusedField: focusedField,
                    tool: lit,
                    isStylingSelection: isStylingSelection,
                    onEditorAction: onEditorAction,
                    onPickWallpaper: onPickWallpaper
                )
                .glassEffect(.regular, in: .capsule)
                .glassEffectID("options", in: glass)
                // Centred on its own, so a change of width up here never
                // moves the tools below.
                .frame(maxWidth: .infinity)
            }

            GlassToolPicker(
                capsules: [AnnotationEditorTool.markup, AnnotationEditorTool.look],
                lit: lit,
                glassID: GlassCropBar.applyID,
                glass: glass
            ) { tool in
                onEditorAction()
                workspace.pick(tool, in: model)
            }
            .frame(maxWidth: .infinity)
        }
        .motion(.morph, value: lit)
        .motion(.morph, value: isStylingSelection)
    }
}

// MARK: - Options

private struct AnnotationToolOptions: View {
    @Bindable var model: AnnotationEditorModel
    let workspace: AnnotationWorkspace
    @Bindable var wallpaperStore: AnnotationWallpaperStore
    let presetStore: AnnotationBackgroundPresetStore
    let focusedField: FocusState<AnnotationEditorFocusedField?>.Binding
    let tool: AnnotationEditorTool
    let isStylingSelection: Bool
    let onEditorAction: () -> Void
    let onPickWallpaper: () -> Void

    private static let fieldWidth: CGFloat = 122

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 10) {
                Text(name)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.label)
                    .fixedSize()
                    .padding(.trailing, 2)
                controls
            }
            .id(contentKey)
            .transition(AnyTransition(.blurReplace))

            if hasPanel {
                StudioRowButton(
                    systemImage: "slider.horizontal.3",
                    help: workspace.isPanelOpen ? "Close Settings" : "All \(tool.title) Settings",
                    isOpen: workspace.isPanelOpen
                ) {
                    withAnimation(.panelIfAllowed) { workspace.isPanelOpen.toggle() }
                }
            }
        }
        // Every control is a pill as far from the glass at its end as from
        // the glass above it, so all the round ends share one centre.
        .environment(\.inspectorUsesPills, true)
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .frame(height: 44)
        .fixedSize()
    }

    private var name: String {
        guard isStylingSelection else { return tool.title }
        if model.selectionCount > 1 { return "\(model.selectionCount) Selected" }
        return model.inspectedTool?.title ?? "Selection"
    }

    private var hasPanel: Bool {
        guard tool.hasPanel, !isStylingSelection else { return false }
        return tool != .frame || model.backgroundSettings.requiresCanvasLayout
    }

    /// One kind of thing keeps its controls while another of the kind is
    /// picked, so a slider being dragged is never swapped out.
    private var contentKey: String {
        guard isStylingSelection else { return tool.rawValue }
        return "selection-\(model.selectionCount > 1 ? "many" : model.inspectedTool?.rawValue ?? "")"
    }

    @ViewBuilder
    private var controls: some View {
        switch tool {
        case .backdrop: backdropControls
        case .frame: frameControls
        case .tilt: tiltControls
        case .focus: focusControls
        case .watermark: watermarkControls
        case .pointer: pointerControls
        default: markupControls
        }
    }

    // MARK: Markup

    private var markupControls: some View {
        HStack(spacing: 8) {
            if !isStylingSelection, tool.variants.count > 1 {
                variantPicker
            }

            if model.isTextStyleAvailable {
                AnnotationTextStyleControls(model: model)
            } else {
                if model.isColorStyleAvailable {
                    AnnotationSwatchStrip(selectedSwatch: model.selectedSwatch) { swatch in
                        onEditorAction()
                        model.setSwatch(swatch)
                    }
                    .frame(width: 276)
                }
                if model.isStrokeStyleAvailable {
                    AnnotationStrokePicker(strokeWidth: model.strokeWidth) { width in
                        onEditorAction()
                        model.setStrokeWidth(width)
                    }
                    .frame(width: 160)
                }
                if model.isRedactionStyleAvailable {
                    InspectorSlider(
                        "Strength",
                        value: Binding(
                            get: { model.redactionDensity },
                            set: {
                                onEditorAction()
                                model.setRedactionDensity($0)
                            }
                        ),
                        range: 0.15...1,
                        format: .percent()
                    )
                    .frame(width: Self.fieldWidth)
                }
            }

            if isStylingSelection {
                StudioRowButton(systemImage: "trash", help: "Delete (⌫)") {
                    model.deleteSelectedAnnotation()
                }
            } else if tool == .spotlight {
                Text("Drag over what to keep bright")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.secondaryLabel)
                    .padding(.trailing, 10)
            } else if tool == .redact {
                autoRedactButton
            }
        }
    }

    private var variantPicker: some View {
        InspectorSegmented(
            options: tool.variants,
            isSelected: { $0 == model.selectedTool },
            onTap: { variant in
                onEditorAction()
                workspace.take(variant, in: model)
            },
            label: { variant in
                Group {
                    if tool == .redact {
                        Text(variant.title).font(.inspectorSegment)
                    } else {
                        Image(systemName: variant.systemImage)
                            .font(.system(size: 11.5, weight: .medium))
                    }
                }
                .help(variant.title)
                .accessibilityLabel(variant.title)
            }
        )
        .frame(width: tool == .redact ? 130 : CGFloat(tool.variants.count) * 36)
    }

    /// Covers everything that looks sensitive, the way the picker beside it
    /// says to.
    private var autoRedactButton: some View {
        StudioRowButton(
            title: model.isSmartRedacting ? "Looking…" : "Find Sensitive Text",
            systemImage: "wand.and.sparkles",
            help: "Cover emails, keys, card numbers and other sensitive text"
        ) {
            onEditorAction()
            model.smartRedact(using: model.selectedTool)
        }
        .disabled(model.isSmartRedacting)
    }

    // MARK: Look

    /// Flat colours only: one tap for a clean ground. Everything else is in
    /// the picker behind the background field.
    private static let quickColors: [AnnotationBackgroundColor] = [.white, .graphite, .sky, .sage, .peach]

    private var backdropControls: some View {
        HStack(spacing: 8) {
            AnnotationStyleStrip(
                model: model, presetStore: presetStore, onEditorAction: onEditorAction, arrowEdge: .top
            )
            .frame(width: 150)

            InspectorBackgroundRow(
                style: backgroundStyle,
                rememberedWallpaper: model.backgroundSettings.customWallpaper,
                wallpaperStore: wallpaperStore,
                onEditorAction: onEditorAction,
                onPickWallpaper: onPickWallpaper,
                onSelectWallpaper: { model.backgroundSettings.customWallpaper = $0 },
                onPreview: { model.previewBackground($0, isHovering: $1) },
                onEndPreview: { model.previewBackground = nil },
                arrowEdge: .top
            )
            .frame(width: 140)

            HStack(spacing: 6) {
                ForEach(Self.quickColors) { color in
                    StudioBackdropSwatch(color: color, isPicked: model.backgroundSettings.style == .solid(color)) {
                        onEditorAction()
                        backgroundStyle.wrappedValue = .solid(color)
                    }
                }
            }
            .padding(.horizontal, 2)

            Menu {
                Picker("Shape", selection: Binding(
                    get: { model.backgroundSettings.aspectRatio },
                    set: { ratio in
                        onEditorAction()
                        withAnimation(.canvasMoveIfAllowed) { model.backgroundSettings.aspectRatio = ratio }
                    }
                )) {
                    ForEach(AnnotationBackgroundAspectRatio.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                StudioRowMenuLabel(title: model.backgroundSettings.aspectRatio.title, systemImage: "aspectratio")
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .fixedSize()
            .help("The shape of the whole picture")
            .disabled(!model.backgroundSettings.usesCanvasLayout)
            .opacity(model.backgroundSettings.usesCanvasLayout ? 1 : 0.4)
        }
    }

    private var backgroundStyle: Binding<AnnotationBackgroundStyle> {
        Binding(
            get: { model.backgroundSettings.style },
            set: { model.backgroundSettings.setStyle($0, remembering: &workspace.frameBeforeNone) }
        )
    }

    @ViewBuilder
    private var frameControls: some View {
        if model.backgroundSettings.requiresCanvasLayout {
            HStack(spacing: 8) {
                field("Padding", \.padding, 0...0.45, .percent())
                field("Corners", \.cornerRadius, 0...0.12, .percent())
                field("Shadow", \.shadow, 0...1, .percent())
            }
        } else {
            // Without a canvas there is nothing to pad, round or shadow.
            HStack(spacing: 10) {
                Text("Needs a backdrop to sit on")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.secondaryLabel)
                StudioRowButton(title: "Choose Backdrop", systemImage: "paintpalette", help: "Go to Backdrop") {
                    workspace.pick(.backdrop, in: model)
                }
            }
        }
    }

    private var tiltControls: some View {
        HStack(spacing: 8) {
            camera("Tilt X", \.tiltXDegrees, -45...45, .degrees(signed: true))
            camera("Tilt Y", \.tiltYDegrees, -45...45, .degrees(signed: true))
            camera("Zoom", \.zoom, 0.4...2.5, .magnification(fractionDigits: 2))
            StudioRowButton(systemImage: "arrow.counterclockwise", help: "Set it straight again") {
                onEditorAction()
                withAnimation(.canvasMoveIfAllowed) { model.backgroundSettings.camera = AnnotationCameraSettings() }
            }
            .disabled(model.backgroundSettings.camera.isDefault)
        }
    }

    private var focusControls: some View {
        HStack(spacing: 8) {
            InspectorToggle("Blur around the focus", isOn: settings(\.progressiveBlur.isEnabled))
            HStack(spacing: 8) {
                InspectorSegmented(
                    options: AnnotationProgressiveBlurMode.allCases,
                    isSelected: { $0 == model.backgroundSettings.progressiveBlur.mode },
                    onTap: {
                        onEditorAction()
                        model.backgroundSettings.progressiveBlur.mode = $0
                    },
                    label: { Text($0.title).font(.inspectorSegment) }
                )
                .frame(width: 160)
                field("Strength", \.progressiveBlur.strength, 0...40, .integer)
                field("Size", \.progressiveBlur.focusSize, 0...1, .percent())
            }
            .dimmed(!model.backgroundSettings.progressiveBlur.isEnabled)
        }
    }

    private var watermarkControls: some View {
        HStack(spacing: 8) {
            InspectorToggle("Show watermark", isOn: settings(\.watermark.isEnabled))
            HStack(spacing: 8) {
                TextField("Your name or site", text: settings(\.watermark.text, clearsFocus: false))
                    .inspectorTextField()
                    .focused(focusedField, equals: .watermarkText)
                    .onSubmit(onEditorAction)
                    .frame(width: 190)
                field("Opacity", \.watermark.opacity, 0...0.75, .percent())
            }
            .dimmed(!model.backgroundSettings.watermark.isEnabled)
        }
    }

    private var pointerControls: some View {
        HStack(spacing: 8) {
            InspectorToggle("Show pointer", isOn: Binding(
                get: { model.isPointerShown },
                set: { shown in
                    onEditorAction()
                    model.setPointerShown(shown)
                }
            ))
            HStack(spacing: 8) {
                PointerStylePicker(
                    options: AnnoPointerStyle.allCases,
                    selection: Binding(
                        get: { model.pointerStyle },
                        set: { style in
                            onEditorAction()
                            model.setPointerStyle(style)
                        }
                    ),
                    title: \.title,
                    artwork: { $0.vectorShape?.artwork ?? PointerArtworkCapture.defaultArtwork() }
                )
                .frame(width: CGFloat(AnnoPointerStyle.allCases.count) * 38)
                InspectorSlider(
                    "Size",
                    value: Binding(
                        get: { CGFloat(model.pointerMagnification) },
                        set: {
                            onEditorAction()
                            model.setPointerMagnification(Double($0))
                        }
                    ),
                    range: 0.5...8,
                    format: .magnification(fractionDigits: 1)
                )
                .frame(width: Self.fieldWidth)
            }
            .dimmed(!model.isPointerShown)
        }
    }

    // MARK: Fields

    private func field(
        _ title: String,
        _ keyPath: WritableKeyPath<AnnotationBackgroundSettings, CGFloat>,
        _ range: ClosedRange<CGFloat>,
        _ format: InspectorValueFormat
    ) -> some View {
        InspectorSlider(title, value: settings(keyPath), range: range, format: format)
            .frame(width: Self.fieldWidth)
    }

    private func camera(
        _ title: String,
        _ keyPath: WritableKeyPath<AnnotationCameraSettings, CGFloat>,
        _ range: ClosedRange<CGFloat>,
        _ format: InspectorValueFormat
    ) -> some View {
        InspectorSlider(
            title,
            value: Binding(
                get: { model.backgroundSettings.camera[keyPath: keyPath] },
                set: { value in
                    onEditorAction()
                    var camera = model.backgroundSettings.camera
                    camera.upgradeProjectionIfNeeded()
                    camera[keyPath: keyPath] = value
                    model.backgroundSettings.camera = camera
                }
            ),
            range: range,
            format: format
        )
        .frame(width: Self.fieldWidth)
    }

    private func settings<Value>(
        _ keyPath: WritableKeyPath<AnnotationBackgroundSettings, Value>,
        clearsFocus: Bool = true
    ) -> Binding<Value> {
        Binding(
            get: { model.backgroundSettings[keyPath: keyPath] },
            set: { value in
                if clearsFocus { onEditorAction() }
                model.backgroundSettings[keyPath: keyPath] = value
            }
        )
    }
}

private extension View {
    /// Controls of something that is switched off: on show, but asleep.
    func dimmed(_ isOff: Bool) -> some View {
        disabled(isOff).opacity(isOff ? 0.4 : 1)
    }
}
