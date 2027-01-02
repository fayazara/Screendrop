//
//  AnnotationInspector.swift
//  Screendrop
//

import AppKit
import SwiftUI

// MARK: - Inspector

enum AnnotationEditorFocusedField: Hashable {
    case watermarkText
}

/// Sections that fold with a chevron rather than a feature switch.
private enum AnnotationInspectorAdvancedSection: String, Hashable, CaseIterable {
    case camera
}

private enum AnnotationInspectorSectionState {
    static let expandedSectionsKey = "annotationInspector.expandedAdvancedSections"

    static func loadExpandedSections() -> Set<AnnotationInspectorAdvancedSection> {
        let rawValues = UserDefaults.standard.stringArray(forKey: expandedSectionsKey) ?? []
        return Set(rawValues.compactMap(AnnotationInspectorAdvancedSection.init(rawValue:)))
    }

    static func saveExpandedSections(_ sections: Set<AnnotationInspectorAdvancedSection>) {
        UserDefaults.standard.set(sections.map(\.rawValue), forKey: expandedSectionsKey)
    }
}

struct AnnotationEditorInspector: View {
    @Bindable var model: AnnotationEditorModel
    @Bindable var wallpaperStore: AnnotationWallpaperStore
    @Bindable var backgroundPresetStore: AnnotationBackgroundPresetStore
    let focusedField: FocusState<AnnotationEditorFocusedField?>.Binding
    let onEditorAction: () -> Void
    let onPickWallpaper: () -> Void
    /// Set where the list floats in a glass card: it is told how tall the
    /// list is, and the picked annotation's style is shown elsewhere.
    var onFloatingHeight: ((CGFloat) -> Void)?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
    @State private var expandedAdvancedSections: Set<AnnotationInspectorAdvancedSection> = AnnotationInspectorSectionState.loadExpandedSections()

