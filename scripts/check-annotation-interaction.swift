// The annotation editor's hands: presses, drags, double clicks, keys and typing, sent as real
// events through the view that takes them. Part of check-annotation-engine.sh.

import AppKit

/// Takes itself for the window in use, which it can't be out of sight.
final class KeyWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var canBecomeKey: Bool { true }
}

/// The canvas and its input over each other in a window, the way the editor stacks them.
@MainActor
final class Hands {
    static let page = CGSize(width: 800, height: 600)
    let editor = AnnoEditor()
    let canvas: AnnoCanvasNSView
    let input: AnnoCanvasInputView
    let window: NSWindow
    var zoom: CGFloat
    var flags: NSEvent.ModifierFlags = []

    init(zoom: CGFloat = 1) {
        self.zoom = zoom
        let size = CGSize(width: Self.page.width * zoom + 80, height: Self.page.height * zoom + 80)
        window = KeyWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let root = NSView(frame: CGRect(origin: .zero, size: size))
        canvas = AnnoCanvasNSView(frame: root.bounds)
        input = AnnoCanvasInputView(frame: root.bounds)
        root.addSubview(canvas)
        root.addSubview(input)
        window.contentView = root
        editor.tool = .select
        layout()
        editor.onChange = { [weak self] in self?.layout() }
    }

    var frame: CGRect { CGRect(x: 40, y: 40, width: Self.page.width * zoom, height: Self.page.height * zoom) }

    func layout() {
        canvas.configure(
            editor: editor, role: .everything, sourceImage: nil,
            imageFrame: frame, imageSize: Self.page, spotlightClip: nil
        )
        input.configure(AnnoCanvasInput(
            editor: editor, canvasFrame: frame, imageFrame: frame, imageSize: Self.page, boundaryFrame: frame
        ))
    }

    private func event(_ type: NSEvent.EventType, _ page: Vec, _ clicks: Int = 1) -> NSEvent {
        let point = input.convert(editor.pageToScreen(page).cgPoint, to: nil)
        return NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1
        )!
    }

    func down(_ page: Vec, clicks: Int = 1) { input.mouseDown(with: event(.leftMouseDown, page, clicks)) }
    func move(_ page: Vec) { input.mouseDragged(with: event(.leftMouseDragged, page)) }
    func up(_ page: Vec, clicks: Int = 1) { input.mouseUp(with: event(.leftMouseUp, page, clicks)) }

    func hold(_ flags: NSEvent.ModifierFlags, at page: Vec) {
        self.flags = flags
        input.flagsChanged(with: NSEvent.keyEvent(
            with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
            isARepeat: false, keyCode: 58
        )!)
    }

    func click(_ page: Vec) { down(page); up(page) }
    func doubleClick(_ page: Vec) {
        click(page)
        down(page, clicks: 2)
        up(page, clicks: 2)
    }

    /// In three moves, so that nothing works only because the pointer jumped straight there.
    func drag(_ from: Vec, _ to: Vec) {
        down(from)
        for t in [0.3, 0.8, 1.0] { move(Vec.lrp(from, to, t)) }
        up(to)
    }

    func type(_ text: String) {
        input.textOverlay!.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    @discardableResult
    func add(_ kind: AnnoShapeKind, _ x: Double, _ y: Double, rotation: Double = 0) -> AnnoShapeID {
        let shape = AnnoShape(x: x, y: y, rotation: rotation, kind: kind)
        editor.document.add(shape)
        layout()
        return shape.id
    }

    func reset(_ shapes: [AnnoShape] = [], bindings: [ArrowBinding] = []) {
        flags = []
        editor.tool = .select
        editor.replaceDocument(shapes: shapes, bindings: bindings)
    }

    func box(_ id: AnnoShapeID) -> Box { editor.document.pageBounds(id)! }

    func picture() -> NSBitmapImageRep {
        let root = window.contentView!
        let image = root.bitmapImageRepForCachingDisplay(in: root.bounds)!
        root.cacheDisplay(in: root.bounds, to: image)
        return image
    }

    func close() {
        input.releaseResources()
        canvas.releaseResources()
        window.close()
    }
}

@MainActor
extension AnnotationEngineCheck {
    static func same(_ a: Double, _ b: Double, _ within: Double = 0.01) -> Bool { abs(a - b) <= within }

