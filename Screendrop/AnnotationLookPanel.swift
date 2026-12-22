//
//  AnnotationLookPanel.swift
//  Screendrop
//
//  Every setting of one look tool, in a glass panel at the side of the new
//  screenshot editor. The tool row holds the controls used most; this opens
//  from it for the rest, and is only as tall as what it holds.
//

import SwiftUI

struct AnnotationLookPanel: View {
    @Bindable var model: AnnotationEditorModel
    let tool: AnnotationEditorTool
    let wallpaperStore: AnnotationWallpaperStore
    let focusedField: FocusState<AnnotationEditorFocusedField?>.Binding
    /// The room the stage has for it; past this it scrolls.
    let maxHeight: CGFloat
    let onEditorAction: () -> Void
    let onPickWallpaper: () -> Void
    let onClose: () -> Void

    @AppStorage(ScreendropPreferences.studioCardInspectorKey) private var usesCards = false
    @State private var contentHeight: CGFloat = 0
    /// A small copy of the screenshot for the blur's focus pad.
    @State private var focusPadImage: CGImage?

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
                switch tool {
                case .frame: framePage
                case .tilt: tiltPage
                case .focus: focusPage
                case .watermark: watermarkPage
                default: EmptyView()
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(.bottom, 14)
            .environment(\.inspectorUsesCards, usesCards)
            .environment(\.inspectorUsesListHeaders, !usesCards)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .id(tool)
        .scrollBounceBehavior(.basedOnSize)
        .scrollContentBackground(.hidden)
        .frame(width: StudioInspectorMetrics.width, height: min(max(contentHeight, 60), max(maxHeight, 120)))
        .clipShape(.rect(cornerRadius: StudioInspectorMetrics.radius))
        .glassEffect(.regular, in: .rect(cornerRadius: StudioInspectorMetrics.radius))
        .task(id: focusPadImageKey) {
            guard focusPadImageKey != nil else { return }
            focusPadImage = await AnnotationFocusPadScene.thumbnail(of: model.previewImage)
        }
    }

    private var focusPadImageKey: ObjectIdentifier? {
        tool == .focus ? model.previewImage.map(ObjectIdentifier.init) : nil
    }

    // MARK: Pages

    @ViewBuilder
    private var framePage: some View {
        let defaults = AnnotationBackgroundSettings()
        let settings = model.backgroundSettings
        header(resets: settings.padding != defaults.padding
            || settings.cornerRadius != defaults.cornerRadius
            || settings.shadow != defaults.shadow
            || settings.shadowStyle != defaults.shadowStyle
            || settings.alignment != defaults.alignment
        ) {
            var updated = model.backgroundSettings
            updated.padding = defaults.padding
            updated.cornerRadius = defaults.cornerRadius
            updated.shadow = defaults.shadow
            updated.shadowStyle = defaults.shadowStyle
            updated.alignment = defaults.alignment
            model.backgroundSettings = updated
        }
        page {
            AnnotationFrameInspector(
                settings: $model.backgroundSettings,
                wallpaperStore: wallpaperStore,
                showsBackground: false,
                onEditorAction: onEditorAction,
                onPickWallpaper: onPickWallpaper,
                onPreview: { _, _ in },
                onEndPreview: {}
            )
        }
        InspectorSection(
            "Border",
            isOn: isOn(\.border.isEnabled),
            toggleTitle: "Enable border",
            accessory: { EmptyView() }
        ) {
            AnnotationScreenshotBorderInspector(
                settings: $model.backgroundSettings.border,
                onEditorAction: onEditorAction
            )
        }
    }

    @ViewBuilder
    private var tiltPage: some View {
        header(resets: !model.backgroundSettings.camera.isDefault) {
            model.backgroundSettings.camera = AnnotationCameraSettings()
        }
        page {
            AnnotationCameraInspector(settings: $model.backgroundSettings.camera, onEditorAction: onEditorAction)
        }
    }

    @ViewBuilder
    private var focusPage: some View {
        let blur = model.backgroundSettings.progressiveBlur
        header(isOn: isOn(\.progressiveBlur.isEnabled)) {
            var reset = AnnotationProgressiveBlurSettings()
            reset.isEnabled = true
            model.backgroundSettings.progressiveBlur = reset
        }
        page(isActive: blur.isEnabled) {
            AnnotationProgressiveBlurInspector(
                settings: $model.backgroundSettings.progressiveBlur,
                scene: AnnotationFocusPadScene(
                    image: focusPadImage,
                    imageSize: model.imageSize,
                    background: model.backgroundSettings
                ),
                onEditorAction: onEditorAction
            )
        }
    }

    @ViewBuilder
    private var watermarkPage: some View {
        header(isOn: isOn(\.watermark.isEnabled)) {
            var reset = AnnotationWatermarkSettings()
            reset.isEnabled = true
            reset.text = model.backgroundSettings.watermark.text
            model.backgroundSettings.watermark = reset
        }
        page(isActive: model.backgroundSettings.watermark.isEnabled) {
            AnnotationWatermarkInspector(
                settings: $model.backgroundSettings.watermark,
                focusedField: focusedField,
                onFocusCleared: onEditorAction
            )
        }
    }

    // MARK: Pieces

    private func isOn(_ keyPath: WritableKeyPath<AnnotationBackgroundSettings, Bool>) -> Binding<Bool> {
        Binding(
            get: { model.backgroundSettings[keyPath: keyPath] },
            set: { value in
                onEditorAction()
                model.backgroundSettings[keyPath: keyPath] = value
            }
        )
    }

    /// The tool's name, a way back to its defaults, its switch, and close.
    private func header(
        isOn: Binding<Bool>? = nil,
        resets: Bool = true,
        reset: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 6) {
            Image(systemName: tool.systemImage)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Palette.secondaryLabel)
                .frame(width: 18)
            Text(tool.title)
                .font(.dsHeadline)
                .foregroundStyle(Palette.label)
            Spacer(minLength: 4)
            if resets, isOn?.wrappedValue != false {
                InspectorResetButton(help: "Reset \(tool.title)") {
                    onEditorAction()
                    withAnimation(.canvasMoveIfAllowed) { reset() }
                }
            }
            if let isOn {
                InspectorToggle(tool.title, isOn: isOn)
            }
            InspectorIconButton(systemName: "xmark", help: "Close (Esc)", action: onClose)
                .keyboardShortcut(.cancelAction)
        }
        .padding(.leading, InspectorMetrics.horizontalPadding - 2)
        .padding(.trailing, 10)
        .padding(.top, 10)
        .padding(.bottom, 2)
    }

    private func page<Content: View>(
        isActive: Bool = true,
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .padding(.horizontal, InspectorMetrics.horizontalPadding)
            .padding(.top, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .disabled(!isActive)
            .opacity(isActive ? 1 : 0.45)
    }
}
