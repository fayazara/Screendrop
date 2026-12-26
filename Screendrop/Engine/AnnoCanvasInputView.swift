import AppKit
import SwiftUI

/// Everything the canvas takes in: the pointer, the pen, the trackpad, and the text caret.
///
/// An AppKit view over the picture rather than SwiftUI gestures, because the engine needs what
/// those leave out: which press of a double click this is, where exactly the button went down, the
/// modifier keys changing in the middle of a drag, pen pressure, and every point of a freehand
/// stroke. It draws nothing itself.
struct AnnoCanvasInput: NSViewRepresentable {
    /// Taking a drag over from the engine while the picture is being cropped.
    struct Crop {
        var begin: (CGPoint) -> Void
        var move: (CGPoint) -> Void
        var end: () -> Void
        var cursor: (CGPoint) -> NSCursor
    }

    let editor: AnnoEditor
    /// Where the canvas is in the view, to scroll along with a drag only where there is more of it.
    var canvasFrame: CGRect
    /// The screenshot, and all an export contains, in the view.
    var imageFrame: CGRect
    var imageSize: CGSize
    var boundaryFrame: CGRect
    /// Undoes the tilt of the picture. Identity when it lies flat.
    var unproject: (CGPoint) -> CGPoint = { $0 }
    /// The part of the view a tilted picture takes presses in.
    var activeRect: CGRect?
    var crop: Crop?
    /// Bumped by the model on every change, for the cursor to follow.
    var revision = 0

    var onPasteImage: (() -> Void)?
    var onPress: () -> Void = {}
    /// After a click or a drag, with the engine already up to date.
    var onRelease: () -> Void = {}
    /// Whether the pointer is over the canvas with no button down.
    var onIdleHover: (Bool) -> Void = { _ in }
    var onPan: (CGFloat, CGFloat) -> Void = { _, _ in }
    var onZoom: (CGFloat, CGPoint) -> Void = { _, _ in }
    var onBeginPinch: (CGPoint) -> Void = { _ in }
    var onPinch: (CGFloat) -> Void = { _ in }
    var onEndPinch: () -> Void = {}

    func makeNSView(context: Context) -> AnnoCanvasInputView {
        let view = AnnoCanvasInputView()
        view.configure(self)
        return view
    }

    func updateNSView(_ view: AnnoCanvasInputView, context: Context) { view.configure(self) }

    static func dismantleNSView(_ view: AnnoCanvasInputView, coordinator: ()) { view.releaseResources() }
}

@MainActor
final class AnnoCanvasInputView: NSView, NSGestureRecognizerDelegate, NSMenuItemValidation {
    private var input: AnnoCanvasInput?
    private var editor: AnnoEditor? { input?.editor }
    var unproject: ((CGPoint) -> CGPoint)? { input?.unproject }

    private enum Drag { case engine, crop, pan(last: CGPoint) }
    private var drag: Drag?
    /// Where the drag is, for keys and scrolling to move it on from.
    private var lastPointer = PointerInfo(screenPoint: Vec(), pagePoint: Vec())
    private var pressLocation = CGPoint.zero
    private var viewLocation = CGPoint.zero
    private var isSpaceDown = false
    private var isIdleHover = false

    private var scrollTimer: Timer?
    private(set) var textOverlay: AnnoTextEditorOverlay?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var focusRingType: NSFocusRingType { get { .none } set {} }

    // MARK: - Setup

    func configure(_ input: AnnoCanvasInput) {
        let isNew = self.input?.editor !== input.editor
        self.input = input
        let editor = input.editor
        if isNew {
            editor.onEditingTextChanged = { [weak self] in self?.showText($0) }
            editor.onViewportChange = { [weak self] in self?.textOverlay?.sync() }
        }
        editor.pageLimits = Self.pageRect(input.boundaryFrame, input)
        if editor.editingTextId != textOverlay?.editedShapeId { showText(editor.editingTextId) }
        textOverlay?.sync()
        // Later: finding out what the pointer is over asks SwiftUI, which is in the middle of this.
        if drag == nil, isIdleHover {
            DispatchQueue.main.async { [weak self] in self?.refreshCursor() }
        }
    }

