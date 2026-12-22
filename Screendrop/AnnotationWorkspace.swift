//
//  AnnotationWorkspace.swift
//  Screendrop
//
//  What the new screenshot editor's window remembers, apart from the
//  screenshot: the tool in hand and whether its full settings are open.
//
//  There are two kinds of tool. Markup tools draw on the screenshot, and
//  each stands for a family of the engine's `AnnotationTool`s: Shape is the
//  outline, the solid and the circle. Look tools change how the screenshot
//  is presented; while one is in hand the engine holds its select tool, so
//  a drag on the canvas never draws by accident.
//

import SwiftUI

enum AnnotationEditorTool: String, CaseIterable, Identifiable, GlassTool {
    case select, shape, arrow, draw, text, number, spotlight, redact
    case backdrop, frame, tilt, focus, watermark, pointer

    static let markup: [Self] = [.select, .shape, .arrow, .draw, .text, .number, .spotlight, .redact]
    static let look: [Self] = [.backdrop, .frame, .tilt, .focus, .watermark, .pointer]

    var id: String { rawValue }

    var title: String {
        switch self {
        case .select: "Select"
        case .shape: "Shape"
        case .arrow: "Arrow"
        case .draw: "Draw"
        case .text: "Text"
        case .number: "Number"
        case .spotlight: "Spotlight"
        case .redact: "Redact"
        case .backdrop: "Backdrop"
        case .frame: "Frame"
        case .tilt: "Tilt"
        case .focus: "Focus"
        case .watermark: "Watermark"
        case .pointer: "Pointer"
        }
    }

    var systemImage: String {
        switch self {
        case .select: "cursorarrow"
        case .shape: "square.on.circle"
        case .arrow: "arrow.up.right"
        case .draw: "scribble.variable"
        case .text: "textformat"
        case .number: "1.circle"
        case .spotlight: "square.dashed.inset.filled"
        case .redact: "eye.slash"
        case .backdrop: "paintpalette"
        case .frame: "macwindow"
        case .tilt: "rotate.3d"
        case .focus: "camera.aperture"
        case .watermark: "signature"
        case .pointer: "cursorarrow.motionlines"
        }
    }

    var help: String {
        switch self {
        case .select: "Select (H)"
        case .shape: "Shape (R, O)"
        case .arrow: "Arrow or line (A, L)"
        case .draw: "Draw freehand"
        case .text: "Text (T)"
        case .number: "Numbered steps (1)"
        case .spotlight: "Spotlight: dim everything outside an area"
        case .redact: "Redact: pixelate or blur (P, B)"
        case .backdrop: "Backdrop"
        case .frame: "Frame: padding, corners, shadow and border"
        case .tilt: "Tilt the screenshot in 3D"
        case .focus: "Focus: blur everything but one area"
        case .watermark: "Watermark"
        case .pointer: "Show the mouse pointer"
        }
    }

    var isLook: Bool { Self.look.contains(self) }

    /// The engine's tools a markup tool stands for, its usual one first.
    var variants: [AnnotationTool] {
        switch self {
        case .select: [.select]
        case .shape: [.rectangle, .filledRectangle, .ellipse]
        case .arrow: [.arrow, .line]
        case .draw: [.freehand]
        case .text: [.text]
        case .number: [.numberedCircle]
        case .spotlight: [.highlight]
        case .redact: [.pixelate, .blur]
        default: []
        }
    }

    init(for tool: AnnotationTool) {
        self = Self.markup.first { $0.variants.contains(tool) } ?? .select
    }

    /// More settings than the row has room for.
    var hasPanel: Bool {
        switch self {
        case .frame, .tilt, .focus, .watermark: true
        default: false
        }
    }
}

@MainActor
@Observable
final class AnnotationWorkspace {
    /// The look tool in hand; none while a markup tool is.
    private(set) var look: AnnotationEditorTool?
    var isPanelOpen = false
    /// The variant each markup tool was last used as.
    private var lastVariant: [AnnotationEditorTool: AnnotationTool] = [:]
    /// Padding and corners from before the background was set to None.
    @ObservationIgnored var frameBeforeNone: AnnotationBackgroundSettings.FrameMemory?

    /// The tool the bead is on. Something picked on the canvas belongs to
    /// Select, whichever tool made it, but for the mouse pointer: that has a
    /// tool with all its controls.
    func lit(in model: AnnotationEditorModel) -> AnnotationEditorTool {
        if isPointerPicked(in: model) { return .pointer }
        if !isStylingSelection(in: model), let look { return look }
        return AnnotationEditorTool(for: model.selectedTool)
    }

    /// The controls are about what is picked on the canvas.
    func isStylingSelection(in model: AnnotationEditorModel) -> Bool {
        _ = model.revision
        return model.selectionCount > 0 && !isPointerPicked(in: model)
    }

    private func isPointerPicked(in model: AnnotationEditorModel) -> Bool {
        _ = model.revision
        let picked = model.engine.selectedIds
        guard picked.count == 1,
              let shape = model.engine.shapes.first(where: { picked.contains($0.id) }),
              case .pointer = shape.kind else { return false }
        return true
    }

    func pick(_ tool: AnnotationEditorTool, in model: AnnotationEditorModel) {
        if tool.isLook {
            look = tool
            model.putDownTool()
        } else {
            take(lastVariant[tool] ?? tool.variants[0], in: model)
        }
    }

    /// Takes up one of the engine's tools, from the row or the keyboard.
    func take(_ tool: AnnotationTool, in model: AnnotationEditorModel) {
        look = nil
        lastVariant[AnnotationEditorTool(for: tool)] = tool
        model.selectTool(tool)
    }

    func showsPanel(in model: AnnotationEditorModel) -> Bool {
        let tool = lit(in: model)
        guard isPanelOpen, !model.isCropping, tool.hasPanel else { return false }
        return tool != .frame || model.backgroundSettings.requiresCanvasLayout
    }
}
