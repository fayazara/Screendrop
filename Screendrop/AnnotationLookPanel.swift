//
//  AnnotationLookPanel.swift
//  Screendrop
//
//  How the screenshot is presented, all in one glass card at the side of the
//  new screenshot editor: the inspector's own list, so nothing here takes a
//  tool in hand first. Only as tall as what it holds.
//

import SwiftUI

struct AnnotationLookPanel: View {
    let model: AnnotationEditorModel
    let wallpaperStore: AnnotationWallpaperStore
    let presetStore: AnnotationBackgroundPresetStore
    let focusedField: FocusState<AnnotationEditorFocusedField?>.Binding
    /// The room the stage has for it; past this it scrolls.
    let maxHeight: CGFloat
    let onEditorAction: () -> Void
    let onPickWallpaper: () -> Void

    @State private var contentHeight: CGFloat = 0

    var body: some View {
        AnnotationEditorInspector(
            model: model,
            wallpaperStore: wallpaperStore,
            backgroundPresetStore: presetStore,
            focusedField: focusedField,
            onEditorAction: onEditorAction,
            onPickWallpaper: onPickWallpaper,
            onFloatingHeight: { contentHeight = $0 }
        )
        .frame(width: StudioInspectorMetrics.width, height: min(max(contentHeight, 60), max(maxHeight, 120)))
        .clipShape(.rect(cornerRadius: StudioInspectorMetrics.radius))
        .glassEffect(.regular, in: .rect(cornerRadius: StudioInspectorMetrics.radius))
    }
}
