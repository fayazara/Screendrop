//
//  CaptureShelfPresenter.swift
//  Screendrop
//
//  The capture shelf's window: a borderless panel the height of the screen
//  and only as wide as a card, standing against the edge the shelf is docked
//  to. It is transparent everywhere except the cards, the header and the
//  handle, and the window server passes clicks on clear pixels to whatever
//  is beneath, so the panel never blocks the windows it floats over.
//

import AppKit
import CoreGraphics
import SwiftUI

@MainActor
final class CaptureShelfPresenter {
    static let shared = CaptureShelfPresenter()

    var onAnnotate: ((URL) -> Void)?
    var onEditVideo: ((URL) -> Void)?

    private var panel: NSPanel?
    /// The view a card's drag starts from: AppKit drags begin on a view, in
    /// its coordinates.
    private(set) weak var hostingView: NSView?
    private var targetDisplayID: CGDirectDisplayID?
    private var keyMonitor: Any?
    private var globalKeyMonitor: Any?
    private var screenObserver: NSObjectProtocol?
    private var pointerMonitor: Any?
    private var localPointerMonitor: Any?
    /// Waits for the pointer to settle on another screen before following.
    private var followTask: Task<Void, Never>?
    /// Slides the cards out, moves the panel and slides them back in.
    private var relocationTask: Task<Void, Never>?

    private init() {}

    /// Remembers the display a capture is happening on, so its card shows
    /// on that screen.
    func setTargetDisplay(_ displayID: CGDirectDisplayID?) {
        targetDisplayID = displayID ?? ActiveDisplayResolver.activeDisplayID()
        applyPlacement()
    }

    func show(displayID: CGDirectDisplayID?) {
        let panel = panel ?? makePanel()
        setTargetDisplay(displayID)
        panel.orderFrontRegardless()
        // Ordering front while a Space switch or a full-screen transition
        // is settling can be dropped; assert it once more after it lands.
        Task { @MainActor [weak panel] in
            try? await Task.sleep(for: .milliseconds(150))
            panel?.orderFrontRegardless()
        }
    }

    func closeIfEmpty() {
        guard CaptureShelf.shared.items.isEmpty, let panel else { return }
        QuickLookPreviewPresenter.dismiss()
        panel.orderOut(nil)
        panel.contentView = nil
        self.panel = nil
        followTask?.cancel()
        relocationTask?.cancel()
        followTask = nil
        relocationTask = nil
        CaptureShelf.shared.isAway = false
        removeMonitors()
    }

    /// Moves the panel to the docked edge of the target screen.
    func applyPlacement() {
        guard let panel, let screen = targetScreen() else { return }
        let visible = screen.visibleFrame.integral
        let width = CaptureShelfMetrics.panelWidth
        let x = ScreendropPreferences.previewPosition == .left ? visible.minX : visible.maxX - width
        let frame = CGRect(x: x, y: visible.minY, width: width, height: visible.height)
        if panel.frame != frame {
            panel.setFrame(frame, display: panel.isVisible)
        }

        let shelf = CaptureShelf.shared
        let capacity = CaptureShelfMetrics.capacity(forHeight: frame.height)
        if shelf.capacity != capacity { shelf.capacity = capacity }
        if shelf.edgeHeight != frame.height { shelf.edgeHeight = frame.height }
        // Settle the new height now. Left pending, it can join the slide that
        // follows and the handle would travel diagonally to its new place.
        hostingView?.layoutSubtreeIfNeeded()
    }

    // MARK: Following the pointer

    /// How long the pointer must stay on another screen before the shelf
    /// follows it, so a pass across a screen on the way elsewhere is ignored.
    private static let followDwell: Duration = .milliseconds(140)