    static func geo(_ w: Double, _ h: Double, filled: Bool = false) -> AnnoShapeKind {
        var props = GeoProps()
        props.w = w
        props.h = h
        props.fill = filled ? .solid : .none
        return .geo(props)
    }

    static func text(_ string: String, size: Double = 40, align: TextAlign = .start, width: Double? = nil) -> AnnoShapeKind {
        var props = TextProps()
        props.text = string
        props.fontSize = size
        props.align = align
        if let width { props.w = width; props.autoSize = false }
        return .text(props)
    }

    static func checkInteraction() {
        checkClicks()
        checkTyping()
        checkResizing()
        checkMoving()
        checkArrowHands()
        checkCommands()
        checkCaret()
        checkRandomHands()
    }

    // MARK: Clicks

    static func checkClicks() {
        let hands = Hands()
        let editor = hands.editor
        let box = hands.add(geo(200, 100), 100, 100)

        // A click that wobbles isn't a drag.
        hands.down(Vec(100, 150)); hands.move(Vec(102, 151)); hands.up(Vec(102, 151))
        require(editor.selectedIds == [box], "a click on a line should select it")
        hands.down(Vec(300, 200)); hands.move(Vec(301, 202)); hands.up(Vec(301, 202))
        require(hands.box(box) == Box(100, 100, 200, 100) && !editor.canUndo, "a wobbly click changed something")

        hands.click(Vec(200, 150))
        require(editor.selectedIds.isEmpty, "a click in the empty middle should let go")
        hands.click(Vec(100, 150))
        hands.drag(Vec(200, 150), Vec(240, 160))
        require(same(hands.box(box).x, 140) && same(hands.box(box).y, 110), "a selected shape drags by its middle")

        // Several, narrowed to one by a click, extended and reduced with Shift.
        let other = hands.add(geo(80, 80, filled: true), 500, 300)
        editor.selectedIds = [box, other]
        hands.click(Vec(540, 340))
        require(editor.selectedIds == [other], "a click on one of several should pick that one")
        hands.flags = .shift
        hands.click(Vec(140, 150))
        require(editor.selectedIds == [box, other], "Shift adds")
        hands.click(Vec(140, 150))
        require(editor.selectedIds == [other], "Shift takes away again")
        hands.flags = []

        // The brush selects as it goes.
        hands.click(Vec(700, 550))
        hands.down(Vec(20, 20)); hands.move(Vec(400, 400))
        require(editor.selectedIds == [box], "the brush should select while it is dragged")
        hands.move(Vec(600, 400))
        require(editor.selectedIds == [box, other], "the brush should follow the pointer")
        require(editor.escape() && editor.selectedIds.isEmpty, "Escape gives a brush up")
        hands.up(Vec(600, 400))

        // A plain click with a tool puts something useful down, in reach.
        hands.reset()
        editor.tool = .rectangle
        hands.click(Vec(795, 595))
        require(editor.shapes.count == 1 && hands.box(editor.shapes[0].id).maxX <= 800, "a clicked box should stay in the picture")
        require(editor.tool == .select && editor.selectedIds.count == 1, "a new box is ready to adjust")
        // A dot.
        hands.reset()
        editor.tool = .freehand
        hands.click(Vec(300, 300))
        require(editor.shapes.count == 1 && !editor.document.renderElements(editor.shapes[0].id).isEmpty, "a dot should draw")
        // A callout goes where it is clicked, or is dragged on, as one step.
        hands.reset()
        editor.tool = .numberedCircle
        hands.down(Vec(100, 100)); hands.move(Vec(200, 200)); hands.move(Vec(300, 300)); hands.up(Vec(300, 300))
        hands.click(Vec(500, 300))
        require(editor.shapes.compactMap(\.numberedProps?.value) == [1, 2] && editor.tool == .numberedCircle, "callouts count up")
        require(same(hands.box(editor.shapes[0].id).midX, 300, 1), "a callout can be dragged on")
        editor.undo(); editor.undo()
        require(editor.shapes.isEmpty && !editor.canUndo, "each callout is one step")
        hands.close()
        print("PASS: clicks, Shift, the brush and new shapes")
    }

    // MARK: Typing

