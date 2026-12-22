//
//  AnnotationToolRow.swift
//  Screendrop
//
//  The new screenshot editor's tools: everything that draws on the
//  screenshot in one glass capsule, one click each, and beside it what isn't
//  a tool: finding sensitive text, and the Look card. Above them are the
//  controls of the tool in hand or of what is picked on the canvas.
//  Everything in it is a pill or a circle, as in Studio's row.
//

import SwiftUI

/// The engine's tools as the row shows them.
struct AnnotationRowTool: GlassTool {
    let tool: AnnotationTool

    static let all: [Self] = [
        .select,
        .rectangle, .filledRectangle, .ellipse, .highlight,
        .arrow, .line, .freehand,
        .text, .numberedCircle,
        .pixelate, .blur,
    ].map(Self.init)

    var id: AnnotationTool { tool }

    var title: String {
        switch tool {
        case .filledRectangle: "Solid"
        case .line: "Line"
        case .freehand: "Draw"
        case .numberedCircle: "Number"
        case .highlight: "Spotlight"
        default: tool.title
        }
    }

    var systemImage: String {
        switch tool {
        case .select: "cursorarrow"
        case .filledRectangle: "rectangle.fill"
        case .freehand: "scribble.variable"
        case .numberedCircle: "1.circle"
        default: tool.systemImage
        }
    }

    var help: String {
        let text = tool == .highlight ? "Spotlight: dim everything outside an area" : title
        return tool.shortcutKey.map { "\(text) (\($0))" } ?? text
    }

    var startsGroup: Bool {
        switch tool {
        case .rectangle, .arrow, .text, .pixelate: true
        default: false
        }
    }
}

struct AnnotationToolRow: View {
    @Bindable var model: AnnotationEditorModel
    @Binding var isLookOpen: Bool
    let onEditorAction: () -> Void
    /// Shared with the crop bar, so the tools fold into it and back.
    let glass: Namespace.ID

    /// What Find Sensitive Text covers with: the redaction used last.
    @State private var redaction: AnnotationTool = .pixelate

    var body: some View {
        let showsOptions = model.selectionCount > 0 || model.selectedTool != .select
        VStack(spacing: 10) {
            // Select has nothing to set until something is picked.
            if showsOptions {
                AnnotationToolOptions(model: model, onEditorAction: onEditorAction)
                    .glassEffect(.regular, in: .capsule)
                    .glassEffectID("options", in: glass)
                    // Centred on its own, so a change of width up here never
                    // moves the tools below.
                    .frame(maxWidth: .infinity)
            }

            HStack(spacing: 10) {
                GlassToolPicker(
                    capsules: [AnnotationRowTool.all],
                    lit: AnnotationRowTool(tool: model.selectedTool),
                    groupGap: 8,
                    glassID: GlassCropBar.applyID,
                    glass: glass
                ) { picked in
                    onEditorAction()
                    model.selectTool(picked.tool)
                }

                HStack(spacing: 2) {
                    findSensitiveText
                    lookButton
                }
                .padding(4)
                .glassEffect(.regular, in: .capsule)
                .glassEffectID("look", in: glass)
            }
            .frame(maxWidth: .infinity)
        }
        .motion(.morph, value: showsOptions)
        .motion(.morph, value: model.selectedTool)
        .motion(.morph, value: model.selectionCount)
        .onChange(of: model.selectedTool) { _, tool in
            if tool.isRedactionTool { redaction = tool }
        }
    }

    private var findSensitiveText: some View {
        AnnotationRowAction(
            systemImage: "wand.and.sparkles",
            help: "Find sensitive text and \(redaction == .blur ? "blur" : "pixelate") it",
            isBusy: model.isSmartRedacting
        ) {
            onEditorAction()
            model.smartRedact(using: redaction)
        }
        .disabled(model.isSmartRedacting)
    }

    private var lookButton: some View {
        AnnotationRowAction(
            title: "Look",
            systemImage: "paintpalette",
            help: isLookOpen ? "Hide the look settings" : "Backdrop, frame, tilt, watermark and pointer",
            isOpen: isLookOpen
        ) {
            onEditorAction()
            withAnimation(.panelIfAllowed) { isLookOpen.toggle() }
        }
    }
}

/// A button among the tools, for what isn't one. Bare like them until it is
/// pointed at or what it opens is open.
private struct AnnotationRowAction: View {
    var title: String?
    let systemImage: String
    let help: String
    var isOpen = false
    var isBusy = false
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if isBusy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: systemImage).font(.system(size: 15, weight: .medium))
                }
                if let title {
                    Text(title).font(.system(size: 12.5, weight: .medium)).fixedSize()
                }
            }
            .foregroundStyle(isOpen ? Palette.label : Palette.secondaryLabel)
            .padding(.horizontal, title == nil ? 0 : 13)
            .frame(minWidth: 36, minHeight: 36, maxHeight: 36)
            .background {
                Capsule().fill(Color.primary.opacity(isOpen ? 0.1 : isHovering ? 0.05 : 0))
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { isHovering = $0 }
        .animation(.hover, value: isHovering)
        .help(help)
        .accessibilityLabel(title ?? help)
        .accessibilityAddTraits(isOpen ? .isSelected : [])
    }
}

// MARK: - Options

private struct AnnotationToolOptions: View {
    @Bindable var model: AnnotationEditorModel
    let onEditorAction: () -> Void

    private static let fieldWidth: CGFloat = 122

    private var isStylingSelection: Bool { model.selectionCount > 0 }

    /// The mouse pointer alone is picked; it has controls of its own.
    private var isPointerPicked: Bool {
        guard model.selectionCount == 1, let pointer = model.pointerShape else { return false }
        return model.engine.selectedIds.contains(pointer.id)
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(name)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Palette.label)
                .fixedSize()
                .padding(.trailing, 2)
            HStack(spacing: 8) {
                if isPointerPicked { pointerControls } else { markupControls }
                if isStylingSelection {
                    StudioRowButton(systemImage: "trash", help: "Delete (⌫)") {
                        model.deleteSelectedAnnotation()
                    }
                }
            }
        }
        .id(contentKey)
        .transition(AnyTransition(.blurReplace))
        // Every control is a pill as far from the glass at its end as from
        // the glass above it, so all the round ends share one centre.
        .environment(\.inspectorUsesPills, true)
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .frame(height: 44)
        .fixedSize()
    }

    private var name: String {
        if model.selectionCount > 1 { return "\(model.selectionCount) Selected" }
        if isPointerPicked { return "Pointer" }
        return AnnotationRowTool(tool: model.inspectedTool ?? model.selectedTool).title
    }

    /// One kind of thing keeps its controls while another of the kind is
    /// picked, so a slider being dragged is never swapped out.
    private var contentKey: String {
        "\(isStylingSelection)-\(name)"
    }

    @ViewBuilder
    private var markupControls: some View {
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
        if !isStylingSelection, model.selectedTool == .highlight {
            Text("Drag over what to keep bright")
                .font(.system(size: 12))
                .foregroundStyle(Palette.secondaryLabel)
                .padding(.trailing, 10)
        }
    }

    @ViewBuilder
    private var pointerControls: some View {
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
}
