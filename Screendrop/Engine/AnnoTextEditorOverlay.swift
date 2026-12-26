import AppKit
import QuartzCore

/// The text view that takes the keys while a text or a callout's number is typed into.
///
/// It doesn't show the text. The canvas goes on drawing that, exactly as it does before and after;
/// this adds the caret and the selected range. So starting to type, or stopping, can't move a
/// single pixel of it. For the caret to sit right between those glyphs the two are laid out the
/// same: with `TextMeasure`'s attributes, at the size the shape has on the page, and scaled to the
/// screen as a finished layout. A layout made at the zoomed size would break lines and place glyphs
/// differently.
///
/// Being a real `NSTextView` it has input methods, dictation, spelling and the usual keys.
@MainActor
final class AnnoTextEditorOverlay: NSTextView, NSTextViewDelegate {
    private weak var editor: AnnoEditor?
    private(set) var editedShapeId: AnnoShapeID?

    /// Typing has its own history while the text is open. Closed, it is one step of the editor's.
    private let typingUndo = UndoManager()
    /// What the layout was last styled from.
    private var styled: TextProps?
    /// Room round the text for the caret at its ends, in page units.
    private var padding = 0.0
    /// AppKit's own caret would be scaled along with the layout: a hair on a small canvas and a bar
    /// on a large one. This one lies beside the view, in screen points.
    let caret = AnnoCaretView()
    private var keyObservers: [NSObjectProtocol] = []

    override init(frame: NSRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
    }

    required init?(coder: NSCoder) { nil }

    convenience init(editor: AnnoEditor, shapeId: AnnoShapeID) {
        let storage = NSTextStorage()
        let layout = CaretOnlyLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: CGSize(width: 100, height: 1_000_000))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        layout.addTextContainer(container)
        self.init(frame: .zero, textContainer: container)
        self.editor = editor
        editedShapeId = shapeId

        isRichText = false
        importsGraphics = false
        usesFontPanel = false
        drawsBackground = false
        isVerticallyResizable = false
        isHorizontallyResizable = false
        textContainerInset = .zero
        focusRingType = .none
        allowsUndo = true
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isContinuousSpellCheckingEnabled = false
        isGrammarCheckingEnabled = false
        delegate = self
    }

    private var typed: (shape: AnnoShape, props: TextProps, origin: Vec)? {
        guard let editor, let editedShapeId, let shape = editor.document.shape(editedShapeId),
              let text = shape.typedText else { return nil }
        return (shape, text.props, text.origin)
    }

    private var isNumber: Bool { typed?.shape.numberedProps != nil }

    // MARK: - Layout

    /// The inset AppKit works with is rounded, and cut down when the view is small.
    override var textContainerOrigin: NSPoint { NSPoint(x: padding, y: padding) }

    func load(_ selection: AnnoEditor.TextSelection) {
        guard let typed else { return }
        string = typed.props.text
        sync()
        let length = (string as NSString).length
        switch selection {
        case .all: setSelectedRange(NSRange(location: 0, length: length))
        case .end: setSelectedRange(NSRange(location: length, length: 0))
        case let .at(page):
            let local = typed.shape.pageTransform.inverse.applyToPoint(page)
            let index = characterIndexForInsertion(at: NSPoint(
                x: local.x - typed.origin.x + padding, y: local.y - typed.origin.y + padding
            ))
            setSelectedRange(NSRange(location: index, length: 0))
        }
    }

    /// Takes the shape's style and lies exactly over it.
    func sync() {
        guard let editor, let typed else { return }
        let props = typed.props, zoom = editor.viewport.scale
        restyle(props, caret: typed.shape.numberedProps?.swatch.numberedCircleTextNSColor ?? props.swatch.nsColor)

        // The canvas may have a frame yet to come.
        guard editor.viewport.imageFrame.width > 0 else { return }
        padding = 4 / zoom
        let size = TextMeasure.measure(props)
        textContainer?.size = CGSize(width: size.width, height: 1_000_000)
        let bounds = CGRect(x: 0, y: 0, width: size.width + 2 * padding, height: size.height + 2 * padding)
        let corner = editor.pageToScreen(typed.shape.pageTransform.applyToPoint(
            Vec(typed.origin.x - padding, typed.origin.y - padding)
        ))
        frameRotation = 0
        frame = CGRect(x: corner.x, y: corner.y, width: bounds.width * zoom, height: bounds.height * zoom)
        self.bounds = bounds
        // The canvas is flipped, so turning clockwise is positive here as it is on the page.
        frameRotation = typed.shape.rotation * 180 / .pi
        needsDisplay = true
        updateCaret()
    }

    private func restyle(_ props: TextProps, caret: NSColor) {
        var style = props
        style.text = ""
        style.w = 0
        guard style != styled, let textStorage else { return }
        styled = style
        let attributes = TextMeasure.attributes(props)
        // Not `font =` or `alignment =`, which count as typing and could be undone.
        textStorage.setAttributes(attributes, range: NSRange(location: 0, length: textStorage.length))
        defaultParagraphStyle = TextMeasure.paragraphStyle(props)
        typingAttributes = attributes
        insertionPointColor = .clear
        self.caret.color = caret
    }

    // MARK: - Caret

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        caret.removeFromSuperview()
        superview?.addSubview(caret)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        keyObservers.forEach(NotificationCenter.default.removeObserver)
        keyObservers = window.map { window in
            [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification].map { name in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.updateCaret() }
                }
            }
        } ?? []
    }

    override func becomeFirstResponder() -> Bool {
        defer { DispatchQueue.main.async { [weak self] in self?.updateCaret() } }
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        caret.isHidden = true
        return super.resignFirstResponder()
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        updateCaret()
    }

    /// Where the caret is, in the view's own space, with no width.
    var caretRect: CGRect? {
        guard let layoutManager, let textContainer, selectedRange().length == 0 else { return nil }
        layoutManager.ensureLayout(for: textContainer)
        let index = selectedRange().location, text = string as NSString
        var rect = CGRect.zero
        if index == text.length, layoutManager.extraLineFragmentTextContainer != nil {
            rect = layoutManager.extraLineFragmentRect
            rect.origin.x = layoutManager.extraLineFragmentUsedRect.minX
        } else {
            let range = NSRange(location: index, length: 0)
            var count = 0
            guard let rects = layoutManager.rectArray(
                forCharacterRange: range, withinSelectedCharacterRange: range, in: textContainer, rectCount: &count
            ), count > 0 else { return nil }
            rect = rects[0]
        }
        return CGRect(x: rect.minX + padding, y: rect.minY + padding, width: 0, height: rect.height)
    }

    private func updateCaret() {
        guard let superview, window?.isKeyWindow == true, window?.firstResponder === self, let rect = caretRect else {
            caret.isHidden = true
            return
        }
        let zoom = editor?.viewport.scale ?? 1
        caret.show(at: convert(rect.origin, to: superview), height: rect.height * zoom, degrees: frameRotation)
    }

    // MARK: - Typing

    func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString text: String?) -> Bool {
        guard isNumber, let text else { return true }
        let next = (string as NSString).replacingCharacters(in: range, with: text)
        return next.count <= 4 && next.allSatisfy { $0.isASCII && $0.isNumber }
    }

    func textDidChange(_ notification: Notification) {
        guard let editor, let editedShapeId else { return }
        // A callout always has a number; an emptied one waits for the next, with the old one shown.
        if isNumber, string.isEmpty || String(Int(string) ?? 0) != string {
            if let value = Int(string) { editor.updateEditingText(editedShapeId, to: String(value)) }
            string = typed?.props.text ?? ""
            selectAll(nil)
            typingUndo.removeAllActions()
        } else {
            editor.updateEditingText(editedShapeId, to: string)
        }
        sync()
    }

    func undoManager(for view: NSTextView) -> UndoManager? { typingUndo }

    // Style comes from the shape, never from where the text was copied.
    override func paste(_ sender: Any?) { pasteAsPlainText(sender) }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        switch (flags, key) {
        case (.command, "\r"), (.command, "\u{3}"): editor?.stopEditingText()
        case (.command, "z"): if typingUndo.canUndo { typingUndo.undo() }
        case ([.command, .shift], "z"): if typingUndo.canRedo { typingUndo.redo() }
        case (.command, "b"): editor?.onTextStyleKey?(.bold)
        case (.command, "i"): editor?.onTextStyleKey?(.italic)
        case (.command, "u"): editor?.onTextStyleKey?(.underline)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    override func insertNewline(_ sender: Any?) {
        if isNumber { editor?.stopEditingText() } else { super.insertNewline(sender) }
    }

    override func insertTab(_ sender: Any?) { editor?.stopEditingText() }
    override func cancelOperation(_ sender: Any?) { editor?.stopEditingText() }
}