    /// Cards or the plain list, shared with Studio. Settings → Experimental.
    @AppStorage(ScreendropPreferences.studioCardInspectorKey) private var usesCards = false
    /// A small copy of the screenshot for the blur's focus pad.
    @State private var focusPadImage: CGImage?

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: usesCards ? InspectorCardMetrics.spacing : 0) {
                canvasSection

                pointerSection

                InspectorSection(
                    "Frame",
                    accessory: {
                        if !usesDefaultFrame {
                            sectionResetButton("Reset padding, corners, shadow and alignment") {
                                let defaults = AnnotationBackgroundSettings()
                                model.backgroundSettings.padding = defaults.padding
                                model.backgroundSettings.cornerRadius = defaults.cornerRadius
                                model.backgroundSettings.shadow = defaults.shadow
                                model.backgroundSettings.shadowStyle = defaults.shadowStyle
                                model.backgroundSettings.alignment = defaults.alignment
                            }
                        }
                    }
                ) {
                    AnnotationFrameInspector(
                        settings: Binding(
                            get: { model.backgroundSettings },
                            set: { model.backgroundSettings = $0 }
                        ),
                        wallpaperStore: wallpaperStore,
                        onEditorAction: onEditorAction,
                        onPickWallpaper: onPickWallpaper,
                        onPreview: { model.previewBackground($0, isHovering: $1) },
                        onEndPreview: { model.previewBackground = nil }
                    )
                }

                InspectorSection(
                    "Border",
                    summary: AnnotationInspectorSummary.border(model.backgroundSettings.border),
                    isOn: Binding(
                        get: { model.backgroundSettings.border.isEnabled },
                        set: { isEnabled in
                            onEditorAction()
                            var border = model.backgroundSettings.border
                            border.isEnabled = isEnabled
                            model.backgroundSettings.setBorder(border)
                        }
                    ),
                    toggleTitle: "Enable border",
                    accessory: {
                        if model.backgroundSettings.border != AnnotationScreenshotBorderSettings(),
                           model.backgroundSettings.border.isEnabled {
                            sectionResetButton("Reset border") {
                                var border = AnnotationScreenshotBorderSettings()
                                border.isEnabled = true
                                model.backgroundSettings.setBorder(border)
                            }
                        }
                    }
                ) {
                    AnnotationScreenshotBorderInspector(
                        settings: Binding(
                            get: { model.backgroundSettings.border },
                            set: { model.backgroundSettings.setBorder($0) }
                        ),
                        onEditorAction: onEditorAction
                    )
                }


                InspectorSection(
                    "Camera",
                    summary: AnnotationInspectorSummary.camera(model.backgroundSettings.camera),
                    isExpanded: expansionBinding(for: .camera),
                    accessory: {
                        if !model.backgroundSettings.camera.isDefault {
                            InspectorResetButton(help: "Reset camera") {
                                onEditorAction()
                                withAnimation(.canvasMoveIfAllowed) {
                                    model.backgroundSettings.camera = AnnotationCameraSettings()
                                }
                            }
                            .transition(.blurPop)
                        }
                    }
                ) {
                    AnnotationCameraInspector(
                        settings: Binding(
                            get: { model.backgroundSettings.camera },
                            set: { model.backgroundSettings.camera = $0 }
                        ),
                        onEditorAction: onEditorAction
                    )
                }

                InspectorSection(
                    "Progressive Blur",
                    summary: AnnotationInspectorSummary.progressiveBlur(model.backgroundSettings.progressiveBlur),
                    isOn: featureBinding(\.progressiveBlur.isEnabled),
                    toggleTitle: "Enable progressive blur",
                    accessory: {
                        if model.backgroundSettings.progressiveBlur != AnnotationProgressiveBlurSettings(),
                           model.backgroundSettings.progressiveBlur.isEnabled {
                            sectionResetButton("Reset progressive blur") {
                                var blur = AnnotationProgressiveBlurSettings()
                                blur.isEnabled = true
                                model.backgroundSettings.progressiveBlur = blur
                            }
                        }
                    }
                ) {
                    AnnotationProgressiveBlurInspector(
                        settings: Binding(
                            get: { model.backgroundSettings.progressiveBlur },
                            set: { model.backgroundSettings.progressiveBlur = $0 }
                        ),
                        scene: AnnotationFocusPadScene(
                            image: focusPadImage,
                            imageSize: model.imageSize,
                            background: model.backgroundSettings
                        ),
                        onEditorAction: onEditorAction
                    )
                }


                InspectorSection(
                    "Watermark",
                    summary: AnnotationInspectorSummary.watermark(model.backgroundSettings.watermark),
                    isOn: featureBinding(\.watermark.isEnabled),
                    toggleTitle: "Enable watermark",
                    accessory: {
                        if model.backgroundSettings.watermark != AnnotationWatermarkSettings(),
                           model.backgroundSettings.watermark.isEnabled {
                            sectionResetButton("Reset watermark") {
                                var watermark = AnnotationWatermarkSettings()
                                watermark.isEnabled = true
                                model.backgroundSettings.watermark = watermark
                            }
                        }
                    }
                ) {
                    AnnotationWatermarkInspector(
                        settings: Binding(
                            get: { model.backgroundSettings.watermark },
                            set: { model.backgroundSettings.watermark = $0 }
                        ),
                        focusedField: focusedField,
                        onFocusCleared: onEditorAction
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(.top, usesCards ? InspectorCardMetrics.margin : 0)
            .padding(.bottom, usesCards ? 12 : 0)
            .environment(\.inspectorUsesCards, usesCards)
            .environment(\.inspectorUsesListHeaders, !usesCards)
            .padding(.bottom, isFloating ? 10 : 0)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onFloatingHeight?($0) }
        }
        .scrollBounceBehavior(isFloating ? .basedOnSize : .automatic)
        .scrollContentBackground(.hidden)
        .scrollEdgeEffectSoftIfAvailable()
        // Only while the blur is on: the pad is the one thing that needs it.
        .task(id: focusPadImageKey) {
            guard focusPadImageKey != nil else { return }
            focusPadImage = await AnnotationFocusPadScene.thumbnail(of: model.previewImage)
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
    }

    private var focusPadImageKey: ObjectIdentifier? {
        guard model.backgroundSettings.progressiveBlur.isEnabled else { return nil }
        return model.previewImage.map(ObjectIdentifier.init)
    }

    private var usesDefaultFrame: Bool {
        let settings = model.backgroundSettings
        let defaults = AnnotationBackgroundSettings()
        return settings.padding == defaults.padding
            && settings.cornerRadius == defaults.cornerRadius
            && settings.shadow == defaults.shadow
            && settings.shadowStyle == defaults.shadowStyle
            && settings.alignment == defaults.alignment
    }

    private var isFloating: Bool { onFloatingHeight != nil }

    private var sidebarBackground: Color {
        if isFloating { return .clear }
        if usesCards { return InspectorControlPalette.groupedBackground }
        return colorScheme == .dark ? Color(nsColor: .windowBackgroundColor) : .white
    }

    // MARK: Canvas

    /// The saved style and the canvas shape, then the selection's style.
    /// In cards they are one Canvas card, as in Studio; in the list they
    /// head the panel untitled, with the Annotation section between them.
    @ViewBuilder
    private var canvasSection: some View {
        if usesCards {
            InspectorSection("Canvas") {
                VStack(alignment: .leading, spacing: InspectorMetrics.rowSpacing) {
                    styleStrip
                    aspectRatioPicker
                }
            }
            annotationSection
        } else {
            styleStrip
                .padding(.horizontal, InspectorMetrics.horizontalPadding)
                .padding(.top, 12)
            annotationSection
            aspectRatioPicker
                .padding(.horizontal, InspectorMetrics.horizontalPadding)
                .padding(.top, 10)
                .padding(.bottom, 2)
        }
    }

    private var styleStrip: some View {
        AnnotationStyleStrip(
            model: model,
            presetStore: backgroundPresetStore,
            onEditorAction: onEditorAction
        )
    }

    /// Only while a styled tool is picked or an annotation is selected;
    /// with nothing to style it would be filler.
    @ViewBuilder
    private var annotationSection: some View {
        if !isFloating, model.hasInspectorStyleControls {
            InspectorSection("Annotation") {
                styleControls
            }
        }
    }

    /// The canvas shape leads the look, as in Studio: no title of its own
    /// in the list, just the choice.
    private var aspectRatioPicker: some View {
        InspectorSegmented(
            options: AnnotationBackgroundAspectRatio.allCases,
            isSelected: { $0 == model.backgroundSettings.aspectRatio },
            onTap: { ratio in
                onEditorAction()
                model.backgroundSettings.aspectRatio = ratio
            },
            label: { ratio in
                Text(ratio.title)
                    .font(.inspectorSegment)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        )
            // The ratio shapes the background canvas; there is none
            // to shape without one.
            .disabled(!model.backgroundSettings.usesCanvasLayout)
            .opacity(model.backgroundSettings.usesCanvasLayout ? 1 : 0.4)
    }

    private func expansionBinding(
        for section: AnnotationInspectorAdvancedSection
    ) -> Binding<Bool> {
        Binding(
            get: { expandedAdvancedSections.contains(section) },
            set: { isExpanded in
                if isExpanded {
                    expandedAdvancedSections.insert(section)
                } else {
                    expandedAdvancedSections.remove(section)
                }
                AnnotationInspectorSectionState.saveExpandedSections(expandedAdvancedSections)
            }
        )
    }

    /// A feature switch in a section header. The section folds with it.
    private func featureBinding(
        _ keyPath: WritableKeyPath<AnnotationBackgroundSettings, Bool>
    ) -> Binding<Bool> {
        Binding(
            get: { model.backgroundSettings[keyPath: keyPath] },
            set: { value in
                onEditorAction()
                model.backgroundSettings[keyPath: keyPath] = value
            }
        )
    }

    /// Restores a switched-on feature's defaults without switching it off.
    private func sectionResetButton(_ help: String, reset: @escaping () -> Void) -> some View {
        InspectorResetButton(help: help) {
            onEditorAction()
            withAnimation(.canvasMoveIfAllowed) { reset() }
        }
        .transition(.blurPop)
    }

    // MARK: Pointer

    /// The mouse pointer, hidden until switched on. It then sits where the
    /// capture recorded it, as a shape that drags and resizes on the canvas.
    private var pointerSection: some View {
        InspectorSection(
            "Pointer",
            summary: model.isPointerShown ? model.pointerStyle.title : nil,
            isOn: Binding(
                get: { model.isPointerShown },
                set: { shown in
                    onEditorAction()
                    model.setPointerShown(shown)
                }
            ),
            toggleTitle: "Show pointer"
        ) {
            VStack(alignment: .leading, spacing: InspectorMetrics.rowSpacing) {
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
                    artwork: { style in
                        style.vectorShape?.artwork ?? PointerArtworkCapture.defaultArtwork()
                    }
                )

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
            }
        }
    }

    // MARK: Tools & style

    @ViewBuilder
    private var styleControls: some View {
        if model.selectionCount > 1 {
            Text("\(model.selectionCount) annotations selected")
                .font(.inspectorLabel)
                .foregroundStyle(.secondary)
        }

        if model.isTextStyleAvailable {
            AnnotationTextStyleControls(model: model)
        } else {
            if model.isColorStyleAvailable {
                InspectorRow("Color") {
                    AnnotationSwatchStrip(selectedSwatch: model.selectedSwatch) { swatch in
                        onEditorAction()
                        model.setSwatch(swatch)
                    }
                }
            }

            if model.isStrokeStyleAvailable {
                InspectorRow("Stroke") {
                    AnnotationStrokePicker(strokeWidth: model.strokeWidth) { strokeWidth in
                        onEditorAction()
                        model.setStrokeWidth(strokeWidth)
                    }
                }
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
            }
        }
    }
}