    static func checkTyping() {
        let hands = Hands()
        let editor = hands.editor
        let id = hands.add(text("Hello"), 100, 100)
        let before = editor.document.snapshot()

        hands.doubleClick(Vec(140, 125))
        require(editor.editingTextId == id && hands.window.firstResponder === hands.input.textOverlay, "a double click should edit text")
        require(hands.input.textOverlay!.selectedRange() == NSRange(location: 0, length: 5), "with all of it selected")
        hands.type("Bye"); hands.type(" now")
        require(editor.document.shape(id)?.textProps?.text == "Bye now", "typing should reach the shape")
        hands.input.textOverlay!.cancelOperation(nil)
        require(editor.editingTextId == nil && hands.window.firstResponder === hands.input, "Escape closes the text")
        editor.undo()
        require(editor.document.snapshot() == before && !editor.canUndo, "typing should undo as one step")
        editor.redo()
        require(editor.document.shape(id)?.textProps?.text == "Bye now", "and redo")

        // Opened and closed again, nothing happened.
        let steps = editor.document.snapshot()
        editor.undo()
        hands.doubleClick(Vec(140, 125))
        hands.click(Vec(600, 500))
        require(editor.editingTextId == nil && editor.canRedo, "looking at a text must not cost redo")
        editor.redo()
        require(editor.document.snapshot() == steps, "redo after looking at a text")

        // Emptied, it goes, and undo brings it back.
        hands.doubleClick(Vec(140, 125))
        hands.type("")
        hands.input.textOverlay!.selectAll(nil)
        hands.input.textOverlay!.deleteBackward(nil)
        editor.stopEditingText()
        require(editor.shapes.isEmpty, "an emptied text should go")
        editor.undo()
        require(editor.document.snapshot() == steps, "an emptied text can be brought back")

        // On nothing: a new text, gone if nothing is typed.
        hands.reset()
        hands.doubleClick(Vec(400, 300))
        require(editor.shapes.count == 1 && editor.editingTextId != nil, "a double click on the picture starts a text")
        hands.click(Vec(100, 500))
        require(editor.shapes.isEmpty && !editor.canUndo && editor.editingTextId == nil, "an unused text leaves nothing")
        // The press that closed a text isn't half a double click.
        hands.doubleClick(Vec(400, 300)); hands.type("One")
        hands.click(Vec(100, 500)); hands.down(Vec(100, 500), clicks: 2); hands.up(Vec(100, 500), clicks: 2)
        require(editor.shapes.count == 1, "closing a text with a double click must not start another")

        // Text grows from where it is aligned.
        for align in TextAlign.allCases {
            hands.reset()
            let id = hands.add(text("mmm", align: align), 300, 200, rotation: 0.4)
            func anchor() -> Vec {
                let box = editor.document.geometry(id)!.bounds
                let x = align == .start ? box.minX : align == .middle ? box.midX : box.maxX
                return editor.document.shape(id)!.pageTransform.applyToPoint(Vec(x, 0))
            }
            let at = anchor()
            editor.startEditingText(id)
            hands.type("a much longer line")
            require(Vec.dist(at, anchor()) < 0.01, "\(align) text should grow from its anchor")
            editor.stopEditingText()
            editor.applyStyleToSelection { shape in
                guard case var .text(props) = shape.kind else { return }
                props.fontSize = 70
                shape.kind = .text(props)
            }
            require(Vec.dist(at, anchor()) < 0.01, "\(align) text should be sized from its anchor")
        }

        // Dragging the text tool sets a width.
        hands.reset()
        editor.tool = .text
        hands.drag(Vec(100, 100), Vec(300, 180))
        require(editor.editingTextId != nil, "a dragged text box should be typed into")
        hands.type("words that have to wrap somewhere in here")
        let wrapped = hands.box(editor.shapes[0].id)
        require(wrapped.w == 200 && wrapped.h > 100, "a dragged text box should wrap (\(wrapped))")
        editor.stopEditingText()
        require(editor.tool == .select, "text done, back to selecting")
        editor.undo()
        require(editor.shapes.isEmpty && !editor.canUndo, "a dragged text is one step")

        // A callout's number.
        hands.reset()
        let number = hands.add(.numbered(NumberedProps()), 200, 200)
        hands.doubleClick(Vec(232, 232))
        require(editor.editingTextId == number, "a double click edits a number")
        hands.type("x")
        require(editor.document.shape(number)?.numberedProps?.value == 1, "a number takes digits only")
        hands.type("42")
        require(editor.document.shape(number)?.numberedProps?.value == 42, "typing changes the number")
        hands.input.textOverlay!.selectAll(nil)
        hands.input.textOverlay!.deleteBackward(nil)
        require(editor.document.shape(number)?.numberedProps?.value == 42, "a callout always has a number")
        hands.input.textOverlay!.insertNewline(nil)
        require(editor.editingTextId == nil, "Return closes a number")
        hands.close()
        print("PASS: double clicks, typing, alignment and undoing it")
    }

