//
//  AnnotationScreenshotBorderInspector.swift
//  Screendrop
//

import SwiftUI

struct AnnotationScreenshotBorderInspector: View {
    @Binding var settings: AnnotationScreenshotBorderSettings
    let onEditorAction: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: InspectorMetrics.rowSpacing) {
            InspectorRow(String(localized: "Color")) {
                AnnotationSwatchStrip(selectedSwatch: settings.color) { color in
                    onEditorAction()
                    settings.color = color
                }
            }

            InspectorFieldPair {
                InspectorSlider(
                    "Thickness",
                    value: binding(\.thickness),
                    range: 0.002...0.08,
                    format: .percent(fractionDigits: 1)
                )
            } trailing: {
                InspectorSlider(
                    "Opacity",
                    value: binding(\.opacity),
                    range: 0...1,
                    format: .percent()
                )
            }
        }
    }

    private func binding(
        _ keyPath: WritableKeyPath<AnnotationScreenshotBorderSettings, CGFloat>
    ) -> Binding<CGFloat> {
        Binding(
            get: { settings[keyPath: keyPath] },
            set: { value in
                onEditorAction()
                settings[keyPath: keyPath] = value
            }
        )
    }
}