    private func pointerMoved() {
        guard panel != nil, relocationTask == nil else { return }
        guard let displayID = pointerDisplayID(), displayID != targetDisplayID else {
            followTask?.cancel()
            followTask = nil
            return
        }
        guard followTask == nil else { return }
        followTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.followDwell)
            guard let self, !Task.isCancelled else { return }
            self.followTask = nil
            self.followPointerIfNeeded()
        }
    }

    private func pointerDisplayID() -> CGDirectDisplayID? {
        let location = NSEvent.mouseLocation
        return NSScreen.screens
            .first { NSMouseInRect(location, $0.frame, false) }
            .flatMap(ActiveDisplayResolver.displayID(for:))
    }

    private func followPointerIfNeeded() {
        let shelf = CaptureShelf.shared
        guard let panel, panel.isVisible, relocationTask == nil,
              !shelf.isDragging, !QuickLookPreviewPresenter.isShown,
              let displayID = pointerDisplayID(), displayID != targetDisplayID else { return }

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            targetDisplayID = displayID
            applyPlacement()
            return
        }

        // Tucked, only the handle travels, and it has no stagger to wait out.
        let steps = shelf.isTucked ? 0 : Double(CaptureShelf.screenStaggerSteps) * CaptureShelf.screenStagger
        relocationTask = Task { @MainActor [weak self] in
            // Out through the old screen's edge, top card first.
            shelf.hoveredID = nil
            shelf.noteMotion(for: .seconds(0.24 + steps + 0.34 + steps + 0.1))
            shelf.isAway = true
            try? await Task.sleep(for: .seconds(0.24 + steps + 0.02))

            // Out of sight: jump the panel to wherever the pointer is now.
            guard let self else { return }
            self.targetDisplayID = self.pointerDisplayID() ?? displayID
            self.applyPlacement()

            // In through the new screen's edge.
            shelf.isAway = false
            try? await Task.sleep(for: .seconds(0.34 + steps))
            self.relocationTask = nil
            // The pointer may have moved on while the cards were travelling.
            self.pointerMoved()
        }
    }

    private func targetScreen() -> NSScreen? {
        ActiveDisplayResolver.screen(for: targetDisplayID) ?? ActiveDisplayResolver.activeScreen()
    }

    private func makePanel() -> NSPanel {
        let panel = CaptureShelfPanel(
            contentRect: CGRect(x: 0, y: 0, width: CaptureShelfMetrics.panelWidth, height: 600),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.isReleasedWhenClosed = false
        panel.level = .screenSaver
        // The cards bring their own entrance; AppKit's window fade on top of
        // it reads as a second, different transition.
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        PreviewWindowCaptureExclusion.shared.register(window: panel)

        let hostingView = CaptureShelfHostingView(rootView: CaptureShelfView())
        panel.setHostedContent(hostingView)
        // Pinned to the panel's bottom at a height that never changes, and
        // clipped by the panel. SwiftUI measures from the top, so if this
        // view took the panel's height, moving to a taller or shorter screen
        // would move every card, and that move could get caught up in the
        // horizontal slide and turn it diagonal.
        hostingView.autoresizingMask = [.width, .maxYMargin]
        hostingView.frame = CGRect(
            x: 0, y: 0,
            width: CaptureShelfMetrics.panelWidth,
            height: CaptureShelfMetrics.canvasHeight
        )
        self.hostingView = hostingView

        self.panel = panel
        installMonitors()
        return panel
    }

    // MARK: Input

    /// Space previews the hovered card in Quick Look, and Escape closes Quick
    /// Look. The global monitor covers the usual case of another app being
    /// active while the pointer rests on a card.
    private func installMonitors() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            Self.handleKey(event) ? nil : event
        }
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
            _ = Self.handleKey(event)
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated { CaptureShelfPresenter.shared.applyPlacement() }
        }
        // Mouse-moved monitors need no Accessibility permission. The local
        // one covers the pointer over Screendrop's own windows.
        let pointerEvents: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged]
        pointerMonitor = NSEvent.addGlobalMonitorForEvents(matching: pointerEvents) { _ in
            MainActor.assumeIsolated { CaptureShelfPresenter.shared.pointerMoved() }
        }
        localPointerMonitor = NSEvent.addLocalMonitorForEvents(matching: pointerEvents) { event in
            CaptureShelfPresenter.shared.pointerMoved()
            return event
        }
    }

    private func removeMonitors() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let globalKeyMonitor { NSEvent.removeMonitor(globalKeyMonitor) }
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let pointerMonitor { NSEvent.removeMonitor(pointerMonitor) }
        if let localPointerMonitor { NSEvent.removeMonitor(localPointerMonitor) }
        pointerMonitor = nil
        localPointerMonitor = nil
        keyMonitor = nil
        globalKeyMonitor = nil
        screenObserver = nil
    }

    private static func handleKey(_ event: NSEvent) -> Bool {
        let shelf = CaptureShelf.shared
        switch event.keyCode {
        case 53 where QuickLookPreviewPresenter.isShown:
            QuickLookPreviewPresenter.dismiss()
            return true
        case 49:
            guard let item = shelf.hoveredItem else { return false }
            if QuickLookPreviewPresenter.isShown, QuickLookPreviewPresenter.currentURL == item.url {
                QuickLookPreviewPresenter.dismiss()
            } else {
                shelf.quickLook(id: item.id)
            }
            return true
        default:
            return false
        }
    }
}