    // MARK: Resizing

    static func checkResizing() {
        let hands = Hands()
        let editor = hands.editor
        let id = hands.add(geo(200, 100), 100, 100)
        func start(_ box: Box = Box(100, 100, 200, 100)) {
            hands.flags = []
            editor.document.update(id) { $0.x = box.x; $0.y = box.y; $0.setBoxSize(width: box.w, height: box.h) }
            editor.selectedIds = [id]
            hands.layout()
        }
        func expect(_ box: Box, _ what: String) {
            let now = hands.box(id)
            require(same(now.x, box.x) && same(now.y, box.y) && same(now.w, box.w) && same(now.h, box.h),
                    "\(what): \(now) instead of \(box)")
        }
        // ⌘ keeps guides out of it.
        start(); hands.flags = .command
        hands.drag(Vec(304, 150), Vec(354, 150)); expect(Box(100, 100, 250, 100), "an edge keeps its distance from the pointer")
        start(); hands.flags = .command
        hands.drag(Vec(305, 203), Vec(335, 243)); expect(Box(100, 100, 230, 140), "so does a corner")
        start(); hands.flags = .command
        hands.drag(Vec(300, 150), Vec(40, 150)); expect(Box(40, 100, 60, 100), "an edge pulled past the other")
        start(); hands.flags = .command
        hands.drag(Vec(100, 100), Vec(350, 260)); expect(Box(300, 200, 50, 60), "a corner pulled past the other")
        start(); hands.flags = [.command, .option]
        hands.drag(Vec(300, 200), Vec(320, 210)); expect(Box(80, 90, 240, 120), "⌥ resizes from the middle")
        start(); hands.flags = [.command, .shift]
        hands.drag(Vec(300, 200), Vec(500, 210)); expect(Box(100, 100, 400, 200), "Shift keeps the proportions")
        start(); hands.flags = .command
        hands.drag(Vec(300, 150), Vec(900, 150)); expect(Box(100, 100, 700, 100), "an edge stops at the picture's")
        // Back to where it began, nothing changed.
        start()
        hands.down(Vec(300, 200)); hands.move(Vec(370, 260)); hands.move(Vec(300, 200)); hands.up(Vec(300, 200))
        expect(Box(100, 100, 200, 100), "a drag that comes back")
        // Escape in the middle.
        hands.down(Vec(300, 200)); hands.move(Vec(370, 260))
        require(editor.escape(), "Escape gives up a drag")
        hands.move(Vec(390, 290)); hands.up(Vec(390, 290))
        expect(Box(100, 100, 200, 100), "a drag given up")

        // A turned box: the opposite corner holds still, flipped or not.
        for to in [Vec(40, 25), Vec(-420, -300)] {
            hands.reset()
            let id = hands.add(geo(200, 100), 300, 200, rotation: 0.6)
            editor.selectedIds = [id]
            func corners() -> [Vec] { editor.document.pageCorners(id)! }
            let held = corners()[0], grabbed = corners()[2]
            hands.flags = .command
            hands.drag(grabbed, Vec.add(grabbed, to))
            require(corners().contains { Vec.dist($0, held) < 0.01 }, "a turned box should turn about its fixed corner")
            require(corners().contains { Vec.dist($0, hands.editor.limited(PointerInfo(screenPoint: Vec(), pagePoint: Vec.add(grabbed, to))).pagePoint) < 0.01 },
                    "a turned box should follow the pointer")
        }

        // Text: corners scale it, holding the corner opposite; sides wrap it.
        hands.reset()
        let words = hands.add(text("some words to wrap"), 100, 100, rotation: 0.3)
        editor.selectedIds = [words]
        var corners = editor.document.pageCorners(words)!
        let bottomRight = corners[2]
        hands.drag(corners[0], Vec.add(corners[0], Vec(40, 10)))
        require(Vec.dist(editor.document.pageCorners(words)![2], bottomRight) < 0.01, "text should scale about its far corner")
        corners = editor.document.pageCorners(words)!
        let topLeft = corners[0], side = Vec.med(corners[1], corners[2])
        hands.drag(side, Vec.lrp(side, Vec.med(corners[0], corners[3]), 0.5))
        let props = editor.document.shape(words)!.textProps!
        require(!props.autoSize && editor.document.geometry(words)!.bounds.h > 80, "a side should wrap text")
        require(Vec.dist(editor.document.pageCorners(words)![0], topLeft) < 0.01, "wrapped text keeps its top corner")
        corners = editor.document.pageCorners(words)!
        hands.doubleClick(Vec.med(corners[1], corners[2]))
        require(editor.document.shape(words)!.textProps!.autoSize, "a double click on the side unwraps")

        // Several at once, mirrored.
        hands.reset()
        let a = hands.add(geo(100, 100, filled: true), 100, 100), b = hands.add(geo(50, 50, filled: true), 250, 150)
        editor.selectedIds = [a, b]
        hands.flags = .command
        hands.drag(Vec(100, 150), Vec(500, 150))
        require(hands.box(a) == Box(400, 100, 100, 100) || same(hands.box(a).x, 566.67 - 166.67, 1), "mirrored group (\(hands.box(a)))")
        require(same(hands.box(b).x, 300, 0.5) && same(hands.box(a).maxX, 500, 0.5), "a mirrored group swaps sides (\(hands.box(a)), \(hands.box(b)))")
        hands.close()
        print("PASS: resizing holds the far side still, flips, wraps text and gives up")
    }