/// A blinking caret two points wide, at any zoom.
final class AnnoCaretView: NSView {
    static let width: CGFloat = 2
    var color = NSColor.controlAccentColor { didSet { layer?.backgroundColor = color.cgColor } }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Self.width / 2
        isHidden = true
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Stands solid while it moves, then goes on blinking.
    func show(at top: CGPoint, height: CGFloat, degrees: CGFloat) {
        let angle = degrees * .pi / 180
        frameRotation = 0
        frame = CGRect(
            x: top.x - cos(angle) * Self.width / 2, y: top.y - sin(angle) * Self.width / 2,
            width: Self.width, height: height
        )
        frameRotation = degrees
        isHidden = false
        layer?.backgroundColor = color.cgColor
        let blink = CAKeyframeAnimation(keyPath: "opacity")
        blink.values = [1, 1, 0, 0, 1]
        blink.keyTimes = [0, 0.5, 0.6, 0.9, 1]
        blink.duration = 1.1
        blink.repeatCount = .infinity
        layer?.add(blink, forKey: "blink")
    }
}

/// Lays text out without drawing it, but for the line under what an input method is composing.
private final class CaretOnlyLayoutManager: NSLayoutManager {
    /// The selection lies over the text here, so it is always see-through. AppKit would make it a
    /// solid grey while the keys go elsewhere, and hide the text.
    override func fillBackgroundRectArray(
        _ rects: UnsafePointer<NSRect>, count: Int, forCharacterRange range: NSRange, color: NSColor
    ) {
        AnnoTheme.selectionStroke.withAlphaComponent(0.35).setFill()
        for index in 0..<count { rects[index].fill(using: .sourceOver) }
    }

    override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        guard let view = firstTextView, view.hasMarkedText() else { return }
        let marked = NSIntersectionRange(
            glyphRange(forCharacterRange: view.markedRange(), actualCharacterRange: nil), glyphsToShow
        )
        guard marked.length > 0 else { return }
        AnnoTheme.selectionStroke.setFill()
        let thickness = Swift.max(1, view.convertFromBacking(NSSize(width: 0, height: 2)).height)
        enumerateLineFragments(forGlyphRange: marked) { [self] _, _, container, line, _ in
            let part = NSIntersectionRange(line, marked)
            guard part.length > 0 else { return }
            let rect = boundingRect(forGlyphRange: part, in: container).offsetBy(dx: origin.x, dy: origin.y)
            NSRect(x: rect.minX, y: rect.maxY - thickness, width: rect.width, height: thickness).fill()
        }
    }
}
