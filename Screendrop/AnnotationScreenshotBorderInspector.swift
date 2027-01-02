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
            InspectorSegmented(
                options: AnnotationScreenshotBorderSettings.Style.allCases,
                isSelected: { $0 == settings.style },
                onTap: { onEditorAction(); settings.style = $0 },
                label: { Text($0.rawValue.capitalized).font(.inspectorSegment) }
            )
            .accessibilityLabel("Border style")

            if settings.style == .browser {
                BrowserFrameInspector(settings: $settings.browser, onEditorAction: onEditorAction)
            } else {
                ringControls
            }
        }
    }

    @ViewBuilder
    private var ringControls: some View {
        if settings.style == .glass {
            InspectorRow("Tint") {
                InspectorSegmented(
                    options: AnnotationScreenshotBorderSettings.Tint.allCases,
                    isSelected: { $0 == settings.tint },
                    onTap: { onEditorAction(); settings.tint = $0 },
                    label: { Text($0.rawValue.capitalized).font(.inspectorSegment) }
                )
            }
        }
        if settings.style == .solid || settings.tint == .custom {
            InspectorRow("Color") {
                AnnotationSwatchStrip(selectedSwatch: settings.color) { color in
                    onEditorAction()
                    settings.color = color
                }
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
        if settings.style == .glass {
            InspectorSlider("Blur", value: binding(\.blur), range: 0...1, format: .percent())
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