    // MARK: Moving

    static func checkMoving() {
        let hands = Hands()
        let editor = hands.editor
        let a = hands.add(geo(100, 60, filled: true), 100, 100)
        hands.add(geo(100, 60, filled: true), 400, 300)

        hands.down(Vec(150, 130)); hands.move(Vec(453, 200))
        require(same(hands.box(a).x, 400) && !editor.snapGuides.isEmpty, "a shape should line up with another")
        hands.hold(.command, at: Vec(453, 200))
        require(same(hands.box(a).x, 403) && editor.snapGuides.isEmpty, "⌘ in the middle of a drag lets go of guides")
        hands.hold([], at: Vec(453, 200)); hands.up(Vec(453, 200))
        require(editor.snapGuides.isEmpty, "guides go with the drag")
        editor.undo()

        // ⌥ leaves a copy, for as long as it is held.
        hands.down(Vec(150, 130)); hands.move(Vec(300, 230)); hands.hold(.option, at: Vec(300, 230))
        require(editor.shapes.count == 3 && hands.box(a).x == 100, "⌥ should drag a copy")
        hands.hold([], at: Vec(300, 230))
        require(editor.shapes.count == 2 && hands.box(a).x != 100, "letting go of ⌥ moves the shape itself")
        hands.hold(.option, at: Vec(300, 230)); hands.up(Vec(300, 230)); hands.flags = []
        require(editor.shapes.count == 3 && hands.box(a).x == 100 && !editor.selectedIds.contains(a), "the copy is what ends up selected")
        editor.undo()
        require(editor.shapes.count == 2, "a copy undoes in one step")

        hands.click(Vec(150, 130))
        hands.flags = .shift
        hands.down(Vec(150, 130)); hands.move(Vec(250, 150)); hands.up(Vec(250, 150))
        require(hands.box(a).y == 100 && hands.box(a).x != 100, "Shift keeps to one direction")
        hands.flags = []
        editor.selectedIds = [a]
        hands.drag(Vec(hands.box(a).midX, 130), Vec(-300, -300))
        require(hands.box(a).point == Vec(0, 0), "a shape stops at the picture's edge")

        // Even gaps.
        hands.reset()
        for x in [50.0, 200] { hands.add(geo(100, 60, filled: true), x, 100) }
        let third = hands.add(geo(100, 60, filled: true), 600, 104)
        hands.drag(Vec(650, 134), Vec(403, 134))
        require(same(hands.box(third).x, 350) && editor.snapGuides.isEmpty, "equal gaps should hold (\(hands.box(third)))")
        hands.close()
        print("PASS: moving, guides, copies, limits")
    }

    // MARK: Arrows

