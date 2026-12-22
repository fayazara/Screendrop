//
//  AnnotationStage.swift
//  Screendrop
//
//  The new screenshot editor's canvas and the glass over it. The screenshot
//  has the whole window, on a flat ground tinted from its own background.
//  The tools float under it, with the controls of the one in hand in a
//  capsule just above; a tool with more to it opens a panel at the side.
//  Cropping folds the tools into the crop bar.
//

import SwiftUI

struct AnnotationStage<Failure: View>: View {
    @Bindable var model: AnnotationEditorModel
    let workspace: AnnotationWorkspace
    let wallpaperStore: AnnotationWallpaperStore
    let presetStore: AnnotationBackgroundPresetStore
    let focusedField: FocusState<AnnotationEditorFocusedField?>.Binding
    let toast: (text: String, isError: Bool)?
    let onEditorAction: () -> Void
    let onPickWallpaper: () -> Void
    let onClearToast: () -> Void
    let onApplyCrop: () -> Void
    let onCancelCrop: () -> Void
    /// Shown when the screenshot can't be opened.
    @ViewBuilder let failure: (String) -> Failure

    @State private var tint: NSColor?
    @Namespace private var glass

    /// Under the picture: the tools, and their controls above them.
    private static var bottomReserve: CGFloat { 98 }
    private static var bottomPadding: CGFloat { 14 }

    var body: some View {
        GeometryReader { proxy in
            canvas
                // The panel takes its room from the canvas, so nothing it
                // changes is ever hidden behind it.
                .padding(.trailing, showsPanel ? StudioInspectorMetrics.width + StudioInspectorMetrics.margin : 0)
                .overlay(alignment: .topTrailing) {
                    if showsPanel {
                        AnnotationLookPanel(
                            model: model,
                            tool: workspace.lit(in: model),
                            wallpaperStore: wallpaperStore,
                            focusedField: focusedField,
                            maxHeight: proxy.size.height - Self.bottomPadding - GlassToolPicker<AnnotationEditorTool>.height - 24,
                            onEditorAction: onEditorAction,
                            onPickWallpaper: onPickWallpaper,
                            onClose: { withAnimation(.panelIfAllowed) { workspace.isPanelOpen = false } }
                        )
                        .padding(.trailing, StudioInspectorMetrics.margin)
                        .transition(.blurPop)
                    }
                }
        }
        .frame(minWidth: 860, minHeight: 580)
        .overlay(alignment: .bottom) {
            if hasImage { chrome }
        }
        .background { ground.ignoresSafeArea() }
        .containerBackground(ground, for: .window)
        .motion(.panel, value: showsPanel)
        .task(id: model.backgroundSettings.style) {
            let next = await StudioGround.tint(of: model.backgroundSettings.style)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.35)) { tint = next }
        }
    }

    private var ground: Color { StudioGround.color(for: tint) }

    private var showsPanel: Bool { hasImage && workspace.showsPanel(in: model) }

    private var hasImage: Bool {
        model.previewImage != nil && model.imageSize != .zero
    }

    @ViewBuilder
    private var canvas: some View {
        if let image = model.previewImage, model.imageSize != .zero {
            AnnotationCanvas(
                model: model,
                image: image,
                bottomReserve: Self.bottomReserve,
                onEditorInteraction: onEditorAction
            )
        } else {
            Group {
                if let message = model.errorMessage {
                    failure(message)
                } else {
                    ProgressView().controlSize(.large)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: Chrome

    private var chrome: some View {
        ZStack(alignment: .bottom) {
            HStack(spacing: 8) {
                AnnotationZoomControl(model: model)
                if model.isPreviewDownscaled {
                    LowResolutionPreviewNotice()
                }
                Spacer(minLength: 0)
                if model.isCropping {
                    CropResolutionBadge(size: model.cropPixelSize)
                        .transition(.blurPop)
                }
            }
            .frame(height: GlassToolPicker<AnnotationEditorTool>.height)
            .padding(.horizontal, 16)

            VStack(spacing: 10) {
                if let toast {
                    AnnotationDockToast(
                        text: toast.text,
                        systemImage: toast.isError ? "exclamationmark.triangle.fill" : "sparkles"
                    )
                    .id(toast.text)
                    .onTapGesture(perform: onClearToast)
                    .help("Click to dismiss")
                    .transition(.rise)
                }

                GlassEffectContainer(spacing: GlassMetrics.containerSpacing) {
                    if model.isCropping {
                        cropBar
                    } else {
                        AnnotationToolRow(
                            model: model,
                            workspace: workspace,
                            wallpaperStore: wallpaperStore,
                            presetStore: presetStore,
                            focusedField: focusedField,
                            onEditorAction: onEditorAction,
                            onPickWallpaper: onPickWallpaper,
                            glass: glass
                        )
                    }
                }
                .motion(.morph, value: model.isCropping)
            }
        }
        .padding(.bottom, Self.bottomPadding)
        .motion(.morph, value: toast?.text)
    }

    private var cropBar: some View {
        GlassCropBar(
            aspect: model.cropAspect,
            onAspectChange: { aspect in
                onEditorAction()
                withAnimation(.canvasMoveIfAllowed) { model.setCropAspect(aspect) }
            },
            onReset: {
                onEditorAction()
                withAnimation(.canvasMoveIfAllowed) { model.resetCrop() }
            },
            onCancel: onCancelCrop,
            onApply: onApplyCrop,
            namespace: glass
        )
        .frame(height: GlassToolPicker<AnnotationEditorTool>.height)
    }
}