enum CaptureShelfMetrics {
    static let cardSize = CGSize(width: 168, height: 118)
    static let cardRadius: CGFloat = 14
    static let cardSpacing: CGFloat = 12
    /// Gap between the cards and the screen edge.
    static let edgeInset: CGFloat = 20
    static let bottomInset: CGFloat = 24
    /// Room above the top card for the header that appears on hover.
    static let headerHeight: CGFloat = 26
    static let headerSpacing: CGFloat = 10
    /// The round action buttons in a card's corners, and their inset.
    static let cornerButtonSize: CGFloat = 26
    static let controlInset: CGFloat = 7
    /// Every middle button is this wide whatever its label, so a column of
    /// them lines up however the layout is customised.
    static let centerButtonWidth: CGFloat = 80
    static let centerButtonSpacing: CGFloat = 6
    /// Clear room on the inner side for the cards' shadows.
    static let shadowRoom: CGFloat = 28
    static var panelWidth: CGFloat { edgeInset + cardSize.width + shadowRoom }

    /// Height of the view the shelf is laid out in: taller than any screen,
    /// and the same on all of them, so cards never move vertically when the
    /// shelf changes screens. The panel shows only its bottom part.
    static let canvasHeight: CGFloat = 8192

    /// Cards that fit a panel of this height under the header.
    static func capacity(forHeight height: CGFloat) -> Int {
        let usable = height - bottomInset - headerHeight - headerSpacing - edgeInset
        let stride = cardSize.height + cardSpacing
        return max(1, Int((usable + cardSpacing) / stride))
    }
}

private final class CaptureShelfPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    // The cards' Liquid Glass buttons draw "subdued" (flat and grey) unless
    // their window has an active appearance, which AppKit only gives windows
    // of the active app. This panel is non-activating, so Screendrop is
    // usually not active while it shows. These private NSWindow hooks are
    // what AppKit and NSGlassEffectView ask; answering yes keeps the glass
    // live. Unknown to the SDK, so they're declared by selector, and harmless
    // if a later macOS stops calling them.
    @objc(_hasActiveAppearance) private func hasActiveAppearance() -> Bool { true }
    @objc(_hasActiveAppearanceIgnoringKeyFocus) private func hasActiveAppearanceIgnoringKeyFocus() -> Bool { true }
    @objc(_hasKeyAppearance) private func hasKeyAppearancePrivate() -> Bool { true }
}

/// Hosts the shelf at a size the presenter sets, and turns two-finger swipes into
/// tucking and untucking: toward the edge tucks the shelf away, away from it
/// brings the shelf back from its handle.
private final class CaptureShelfHostingView<Content: View>: NSHostingView<Content> {
    private var swipeDistance: CGFloat = 0
    private var didSwipe = false

    required init(rootView: Content) {
        super.init(rootView: rootView)
        // The presenter sets this view's size; letting SwiftUI size the window
        // while it animates feeds a layout loop.
        sizingOptions = []
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The panel is non-activating and usually not key. Without this the
    /// first click on it only makes it key, and SwiftUI never sees the
    /// press: the handle needed a second click, and when the panel could
    /// not become key it never opened at all.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func scrollWheel(with event: NSEvent) {
        guard event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty else { return }
        if event.phase == .began {
            swipeDistance = 0
            didSwipe = false
        }
        guard !didSwipe, abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) else { return }

        // Positive is toward the docked edge on either side.
        let towardEdge: CGFloat = ScreendropPreferences.previewPosition == .left ? -1 : 1
        swipeDistance += event.scrollingDeltaX * towardEdge
        let shelf = CaptureShelf.shared
        if swipeDistance > 36, !shelf.isTucked {
            didSwipe = true
            shelf.tuck(.user)
        } else if swipeDistance < -36, shelf.isTucked {
            didSwipe = true
            shelf.open()
        }
    }
}