    static func checkArrowHands() {
        let hands = Hands()
        let editor = hands.editor
        func picture() -> CGContext {
            let context = bitmap(800, 600)
            AnnoShapeDrawing.draw(editor.document, in: context, target: .init(transform: .identity, pageSize: Hands.page))
            return context
        }
        for bend in [0.0, 70, -160, 260] {
            hands.reset()
            let solid = hands.add(geo(120, 90, filled: true), 550, 300), hollow = hands.add(geo(100, 100), 100, 80)
            editor.tool = .arrow
            hands.drag(Vec(200, 120), Vec(605, 350))
            require(editor.document.bindings.map(\.toId).contains(solid), "an arrow attaches to a solid shape it is dropped on")
            require(editor.document.bindings.map(\.toId).contains(hollow), "and to the line of a hollow one")
            let arrow = editor.shapes.last!.id
            editor.document.update(arrow) { shape in
                guard case var .arrow(props) = shape.kind else { return }
                props.bend = bend
                shape.kind = .arrow(props)
            }
            let attached = picture()
            editor.detachArrows([arrow])
            require(editor.document.bindings.isEmpty, "a detached arrow is attached to nothing")
            let d = difference(attached, picture())
            // The dashes and heads are laid out again from the ends, so a hair of difference is fine.
            require(d.mean < 0.02, "letting go of shapes moved the arrow (bend \(bend), \(d))")
        }

        // Deleting what it pointed at leaves it where it was.
        hands.reset()
        let target = hands.add(geo(120, 90, filled: true), 550, 300)
        editor.tool = .arrow
        hands.drag(Vec(200, 120), Vec(605, 350))
        let arrow = editor.shapes.last!.id
        func tip() -> Vec { editor.arrowHandles(editor.document.shape(arrow)!)[1].page }
        let before = tip()
        editor.selectedIds = [target]
        editor.deleteSelected()
        require(Vec.dist(before, tip()) < 0.01, "an arrow must not jump when its target is deleted")

        // Moving an attached arrow moves it.
        editor.undo()
        editor.selectedIds = [arrow]
        let middle = editor.arrowHandles(editor.document.shape(arrow)!)[2].page
        let body = Vec.lrp(before, middle, 0.5)
        hands.flags = .command
        hands.drag(body, Vec.add(body, Vec(30, 60)))
        require(Vec.dist(Vec.add(before, Vec(30, 60)), tip()) < 1.5, "an attached arrow should follow the drag (\(before) \(tip()))")
        editor.undo()

        // The tip is grabbed where it shows.
        hands.click(body)
        hands.flags = .command
        hands.drag(Vec.add(tip(), Vec(2, 1)), Vec(402, 501))
        require(Vec.dist(tip(), Vec(400, 500)) < 0.01, "a tip should stay as far from the pointer as it was grabbed")
        hands.flags = []
        let straight = editor.arrowHandles(editor.document.shape(arrow)!)[2].page
        hands.drag(straight, Vec.add(straight, Vec(60, -30)))
        require(abs(editor.document.shape(arrow)!.arrowProps!.bend) > 20, "the middle bends it")
        hands.doubleClick(editor.arrowHandles(editor.document.shape(arrow)!)[2].page)
        require(editor.document.shape(arrow)!.arrowProps!.bend == 0, "a double click straightens it")
        hands.doubleClick(tip())
        require(editor.document.shape(arrow)!.arrowProps!.arrowheadEnd == Arrowhead.none, "a double click takes a head off")

        // Inside a hollow shape it points at the picture.
        hands.reset()
        hands.add(geo(400, 300), 200, 150)
        editor.tool = .arrow
        hands.drag(Vec(20, 20), Vec(400, 300))
        require(editor.document.bindings.isEmpty, "an arrow into a hollow box points at what is in it")
        hands.close()
        print("PASS: arrows attach, let go without moving, bend and straighten")
    }

    // MARK: Commands

