//
//  AnnotationMockupEffectsInspector.swift
//  Screendrop
//

import SwiftUI

struct AnnotationProgressiveBlurInspector: View {
    @Binding var settings: AnnotationProgressiveBlurSettings
    /// What the focus pad previews.
    let scene: AnnotationFocusPadScene
    let onEditorAction: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: InspectorMetrics.groupSpacing) {
            VStack(alignment: .leading, spacing: InspectorMetrics.groupLabelSpacing) {
                InspectorGroupLabel("Apply to")

                InspectorSegmented(
                    options: AnnotationProgressiveBlurEdgeMode.allCases,
                    isSelected: { $0 == settings.edgeMode },
                    onTap: { edgeMode in
                        onEditorAction()
                        settings.edgeMode = edgeMode
                    },
                    label: { edgeMode in
                        Label(
                            edgeMode.title,
                            systemImage: edgeMode == .clipped
                                ? "photo"
                                : "rectangle.stack"
                        )
                        .font(.inspectorSegment)
                        .labelStyle(.titleAndIcon)
                        .help(
                            edgeMode == .clipped
                                ? "Blur only the screenshot content inside its frame"
                                : "Blur the transformed screenshot together with its background"
                        )
                    }
                )
            }

            VStack(alignment: .leading, spacing: InspectorMetrics.groupLabelSpacing) {
                InspectorGroupLabel("Mode")

                InspectorSegmented(
                    options: AnnotationProgressiveBlurMode.allCases,
                    isSelected: { $0 == settings.mode },
                    onTap: { mode in
                        onEditorAction()
                        settings.mode = mode
                    },
                    label: { mode in
                        Label(mode.title, systemImage: mode == .radial ? "scope" : "line.diagonal")
                            .font(.inspectorSegment)
                            .labelStyle(.titleAndIcon)
                    }
                )
            }

            VStack(alignment: .leading, spacing: InspectorMetrics.rowSpacing) {
                InspectorFieldPair {
                    InspectorSlider(
                        "Strength",
                        value: binding(\.strength),
                        range: 0...40,
                        format: .integer
                    )
                } trailing: {
                    InspectorSlider(
                        "Falloff",
                        value: binding(\.falloff),
                        range: 0...1,
                        format: .decimal(fractionDigits: 2)
                    )
                }

                InspectorFieldPair {
                    InspectorSlider(
                        "Focus",
                        value: binding(\.focusSize),
                        range: 0...1,
                        format: .percent()
                    )
                    .help(
                        settings.edgeMode == .clipped
                            ? "Choose the size of the sharp area inside the frame"
                            : "Choose the size of the sharp area across the scene"
                    )
                } trailing: {
                    if settings.mode == .directional {
                        InspectorSlider(
                            "Angle",
                            value: binding(\.directionDegrees),
                            range: 0...180,
                            format: .degrees()
                        )
                        .transition(.opacity)
                    } else {
                        Color.clear.frame(height: InspectorMetrics.controlHeight)
                    }
                }
            }

            VStack(alignment: .leading, spacing: InspectorMetrics.groupLabelSpacing) {
                HStack(spacing: 6) {
                    InspectorGroupLabel("Focus position")
                    Spacer(minLength: 0)
                    Text(focusPositionText)
                        .font(.inspectorNumeric)
                        .foregroundStyle(.tertiary)
                    if settings.focusPosition != CGPoint(x: 0.5, y: 0.5) {
                        InspectorResetButton(help: "Center the focus") {
                            onEditorAction()
                            withAnimation(.morphQuickIfAllowed) {
                                settings.focusPosition = CGPoint(x: 0.5, y: 0.5)
                            }
                        }
                        .transition(.blurPop)
                    }
                }
                .frame(height: 18)
                .animation(.morphQuickIfAllowed, value: settings.focusPosition == CGPoint(x: 0.5, y: 0.5))

                AnnotationFocusPad(
                    settings: $settings,
                    scene: scene,
                    onInteractionBegan: onEditorAction
                )
            }
        }
        .animation(.morphQuick, value: settings.mode)
    }

    private var focusPositionText: String {
        let x = Int((settings.focusPosition.x * 100).rounded())
        let y = Int((settings.focusPosition.y * 100).rounded())
        return "\(x), \(y)"
    }

    private func binding(_ keyPath: WritableKeyPath<AnnotationProgressiveBlurSettings, CGFloat>) -> Binding<CGFloat> {
        Binding(
            get: { settings[keyPath: keyPath] },
            set: { value in
                onEditorAction()
                settings[keyPath: keyPath] = value
            }
        )
    }
}