    private static func pageRect(_ rect: CGRect, _ input: AnnoCanvasInput) -> Box? {
        guard !rect.isEmpty, input.imageFrame.width > 0, input.imageSize.width > 0 else { return nil }
        let scale = input.imageFrame.width / input.imageSize.width
        // Whole pixels, so an edge dragged to the picture's lands on it.
        func page(_ value: CGFloat) -> Double {
            let value = Double(value / scale)
            return abs(value - value.rounded()) < 0.01 ? value.rounded() : value
        }
        let x = page(rect.minX - input.imageFrame.minX), y = page(rect.minY - input.imageFrame.minY)
        return Box(x, y, page(rect.maxX - input.imageFrame.minX) - x, page(rect.maxY - input.imageFrame.minY) - y)
    }

    func releaseResources() {
        endDrag(cancelled: true)
        detachFromWindow()
        textOverlay?.caret.removeFromSuperview()
        textOverlay?.removeFromSuperview()
        textOverlay = nil
        editor?.onEditingTextChanged = nil
        editor?.onViewportChange = nil
        input = nil
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow !== window {
            endDrag(cancelled: true)
            detachFromWindow()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        attachToWindow()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
            owner: self
        ))
    }

    // MARK: - Pointer

    private func location(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    private func pointer(at point: CGPoint, _ event: NSEvent) -> PointerInfo {
        let flat = Vec(input?.unproject(point) ?? point)
        let flags = event.modifierFlags
        var info = PointerInfo(screenPoint: flat, pagePoint: editor?.screenToPage(flat) ?? flat)
        info.shift = flags.contains(.shift)
        info.alt = flags.contains(.option)
        info.command = flags.contains(.command)
        info.control = flags.contains(.control)
        info.space = isSpaceDown
        switch event.type {
        case .leftMouseDown, .leftMouseDragged, .leftMouseUp:
            info.clickCount = event.clickCount
            if event.subtype == .tabletPoint {
                info.isPen = true
                info.pressure = Double(event.pressure)
            }
        default:
            info.clickCount = lastPointer.clickCount
            info.isPen = lastPointer.isPen
            info.pressure = lastPointer.pressure
        }
        return info
    }

    override func mouseDown(with event: NSEvent) {
        guard let input else { return }
        endDrag(cancelled: true)
        let point = location(event)
        input.onPress()
        // Before the engine hears of it: the press may open a text, which takes the keys itself.
        window?.makeFirstResponder(self)
        pressLocation = point
        viewLocation = point
        if isSpaceDown {
            drag = .pan(last: point)
        } else if let crop = input.crop {
            drag = .crop
            crop.begin(point)
        } else if input.activeRect?.contains(point) != false {
            drag = .engine
            lastPointer = pointer(at: point, event)
            input.editor.pointerDown(lastPointer)
            // The system merges moves it thinks are too many, which rounds off quick strokes.
            if case .drawing = input.editor.interaction { NSEvent.isMouseCoalescingEnabled = false }
            startScrolling()
        }
        updateIdleHover()
        refreshCursor()
    }

    override func mouseDragged(with event: NSEvent) { move(to: location(event), event) }

    private func move(to point: CGPoint, _ event: NSEvent) {
        guard let input, let drag else { return }
        viewLocation = point
        switch drag {
        case .engine:
            lastPointer = pointer(at: point, event)
            input.editor.pointerMove(lastPointer)
        case .crop:
            input.crop?.move(point)
        case let .pan(last):
            input.onPan(point.x - last.x, point.y - last.y)
            self.drag = .pan(last: point)
        }
        refreshCursor()
    }

    override func mouseUp(with event: NSEvent) {
        guard drag != nil else { return }
        move(to: location(event), event)
        endDrag(cancelled: false)
        hover(event)
    }

    private func endDrag(cancelled: Bool) {
        stopScrolling()
        NSEvent.isMouseCoalescingEnabled = true
        guard let input, let drag else { return }
        self.drag = nil
        switch drag {
        case .engine:
            if cancelled { input.editor.cancelInteraction() } else { input.editor.pointerUp(lastPointer) }
            input.onRelease()
        case .crop: input.crop?.end()
        case .pan: break
        }
        updateIdleHover()
        refreshCursor()
    }

    // The middle button moves the canvas whatever tool is in hand.
    override func otherMouseDown(with event: NSEvent) {
        guard event.buttonNumber == 2, drag == nil else { return super.otherMouseDown(with: event) }
        drag = .pan(last: location(event))
        refreshCursor()
    }

    override func otherMouseDragged(with event: NSEvent) {
        if case .pan = drag { move(to: location(event), event) }
    }

    override func otherMouseUp(with event: NSEvent) {
        if case .pan = drag { endDrag(cancelled: false) }
    }

    // MARK: - Hover

    override func mouseMoved(with event: NSEvent) { hover(event) }
    override func mouseEntered(with event: NSEvent) { hover(event) }

    override func mouseExited(with event: NSEvent) {
        guard drag == nil else { return }
        editor?.pointerHovered(nil)
        updateIdleHover()
        NSCursor.arrow.set()
    }

    override func cursorUpdate(with event: NSEvent) { refreshCursor() }

    private func hover(_ event: NSEvent) {
        guard drag == nil, let input else { return }
        viewLocation = location(event)
        updateIdleHover()
        let isOver = isPointerOver(viewLocation) && input.crop == nil && !isSpaceDown
            && input.activeRect?.contains(viewLocation) != false
        lastPointer = pointer(at: viewLocation, event)
        editor?.pointerHovered(isOver ? lastPointer : nil)
        refreshCursor()
    }

    private func updateIdleHover() {
        let isOver = drag == nil && window.map {
            bounds.contains(convert($0.mouseLocationOutsideOfEventStream, from: nil))
        } == true && input?.activeRect?.contains(viewLocation) != false
        guard isOver != isIdleHover else { return }
        isIdleHover = isOver
        // Not in the middle of an update of the view that asked.
        DispatchQueue.main.async { [weak self] in
            guard let self, let input else { return }
            input.onIdleHover(isIdleHover)
        }
    }

    /// Moves are reported even under the glass that floats over the canvas.
    private func isPointerOver(_ point: CGPoint) -> Bool {
        guard bounds.contains(point), let root = window?.contentView else { return false }
        let hit = root.hitTest(root.superview?.convert(convert(point, to: nil), from: nil) ?? .zero)
        return hit === self
    }

    private func refreshCursor() {
        guard let input, let window, window.isKeyWindow else { return }
        if drag == nil {
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            guard isPointerOver(point) else { return }
            viewLocation = point
            let flat = Vec(input.unproject(point))
            lastPointer.screenPoint = flat
            lastPointer.pagePoint = input.editor.screenToPage(flat)
        }
        cursor(input).set()
    }

    private func cursor(_ input: AnnoCanvasInput) -> NSCursor {
        if case .pan = drag { return .closedHand }
        if isSpaceDown, drag == nil { return .openHand }
        if let crop = input.crop { return crop.cursor(viewLocation) }
        guard drag != nil || input.activeRect?.contains(viewLocation) != false else { return .arrow }
        let cursor = input.editor.cursor(at: lastPointer)
        // A drawing tool has nothing to draw on outside the picture.
        if drag == nil, input.editor.tool != .select, input.editor.pageLimits?.contains(lastPointer.pagePoint) == false {
            return .arrow
        }
        return NSCursor.annotation(cursor)
    }

    // MARK: - Keys

    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        resend(event)
    }

    override func keyDown(with event: NSEvent) {
        guard event.keyCode == 49, event.modifierFlags.intersection([.command, .option, .control]).isEmpty else {
            return super.keyDown(with: event)
        }
        guard !event.isARepeat else { return }
        setSpace(true, event)
    }

    override func keyUp(with event: NSEvent) {
        guard event.keyCode == 49 else { return super.keyUp(with: event) }
        setSpace(false, event)
    }

    private func setSpace(_ isDown: Bool, _ event: NSEvent) {
        isSpaceDown = isDown
        resend(event)
        refreshCursor()
    }

    override func resignFirstResponder() -> Bool {
        isSpaceDown = false
        return super.resignFirstResponder()
    }

    /// ⇧, ⌥, ⌘ and space change what a drag does without the pointer moving.
    private func resend(_ event: NSEvent) {
        guard drag != nil else { return }
        move(to: viewLocation, event)
    }

    // MARK: - Text

    private func showText(_ id: AnnoShapeID?) {
        guard let editor, textOverlay?.editedShapeId != id else { return }
        let hadFocus = textOverlay != nil && window?.firstResponder === textOverlay
        if let textOverlay {
            // Out of the way first: taking the focus off it ends its editing.
            self.textOverlay = nil
            if hadFocus { window?.makeFirstResponder(self) }
            textOverlay.delegate = nil
            textOverlay.caret.removeFromSuperview()
            textOverlay.removeFromSuperview()
        }
        guard let id else { return }
        let overlay = AnnoTextEditorOverlay(editor: editor, shapeId: id)
        textOverlay = overlay
        addSubview(overlay)
        overlay.load(editor.textSelection)
        window?.makeFirstResponder(overlay)
    }

    // MARK: - Commands

    private func perform(_ action: (AnnoEditor) -> Void) {
        guard let editor, input?.crop == nil else { return }
        action(editor)
        input?.onRelease()
    }

    override func selectAll(_ sender: Any?) { perform { $0.selectAll() } }
    @objc func copy(_ sender: Any?) { perform { $0.copySelected() } }
    @objc func cut(_ sender: Any?) { perform { $0.cutSelected() } }
    @objc func paste(_ sender: Any?) {
        perform { editor in
            guard editor.interaction.isIdle else { return }
            if AnnoEditor.canPaste() { editor.paste() }
            else { input?.onPasteImage?() }
        }
    }
    @objc func delete(_ sender: Any?) { perform { $0.deleteSelected() } }
    @objc private func duplicateShapes(_ sender: Any?) { perform { $0.duplicateSelected() } }
    @objc private func editText(_ sender: Any?) { perform { _ = $0.editSelectedText() } }
    @objc private func bringToFront(_ sender: Any?) { perform { $0.reorderSelected(.front) } }
    @objc private func bringForward(_ sender: Any?) { perform { $0.reorderSelected(.forward) } }
    @objc private func sendBackward(_ sender: Any?) { perform { $0.reorderSelected(.backward) } }
    @objc private func sendToBack(_ sender: Any?) { perform { $0.reorderSelected(.back) } }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let editor, input?.crop == nil else { return false }
        switch item.action {
        case #selector(selectAll(_:)): return !editor.shapes.isEmpty
        case #selector(paste(_:)):
            return editor.interaction.isIdle && (AnnoEditor.canPaste()
                || (input?.onPasteImage != nil && NSPasteboard.general.canReadObject(forClasses: [NSImage.self], options: nil)))
        default: return !editor.selectedIds.isEmpty
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let input, input.crop == nil, drag == nil else { return nil }
        let editor = input.editor, point = location(event)
        guard input.activeRect?.contains(point) != false else { return nil }
        window?.makeFirstResponder(self)
        editor.stopEditingText()
        if editor.tool != .select { editor.tool = .select }
        let page = pointer(at: point, event).pagePoint
        // The menu is about what is under it.
        if let hit = editor.hitShape(at: page) {
            if !editor.selectedIds.contains(hit.id) { editor.selectedIds = [hit.id] }
        } else if !editor.isInsideSelection(page) {
            editor.selectedIds.removeAll()
        }
        editor.pointerHovered(nil)
        editor.notifyChanged()
        input.onRelease()
        return makeMenu(editor)
    }

    private func makeMenu(_ editor: AnnoEditor) -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, _ key: String = "", _ flags: NSEvent.ModifierFlags = .command) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = flags
            item.target = self
            menu.addItem(item)
        }
        guard !editor.selectedIds.isEmpty else {
            add("Paste", #selector(paste(_:)), "v")
            add("Select All", #selector(selectAll(_:)), "a")
            return menu
        }
        if editor.selectedIds.count == 1, let shape = editor.selectedShapes.first, shape.isTypable {
            add(shape.isText ? "Edit Text" : "Edit Number", #selector(editText(_:)), "\r", [])
            menu.addItem(.separator())
        }
        add("Cut", #selector(cut(_:)), "x")
        add("Copy", #selector(copy(_:)), "c")
        add("Paste", #selector(paste(_:)), "v")
        add("Duplicate", #selector(duplicateShapes(_:)), "d")
        menu.addItem(.separator())
        add("Bring to Front", #selector(bringToFront(_:)), "]", [.command, .option])
        add("Bring Forward", #selector(bringForward(_:)), "]")
        add("Send Backward", #selector(sendBackward(_:)), "[")
        add("Send to Back", #selector(sendToBack(_:)), "[", [.command, .option])
        menu.addItem(.separator())
        add("Delete", #selector(delete(_:)), "\u{8}", [])
        return menu
    }

    // MARK: - Scrolling along with a drag

    private static let scrollZone: CGFloat = 28
    private static let scrollSpeed: CGFloat = 900

    private func startScrolling() {
        stopScrolling()
        let step = 1.0 / 60
        let timer = Timer(timeInterval: step, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.scroll(step) }
        }
        RunLoop.main.add(timer, forMode: .common)
        scrollTimer = timer
    }

    private func stopScrolling() {
        scrollTimer?.invalidate()
        scrollTimer = nil
    }

    private func scroll(_ elapsed: Double) {
        guard let input, case .engine = drag, input.editor.interaction.scrollsAtEdges else { return }
        let frame = input.canvasFrame
        // An edge the drag began by only scrolls once the pointer goes further into it.
        func push(_ depth: CGFloat, from start: CGFloat, hasMore: Bool) -> CGFloat {
            let gained = depth - max(start, 0)
            guard hasMore, depth > 0, gained > 0 else { return 0 }
            let reach = min(gained / Self.scrollZone, 1.5)
            return Self.scrollSpeed * reach * reach * elapsed
        }
        let zone = Self.scrollZone, now = viewLocation, start = pressLocation
        let dx = push(zone - now.x, from: zone - start.x, hasMore: frame.minX < -0.5)
            - push(now.x - bounds.maxX + zone, from: start.x - bounds.maxX + zone, hasMore: frame.maxX > bounds.maxX + 0.5)
        let dy = push(zone - now.y, from: zone - start.y, hasMore: frame.minY < -0.5)
            - push(now.y - bounds.maxY + zone, from: start.y - bounds.maxY + zone, hasMore: frame.maxY > bounds.maxY + 0.5)
        guard dx != 0 || dy != 0 else { return }
        input.onPan(dx, dy)
        // The pointer is over another part of the page now, once the canvas has moved.
        DispatchQueue.main.async { [weak self] in
            guard let self, let input = self.input, case .engine = drag else { return }
            lastPointer.pagePoint = input.editor.screenToPage(lastPointer.screenPoint)
            input.editor.pointerMove(lastPointer)
        }
    }

    // MARK: - Trackpad

    /// Native magnification recognition owns the pinch lifecycle. The event monitor
    /// handles scrolling only; it never interprets magnification events or phases.
    private lazy var magnifier: NSMagnificationGestureRecognizer = {
        let recognizer = NSMagnificationGestureRecognizer(target: self, action: #selector(magnifyCanvas(_:)))
        recognizer.delegate = self
        return recognizer
    }()
    private var scrollMonitor: Any?
    private var suppressScrollMomentum = false

    private func attachToWindow() {
        guard let window, let root = window.contentView else { return }
        // A recognizer observes its view and descendants. Attached to the root it also has pinches
        // that start over what floats above the canvas; the delegate keeps it to this view.
        root.addGestureRecognizer(magnifier)
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            self?.handleScroll(event) ?? event
        }
        // Keys such as the space bar reach the canvas before it is first clicked.
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, window.firstResponder === window else { return }
            window.makeFirstResponder(self)
        }
    }

    private func detachFromWindow() {
        magnifier.view?.removeGestureRecognizer(magnifier)
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        scrollMonitor = nil
        input?.onEndPinch()
        suppressScrollMomentum = false
    }

    deinit {
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
    }

    /// The canvas moves unless a field elsewhere in the window is being typed in.
    private var canMoveCanvas: Bool {
        guard let window, window.isKeyWindow else { return false }
        return !(window.firstResponder is NSTextView) || window.firstResponder === textOverlay
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: NSGestureRecognizer) -> Bool {
        guard let window, canMoveCanvas else { return false }
        return bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    @objc private func magnifyCanvas(_ recognizer: NSMagnificationGestureRecognizer) {
        guard let input else { return }
        let factor = AnnotationCanvasViewport.pinchFactor(for: recognizer.magnification)
        switch recognizer.state {
        case .began:
            guard let window else { return }
            suppressScrollMomentum = true
            input.onBeginPinch(convert(window.mouseLocationOutsideOfEventStream, from: nil))
            input.onPinch(factor)
        case .changed:
            input.onPinch(factor)
        case .ended:
            input.onPinch(factor)
            input.onEndPinch()
        case .cancelled, .failed:
            input.onEndPinch()
        default:
            break
        }
    }

    private func handleScroll(_ event: NSEvent) -> NSEvent? {
        guard let input, event.window == window, canMoveCanvas else { return event }
        let anchor = location(event)
        guard bounds.contains(anchor) else { return event }
        guard magnifier.state != .began, magnifier.state != .changed else { return nil }
        if suppressScrollMomentum {
            if !event.momentumPhase.isEmpty { return nil }
            if event.phase.contains(.began) || !event.hasPreciseScrollingDeltas {
                suppressScrollMomentum = false
            } else {
                return nil
            }
        }
        if event.modifierFlags.intersection([.command, .option]).isEmpty {
            input.onPan(event.scrollingDeltaX, event.scrollingDeltaY)
        } else {
            input.onZoom(exp(event.scrollingDeltaY * 0.0025), anchor)
        }
        return nil
    }
}