// MARK: - Section summaries

/// One-line readouts for collapsed section headers. `nil` means the section
/// has nothing active worth announcing.
private enum AnnotationInspectorSummary {
    static func border(_ settings: AnnotationScreenshotBorderSettings) -> String? {
        guard settings.isEnabled else { return nil }
        if let browser = settings.shownBrowser { return browser.browser.title }
        let thickness = InspectorValueFormat.percent(fractionDigits: 1).displayString(for: settings.thickness)
        let title = settings.style == .glass ? "Glass" : settings.color.title
        return "\(title) · \(thickness)"
    }

    static func camera(_ settings: AnnotationCameraSettings) -> String? {
        guard !settings.isDefault else { return nil }
        var parts: [String] = []
        let angles = [
            settings.tiltXDegrees, settings.tiltYDegrees, settings.rollDegrees,
            settings.rotationXDegrees, settings.rotationYDegrees
        ]
        if angles.contains(where: { abs($0) > 0.0001 }) {
            parts.append("Angled")
        }
        if abs(settings.zoom - 1) > 0.0001 {
            parts.append(InspectorValueFormat.magnification(fractionDigits: 2).displayString(for: settings.zoom))
        }
        if abs(settings.panX) > 0.0001 || abs(settings.panY) > 0.0001 {
            parts.append("Panned")
        }
        if parts.isEmpty {
            parts.append("FOV \(InspectorValueFormat.degrees().displayString(for: settings.fieldOfViewDegrees))")
        }
        return parts.joined(separator: " · ")
    }

    static func progressiveBlur(_ settings: AnnotationProgressiveBlurSettings) -> String? {
        guard settings.isEnabled else { return nil }
        return "\(settings.mode.title) · \(Int(settings.strength.rounded()))"
    }

    static func watermark(_ settings: AnnotationWatermarkSettings) -> String? {
        let text = settings.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard settings.isEnabled, !text.isEmpty else { return nil }
        return "“\(text)”"
    }
}
