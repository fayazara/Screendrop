import AppKit
import Foundation

/// What the keyboard and the context menu do to the selection.
extension AnnoEditor {
    // MARK: - Selecting and deleting

    func selectAll() {
        cancelInteraction()
        tool = .select
        selectedIds = Set(document.shapes.map(\.id))
        notifyChanged()
    }

    /// Adds a pasted image on top of every shape and selects it, ready to move or resize.
    func insertImage(_ props: ImageProps, centeredAt center: Vec) {
        guard interaction.isIdle else { return }
        stopEditingText()
        markUndo()
        let shape = AnnoShape(
            x: center.x - props.w / 2,
            y: center.y - props.h / 2,
            kind: .image(props)
        )
        document.add(shape)
        tool = .select
        selectedIds = [shape.id]
        notifyChanged()
    }

    var constrainedSelectionBounds: Box? {
        let boxes = selectedShapes.filter { !$0.isImage }.compactMap { document.pageBounds($0.id) }
        return boxes.isEmpty ? nil : Box.common(boxes)
    }

    func deleteSelected() {
        cancelInteraction()
        stopEditingText()
        let doomed = selectedIds
        guard !doomed.isEmpty else { return }
        markUndo()
        // An arrow that pointed at one of them stays where it is.
        detachArrows(from: doomed)
        document.delete(doomed)
        selectedIds.removeAll()
        setHovered(nil)
        notifyChanged()
    }

    /// Return: types into the selected text or callout. False when there is none.
    func editSelectedText() -> Bool {
        guard interaction.isIdle, editingTextId == nil, selectedIds.count == 1,
              let shape = selectedShapes.first, shape.isTypable else { return false }
        startEditingText(shape.id)
        return true
    }

    // MARK: - Moving

    /// Moves the selection by whole steps. Holding an arrow key is one step to undo.
    func nudgeSelected(dx: Double, dy: Double) {
        guard interaction.isIdle, !selectedIds.isEmpty else { return }
        let delta = Vec(dx, dy)
        let move = constrainedSelectionBounds.map { limitedMove(delta, of: $0) } ?? delta
        guard move.x != 0 || move.y != 0 else { return }
        performStream(.nudge) {
            detachArrows(selectedIds)
            for id in selectedIds {
                document.update(id) { shape in
                    shape.x += move.x
                    shape.y += move.y
                }
            }
        }
    }

    // MARK: - Order

    nonisolated enum OrderChange { case front, forward, backward, back }

    func reorderSelected(_ change: OrderChange) {
        guard interaction.isIdle, !selectedIds.isEmpty else { return }
        performStream(nil) { document.reorder(selectedIds, change) }
    }

    // MARK: - Copies

    /// Shapes on their own, with the attachments between them. Those to anything else are let go
    /// of, drawn as they are.
    func copyOf(_ ids: Set<AnnoShapeID>) -> AnnoDocument.Snapshot {
        let apart = AnnoEditor()
        apart.document.restore(document.snapshot())
        apart.detachArrows(ids)
        return AnnoDocument.Snapshot(
            shapes: apart.document.shapes.filter { ids.contains($0.id) },
            bindings: apart.document.bindings.filter { ids.contains($0.arrowId) && ids.contains($0.toId) }
        )
    }

    /// Adds copies of shapes and returns them. A callout whose number is taken gets the next one,
    /// and there is only ever one mouse pointer.
    @discardableResult
    func insert(_ content: AnnoDocument.Snapshot) -> Set<AnnoShapeID> {
        var ids: [AnnoShapeID: AnnoShapeID] = [:]
        for shape in content.shapes {
            if shape.isPointer, document.shapes.contains(where: \.isPointer) { continue }
            var copy = AnnoShape(
                x: shape.x, y: shape.y, rotation: shape.rotation, opacity: shape.opacity, kind: shape.kind
            )
            if case var .numbered(props) = copy.kind,
               document.shapes.contains(where: { $0.numberedProps?.value == props.value }) {
                props.value = nextNumberedValue
                copy.kind = .numbered(props)
            }
            ids[shape.id] = copy.id
            document.add(copy)
        }
        for var binding in content.bindings {
            guard let arrow = ids[binding.arrowId], let target = ids[binding.toId] else { continue }
            binding.arrowId = arrow
            binding.toId = target
            document.setBinding(binding)
        }
        return Set(ids.values)
    }

    func duplicateSelected() {
        guard interaction.isIdle, !selectedIds.isEmpty else { return }
        place(copyOf(selectedIds), step: pageDistance(forScreen: 14).rounded(.up))
    }

    func copySelected(to pasteboard: NSPasteboard = .general) {
        guard interaction.isIdle, !selectedIds.isEmpty,
              let data = try? JSONEncoder().encode(copyOf(selectedIds)) else { return }
        pasteboard.clearContents()
        pasteboard.setData(data, forType: Self.pasteboardType)
        // Text also pastes into other apps.
        let text = selectedShapes.compactMap(\.textProps?.text).joined(separator: "\n")
        if !text.isEmpty { pasteboard.setString(text, forType: .string) }
    }

    func cutSelected(to pasteboard: NSPasteboard = .general) {
        guard interaction.isIdle, !selectedIds.isEmpty else { return }
        copySelected(to: pasteboard)
        deleteSelected()
    }

    static let pasteboardType = NSPasteboard.PasteboardType("com.fayazahmed.Screendrop.annotations")

    static func canPaste(from pasteboard: NSPasteboard = .general) -> Bool {
        pasteboard.availableType(from: [pasteboardType]) != nil
    }

    func paste(from pasteboard: NSPasteboard = .general) {
        guard interaction.isIdle, let data = pasteboard.data(forType: Self.pasteboardType),
              let content = try? JSONDecoder().decode(AnnoDocument.Snapshot.self, from: data) else { return }
        place(content, step: 0)
    }

    /// Adds shapes, clear of any that are already exactly there, and selects them.
    private func place(_ content: AnnoDocument.Snapshot, step: Double) {
        guard !content.shapes.isEmpty else { return }
        stopEditingText()
        let taken = document.shapes
        markUndo()
        let added = insert(content)
        guard !added.isEmpty else { return discardEmptyUndoStep() }
        tool = .select
        selectedIds = added

        let apart = Swift.max(1, pageDistance(forScreen: 14).rounded(.up))
        var offset = step
        while offset < apart * 100, selectedShapes.contains(where: { copy in
            taken.contains { abs($0.x - copy.x - offset) < 0.5 && abs($0.y - copy.y - offset) < 0.5 && $0.rotation == copy.rotation }
        }) { offset += apart }
        var move = Vec(offset, offset)
        let box = Box.common(added.compactMap { document.pageBounds($0) })
        if let limits = pageLimits {
            // Shapes from a larger screenshot come into view, or to its middle if they don't fit.
            let moved = Box(box.x + move.x, box.y + move.y, box.w, box.h)
            move = Vec.add(move, Vec.sub(keptInside(moved), moved.point))
            if limits.w < box.w { move.x = limits.midX - box.midX }
            if limits.h < box.h { move.y = limits.midY - box.midY }
        }
        for id in added {
            document.update(id) { shape in
                shape.x += move.x
                shape.y += move.y
            }
        }
        notifyChanged()
    }
}
