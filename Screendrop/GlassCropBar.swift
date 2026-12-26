//
//  GlassCropBar.swift
//  Screendrop
//
//  Crop mode's controls, floating over the bottom of an editor's canvas:
//  ratio, size, reset, cancel, and the one inked action that applies the crop.
//  The screenshot editor and Studio crop through the same bar.
//

import SwiftUI

struct GlassCropBar: View {
    let session: CropSession
    let onCancel: () -> Void
    let onApply: () -> Void
    /// Called before a control changes the selection.
    var onInteraction: () -> Void = {}
    /// A host's namespace, for a bar that morphs out of the host's own glass.
    /// The host then supplies the `GlassEffectContainer`.
    var namespace: Namespace.ID? = nil

    /// The inked Crop button's glass ID, for a host shape to morph into.
    static let applyID = "apply"

    @Namespace private var ownNamespace
    @AppStorage(ScreendropPreferences.cropSnapsToEdgesKey) private var snapsToEdges = true
    @State private var isTypingSize = false

    var body: some View {
        if namespace != nil {
            row
        } else {
            GlassEffectContainer(spacing: GlassMetrics.containerSpacing) {
                row
            }
        }
    }

    private var glass: Namespace.ID { namespace ?? ownNamespace }

    private var row: some View {
        HStack(spacing: GlassMetrics.gap) {
            GlassMenuButton(
                title: session.aspect.title,
                systemImage: "aspectratio",
                help: "Crop ratio and snapping"
            ) {
                Picker("Ratio", selection: Binding(get: { session.aspect }, set: setAspect)) {
                    ForEach(CropAspectRatio.allCases) { aspect in
                        Text(aspect.title).tag(aspect)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()

                Divider()
                Toggle("Snap to Edges", isOn: $snapsToEdges)
                    .help("Hold Command while dragging to place an edge freely")
            }
            .glassEffectID("aspect", in: glass)

            CropSizeField(session: session, isTyping: $isTypingSize)
                .glassEffectID("size", in: glass)

            GlassCapsuleButton(title: "Reset", systemImage: "arrow.counterclockwise") {
                onInteraction()
                withAnimation(.canvasMoveIfAllowed) { session.reset() }
            }
            .help("Select the whole picture")
            .glassEffectID("reset", in: glass)

            // While a size is typed, Return and Escape belong to it.
            GlassIconButton(systemImage: "xmark", help: "Cancel Crop (Esc)", action: onCancel)
                .keyboardShortcut(isTypingSize ? nil : .cancelAction)
                .glassEffectID("cancel", in: glass)

            GlassCapsuleButton(title: "Crop", systemImage: "checkmark", isProminent: true, action: onApply)
                .keyboardShortcut(isTypingSize ? nil : .defaultAction)
                .help("Apply the crop (Return)")
                .glassEffectID(Self.applyID, in: glass)
        }
    }

    private func setAspect(_ aspect: CropAspectRatio) {
        onInteraction()
        withAnimation(.canvasMoveIfAllowed) { session.setAspect(aspect) }
    }
}

/// The selection's size in pixels. Either number can be clicked and typed.
private struct CropSizeField: View {
    private enum Side { case width, height }

    let session: CropSession
    @Binding var isTyping: Bool

    @State private var editing: Side?
    @State private var draft = ""
    @State private var selection: TextSelection?
    @FocusState private var focus: Side?

    var body: some View {
        HStack(spacing: 5) {
            number(.width)
            Text("×").foregroundStyle(Palette.secondaryLabel)
            number(.height)
        }
        .font(.dsNumeric)
        .padding(.horizontal, 10)
        .frame(height: GlassMetrics.buttonSize)
        .fixedSize()
        .glassEffect(.regular, in: .capsule)
        .help("Crop size in pixels. Click a number to type one.")
        .onChange(of: focus) { old, _ in
            // Tab has already moved on to the other number.
            if old != nil, old == editing { end(commit: true) }
        }
        .onChange(of: session.isDragging) { _, dragging in
            if dragging { end(commit: false) }
        }
        .onChange(of: editing != nil) { _, typing in isTyping = typing }
        .onDisappear { isTyping = false }
    }

    private func value(_ side: Side) -> Int {
        Int(side == .width ? session.rect.width : session.rect.height)
    }

    private func number(_ side: Side) -> some View {
        // As wide as the largest size it can show, so the bar never shifts.
        Text(verbatim: String(Int(side == .width ? session.bounds.width : session.bounds.height)))
            .hidden()
            .overlay {
                if editing == side {
                    TextField("", text: $draft, selection: $selection)
                        .textFieldStyle(.plain)
                        .multilineTextAlignment(.center)
                        .focused($focus, equals: side)
                        // Focused once it exists: asking before does nothing.
                        .onAppear { focus = side }
                        .onSubmit { end(commit: true) }
                        .onExitCommand { end(commit: false) }
                        .onKeyPress(.tab) {
                            end(commit: true)
                            begin(side == .width ? .height : .width)
                            return .handled
                        }
                        .accessibilityLabel(side == .width ? "Crop width" : "Crop height")
                } else {
                    Text(verbatim: String(value(side)))
                        .foregroundStyle(Palette.label)
                        .fixedSize()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .onTapGesture { begin(side) }
                        .accessibilityLabel(side == .width ? "Crop width" : "Crop height")
                        .accessibilityValue("\(value(side)) pixels")
                        .accessibilityAddTraits(.isButton)
                }
            }
    }

    private func begin(_ side: Side) {
        end(commit: true)
        draft = String(value(side))
        selection = TextSelection(range: draft.startIndex..<draft.endIndex)
        editing = side
    }

    private func end(commit: Bool) {
        guard let side = editing else { return }
        editing = nil
        focus = nil
        guard commit, let typed = Int(draft.filter(\.isNumber)), typed > 0, typed != value(side) else { return }
        withAnimation(.canvasMoveIfAllowed) {
            if side == .width { session.setSize(width: CGFloat(typed)) } else { session.setSize(height: CGFloat(typed)) }
        }
    }
}