    static func checkCommands() {
        let hands = Hands()
        let editor = hands.editor
        let board = NSPasteboard(name: .init("screendrop-check-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let a = hands.add(geo(100, 60, filled: true), 100, 100), b = hands.add(geo(100, 60, filled: true), 140, 120)
        let blur = hands.add(.redaction(RedactionProps()), 0, 0)
        let one = hands.add(.numbered(NumberedProps()), 300, 300)

        editor.selectedIds = [a]
        editor.reorderSelected(.forward)
        require(editor.shapes.map(\.id) == [b, a, blur, one] || editor.shapes.map(\.id).firstIndex(of: a)! > editor.shapes.map(\.id).firstIndex(of: b)!, "forward steps over the next")
        editor.reorderSelected(.front)
        require(editor.shapes.last?.id == a, "to the front")
        editor.undo(); editor.undo()
        require(editor.shapes.map(\.id) == [a, b, blur, one] && !editor.canUndo, "order undoes")

        for _ in 0..<20 { editor.nudgeSelected(dx: 1, dy: 0) }
        require(hands.box(a).x == 120, "arrow keys move by a pixel")
        editor.undo()
        require(hands.box(a).x == 100 && !editor.canUndo, "a held arrow key is one step")

        editor.selectedIds = [one, b]
        editor.duplicateSelected()
        require(editor.shapes.count == 6 && editor.shapes.compactMap(\.numberedProps?.value).sorted() == [1, 2], "a copied callout takes the next number")
        editor.copySelected(to: board)
        editor.paste(from: board); editor.paste(from: board)
        require(editor.shapes.count == 10, "paste adds copies")
        let spots = Set(editor.shapes.filter { $0.isFilled && $0.numberedProps == nil && !$0.isRedaction }.map { "\($0.x),\($0.y)" })
        require(spots.count == 5, "pastes must not land on each other (\(spots))")
        editor.undo(); editor.undo(); editor.undo()
        require(editor.shapes.count == 4, "copies undo one by one")

        editor.selectAll()
        require(editor.selectedIds.count == 4, "select all")
        require(editor.escape() && editor.selectedIds.isEmpty && !editor.escape(), "Escape clears the selection, then has nothing left")
        hands.close()
        print("PASS: order, nudging, copies and Escape")
    }

    // MARK: Caret

    /// The text view lays its glyphs out where the canvas draws them, at any zoom and angle.
    /// Emoji are what the engine keeps the place of, so they stand in for the rest.
    static func checkCaret() {
        var worst = 0.0, compared = 0
        for zoom in [0.23, 0.5, 1, 1.37, 3.1] as [CGFloat] {
            let hands = Hands(zoom: zoom)
            for (align, width, rotation, size) in [
                (TextAlign.start, nil, 0.0, 48.0), (.middle, nil, 0.7, 31.3), (.end, 260, 0, 27), (.middle, 300, -1.2, 64),
            ] as [(TextAlign, Double?, Double, Double)] {
                hands.reset()
                let id = hands.add(text("Wavy AV 😀 text\nTo wrap 🎉 around the side 😀 and on", size: size, align: align, width: width), 300, 200, rotation: rotation)
                hands.editor.startEditingText(id)
                let view = hands.input.textOverlay!, layout = view.layoutManager!
                layout.ensureLayout(for: view.textContainer!)
                let shape = hands.editor.document.shape(id)!
                let drawn = TextMeasure.glyphs(shape.textProps!).pictures
                require(drawn.count == 3, "emoji should be drawn (\(drawn.count))")
                var next = 0
                for glyph in 0..<layout.numberOfGlyphs where next < drawn.count && layout.cgGlyph(at: glyph) == drawn[next].glyph {
                    let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil), at = layout.location(forGlyphAt: glyph)
                    let origin = view.textContainerOrigin
                    let shown = view.convert(CGPoint(x: origin.x + line.minX + at.x, y: origin.y + line.minY + at.y), to: hands.input)
                    let wanted = hands.editor.pageToScreen(shape.pageTransform.applyToPoint(Vec(drawn[next].origin)))
                    worst = max(worst, Vec.dist(Vec(shown), wanted))
                    next += 1
                }
                require(next == drawn.count, "the text view should have the same glyphs")
                // Between any two characters, the caret is where the system would put its own.
                for index in 0...(view.string as NSString).length {
                    view.setSelectedRange(NSRange(location: index, length: 0))
                    view.updateInsertionPointStateAndRestartTimer(true)
                    guard let system = view.subviews.first(where: { "\(Swift.type(of: $0))".contains("InsertionIndicator") }) else { continue }
                    let own = view.caretRect!
                    require(abs(own.minX - system.frame.minX) < 0.01 && abs(own.minY - system.frame.minY) < 0.01,
                            "the caret at \(index) is off the system's (\(own), \(system.frame))")
                    compared += 1
                    require(!view.caret.isHidden && view.caret.bounds.width == AnnoCaretView.width, "the caret should keep its width")
                }
                hands.editor.stopEditingText()
            }
            hands.close()
        }
        require(compared > 500, "no system caret to compare with")
        require(worst < 0.1, "the caret is \(worst) points off the text")
        print("PASS: the caret sits in the drawn text at any zoom (within \(worst) points)")
    }

    // MARK: At random

    /// Whatever is done, undo takes back exactly it, Escape leaves nothing of it, and nothing ends
    /// up outside the picture or nowhere at all.
    static func checkRandomHands() {
        var random = Seeded(state: 5)
        let hands = Hands()
        let editor = hands.editor
        let tools: [AnnotationTool] = [.rectangle, .ellipse, .filledRectangle, .arrow, .line, .freehand, .numberedCircle, .highlight, .blur, .text]
        func point() -> Vec { Vec(.random(in: -30...830, using: &random), .random(in: -30...630, using: &random)) }
        var drags = 0
        for round in 0..<700 {
            if editor.shapes.count > 14 { hands.reset() }
            hands.flags = [[], [], .shift, .option, .command].randomElement(using: &random)!
            var from = point()
            if editor.shapes.count < 5 || round % 4 == 0 {
                editor.tool = tools.randomElement(using: &random)!
            } else {
                editor.tool = .select
                editor.selectedIds = Set((0...Int.random(in: 0...2, using: &random)).map { _ in editor.shapes.randomElement(using: &random)!.id })
                let bounds = editor.selectionBounds!
                // On a handle, at a corner to turn it, or on the shape.
                let spot = Vec([0, 0.5, 1].randomElement(using: &random)!, [0, 0.5, 1].randomElement(using: &random)!)
                from = Vec.add(bounds.pagePoint(spot), Vec(.random(in: -16...16, using: &random), .random(in: -16...16, using: &random)))
            }
            let before = editor.document.snapshot(), redoable = editor.canRedo
            hands.down(from)
            for _ in 0..<3 { hands.move(point()) }
            if Bool.random(using: &random) { hands.hold([.option, .shift, []].randomElement(using: &random)!, at: from) }
            if round % 3 == 0 {
                _ = editor.escape()
                require(editor.interaction.isIdle, "Escape should end the drag")
                require(editor.document.snapshot() == before && editor.canRedo == redoable, "Escape left something behind (round \(round))")
                hands.up(from)
                require(editor.document.snapshot() == before, "the release after Escape did something (round \(round))")
                continue
            }
            hands.up(point())
            editor.stopEditingText()
            drags += 1
            for shape in editor.shapes {
                let box = editor.document.pageBounds(shape.id)!
                require([box.x, box.y, box.w, box.h, shape.rotation].allSatisfy(\.isFinite), "\(shape.kind) is nowhere (round \(round))")
            }
            let after = editor.document.snapshot()
            if after != before {
                editor.undo()
                require(editor.document.snapshot() == before, "undo should take back the whole drag (round \(round))")
                editor.redo()
                require(editor.document.snapshot() == after, "redo should bring it back (round \(round))")
            }
        }
        hands.close()
        print("PASS: \(drags) random drags undo, redo and give up cleanly")
    }

    // MARK: Pictures

    /// `SCREENDROP_CHECK_PICTURES=<folder>` writes what the editor looks like in use, to look at.
    static func writePictures() {
        guard let folder = ProcessInfo.processInfo.environment["SCREENDROP_CHECK_PICTURES"] else { return }
        func save(_ hands: Hands, _ name: String) {
            let png = hands.picture().representation(using: .png, properties: [:])!
            try! png.write(to: URL(filePath: folder).appending(path: name + ".png"))
        }
        for zoom in [0.5, 1, 2] as [CGFloat] {
            let hands = Hands(zoom: zoom)
            hands.window.backgroundColor = .white
            hands.window.contentView!.wantsLayer = true
            hands.window.contentView!.layer!.backgroundColor = .white
            let id = hands.add(text("Typing 😀 here\nand on a second line", size: 44), 60, 60)
            hands.add(.numbered(NumberedProps()), 60, 260)
            hands.add(geo(200, 120), 300, 300)
            hands.add(geo(200, 120, filled: true), 300, 460)
            hands.editor.selectedIds = [id]
            hands.layout(); save(hands, "selected-\(zoom)")
            hands.editor.startEditingText(id)
            hands.input.textOverlay!.setSelectedRange(NSRange(location: 7, length: 12))
            hands.layout(); save(hands, "typing-\(zoom)")
            hands.input.textOverlay!.setSelectedRange(NSRange(location: 3, length: 0))
            hands.layout(); save(hands, "caret-\(zoom)")
            hands.editor.stopEditingText()
            hands.down(Vec(400, 520)); hands.move(Vec(600, 422)); hands.move(Vec(612, 362))
            save(hands, "guides-\(zoom)")
            hands.up(Vec(612, 362))
            hands.close()
        }
    }
}
