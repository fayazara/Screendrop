import CoreGraphics
import Foundation

/// Typing: into a text, or into a callout's number. The text view that takes the keys is
/// `AnnoTextEditorOverlay`; what is typed goes straight into the shape, which the canvas draws the
/// way it always does.
extension AnnoEditor {
    /// Where the caret goes as editing starts.
    enum TextSelection {
        case all, end
        case at(Vec)
    }

    private func newTextProps() -> TextProps {
        var props = TextProps()
        props.swatch = currentSwatch
        props.fontSize = currentTextFontSize
        props.fontFamily = currentFontFamily
        props.isBold = currentTextIsBold
        props.isItalic = currentTextIsItalic
        props.isUnderline = currentTextIsUnderline
        props.align = currentTextAlign
        return props
    }

    /// Starts a text where the canvas was clicked: the click is on the middle of the first line, at
    /// the end it grows from.
    func createText(at page: Vec) {
        markUndo()
        let props = newTextProps()
        let size = TextMeasure.measure(props)
        let shift: Double = switch props.align {
        case .start: 0
        case .middle: Double(size.width) / 2
        case .end: Double(size.width)
        }
        let shape = AnnoShape(
            x: (page.x - shift).rounded(), y: (page.y - Double(size.height) / 2).rounded(), kind: .text(props)
        )
        document.add(shape)
        startEditingText(shape.id, isNew: true)
    }

    /// Dragging the text tool sets the width the text wraps into.
    func beginTextBox(_ start: PointerInfo) {
        beginStep()
        let start = limited(start)
        var props = newTextProps()
        props.autoSize = false
        let shape = AnnoShape(
            x: start.pagePoint.x,
            y: (start.pagePoint.y - Double(TextMeasure.lineHeight(props)) / 2).rounded(),
            kind: .text(props)
        )
        document.add(shape)
        selectedIds = [shape.id]
        setInteraction(.creatingText(id: shape.id, origin: start.pagePoint))
    }

    func stretchText(_ id: AnnoShapeID, from origin: Vec, to pointer: PointerInfo) {
        let x = limited(pointer).pagePoint.x
        document.update(id) { shape in
            guard case var .text(props) = shape.kind else { return }
            props.w = Swift.max(TextMeasure.minWidth, abs(x - origin.x).rounded())
            shape.x = (x < origin.x ? origin.x - props.w : origin.x).rounded()
            shape.kind = .text(props)
        }
    }

    /// Opens a shape for typing. The step undo goes back to is marked here, and dropped again if
    /// nothing was typed; a new text has marked its own.
    func startEditingText(_ id: AnnoShapeID, selecting: TextSelection = .all, isNew: Bool = false) {
        guard let shape = document.shape(id), shape.isTypable else { return }
        stopEditingText()
        if !isNew { markUndo() }
        selectedIds = [id]
        setHovered(nil)
        textSelection = isNew ? .end : selecting
        editingTextId = id
        onEditingTextChanged?(id)
        notifyChanged()
    }

    /// Closes the text. One left empty is thrown away.
    func stopEditingText() {
        guard let id = editingTextId else { return }
        editingTextId = nil
        if let props = document.shape(id)?.textProps,
           props.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            detachArrows(from: [id])
            document.delete([id])
            selectedIds.remove(id)
        }
        discardEmptyUndoStep()
        onEditingTextChanged?(nil)
        if tool == .text { tool = .select }
        notifyChanged()
    }

    /// What was typed. The text keeps the side it is aligned to where it is.
    func updateEditingText(_ id: AnnoShapeID, to text: String) {
        guard var shape = document.shape(id) else { return }
        switch shape.kind {
        case let .text(before):
            guard before.text != text else { return }
            var after = before
            after.text = text
            shape.kind = .text(after)
            shiftToAlignment(&shape, before, after)
        case var .numbered(props):
            guard let value = Int(text), value != props.value else { return }
            props.value = value
            shape.kind = .numbered(props)
        default:
            return
        }
        document.update(shape)
        notifyChanged()
    }

    /// Moves a text whose width changed so that it grew from the side it is aligned to: evenly both
    /// ways for centred text, and to the left when it is set right.
    func shiftToAlignment(_ shape: inout AnnoShape, _ before: TextProps, _ after: TextProps) {
        let share: Double = switch after.align {
        case .start: 0
        case .middle: 0.5
        case .end: 1
        }
        guard share > 0 else { return }
        let grown = Double(TextMeasure.measure(after).width - TextMeasure.measure(before).width)
        guard grown != 0 else { return }
        // Along the text's own line, so turned text grows the right way too.
        let shift = Vec.rot(Vec(grown * share, 0), shape.rotation)
        shape.x -= shift.x
        shape.y -= shift.y
    }
}

nonisolated extension AnnoShape {
    /// Whether a double click types into it.
    var isTypable: Bool { isText || numberedProps != nil }

    /// The text to edit and where its box starts, in the shape's own space.
    var typedText: (props: TextProps, origin: Vec)? {
        switch kind {
        case let .text(props): (props, Vec(0, 0))
        case let .numbered(props): (props.label, props.labelOrigin)
        default: nil
        }
    }
}

nonisolated extension NumberedProps {
    /// The number as a text, sized to fit the disc.
    var label: TextProps {
        let text = String(value)
        let share = switch text.count {
        case ...2: 0.54
        case 3: 0.44
        default: 0.34
        }
        var props = TextProps()
        props.text = text
        props.swatch = swatch
        props.fontSize = diameter * share
        return props
    }

    /// Centres the digits themselves rather than their line box, whose room for ascenders and
    /// descenders would leave them looking low.
    var labelOrigin: Vec {
        let digits = TextMeasure.glyphPath(label).boundingBoxOfPath
        return Vec(diameter / 2 - digits.midX, diameter / 2 - digits.midY)
    }
}
