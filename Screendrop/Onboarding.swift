//
//  Onboarding.swift
//  Screendrop
//
//  The welcome window a new install opens on: a title page, permissions,
//  shortcuts and defaults, then the Library. The model persists the step, so the relaunch
//  macOS asks for after Screen Recording is granted lands on the same page.
//

import AppKit
import SwiftUI

enum OnboardingStep: Int, CaseIterable, Identifiable {
    case welcome
    case permissions
    case shortcuts
    case defaults
    case done

    var id: Self { self }
}

@MainActor
@Observable
final class OnboardingModel {
    private(set) var step: OnboardingStep
    /// +1 going forward, -1 going back; content slides with it.
    private(set) var direction: CGFloat = 1
    let permissions = SettingsPermissions()

    static let shortcutOrder: [CaptureHotkeyAction] = [.area, .window, .fullscreen, .textCapture, .screenRecording]
    static let routeOrder: [AfterCaptureAction] = [.showOverlay, .copy, .save, .annotate, .pin]

    private(set) var shortcuts = CaptureHotkeyPreferences.shortcuts()
    private(set) var tried: Set<CaptureHotkeyAction> = []
    private(set) var routes: [AfterCaptureAction: Bool] = [:]
    private(set) var launchAtLogin = LaunchAtLoginController.status.isEnabled
    private(set) var hideDockIcon = ScreendropPreferences.hideDockIcon
    private(set) var agentServer = ScreendropPreferences.agentServerEnabled
    private(set) var exportFolder = ScreendropPreferences.exportDirectory

    @ObservationIgnored var onFinish: () -> Void = {}
    @ObservationIgnored private var hotkeyObserver: NSObjectProtocol?

    init() {
        let stored = ScreendropPreferences.onboardingStep
        step = OnboardingStep(rawValue: stored) ?? .welcome
        for action in Self.routeOrder {
            routes[action] = AfterCaptureActions.isEnabled(action, for: .screenshot)
        }
        hotkeyObserver = NotificationCenter.default.addObserver(
            forName: .captureHotkeyDidFire, object: nil, queue: .main
        ) { [weak self] note in
            guard let raw = note.object as? String,
                  let action = CaptureHotkeyAction(rawValue: raw) else { return }
            MainActor.assumeIsolated { self?.hotkeyFired(action) }
        }
    }

    isolated deinit {
        if let hotkeyObserver { NotificationCenter.default.removeObserver(hotkeyObserver) }
    }

    // MARK: Steps

    func go(to next: OnboardingStep) {
        guard next != step else { return }
        direction = next.rawValue > step.rawValue ? 1 : -1
        step = next
        ScreendropPreferences.onboardingStep = next.rawValue
    }

    func advance() {
        guard let next = OnboardingStep(rawValue: step.rawValue + 1) else {
            finish()
            return
        }
        go(to: next)
    }

    func back() {
        guard let previous = OnboardingStep(rawValue: step.rawValue - 1) else { return }
        go(to: previous)
    }

    func finish() {
        ScreendropPreferences.onboardingCompleted = true
        ScreendropPreferences.onboardingStep = 0
        onFinish()
    }

    // MARK: Shortcuts

    func shortcut(for action: CaptureHotkeyAction) -> HotkeyShortcut {
        shortcuts[action] ?? action.defaultShortcut
    }

    func reloadShortcuts() {
        shortcuts = CaptureHotkeyPreferences.shortcuts()
    }

    private func hotkeyFired(_ action: CaptureHotkeyAction) {
        tried.insert(action)
    }

    // MARK: Defaults

    func isOn(_ action: AfterCaptureAction) -> Bool {
        routes[action] ?? action.defaultValue
    }

    func set(_ action: AfterCaptureAction, _ isOn: Bool) {
        routes[action] = isOn
        UserDefaults.standard.set(isOn, forKey: action.storageKey(for: .screenshot))
    }

    func setLaunchAtLogin(_ isOn: Bool) {
        try? LaunchAtLoginController.setEnabled(isOn)
        launchAtLogin = LaunchAtLoginController.status.isEnabled
    }

    func setHideDockIcon(_ isOn: Bool) {
        hideDockIcon = isOn
        UserDefaults.standard.set(isOn, forKey: ScreendropPreferences.hideDockIconKey)
        AppActivationPolicy.dockIconPreferenceDidChange()
    }

    func setAgentServer(_ isOn: Bool) {
        agentServer = isOn
        UserDefaults.standard.set(isOn, forKey: ScreendropPreferences.agentServerEnabledKey)
        AgentServer.shared.updateForPreference()
    }

    func chooseExportFolder() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Choose Save Location")
        panel.prompt = String(localized: "Choose")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = ScreendropPreferences.exportDirectory
        guard panel.runModal() == .OK, let url = panel.url else { return }
        UserDefaults.standard.set(url.path, forKey: ScreendropPreferences.exportDirectoryPathKey)
        exportFolder = ScreendropPreferences.exportDirectory
    }
}

extension CaptureHotkeyAction {
    var onboardingTitle: String {
        switch self {
        case .area: String(localized: "Capture area")
        case .window: String(localized: "Capture window")
        case .fullscreen: String(localized: "Capture screen")
        case .textCapture: String(localized: "Copy text from screen")
        case .screenRecording: String(localized: "Record screen")
        case .previousArea: String(localized: "Capture previous area")
        }
    }

    var onboardingSymbol: String {
        switch self {
        case .area: "rectangle.dashed"
        case .window: "macwindow"
        case .fullscreen: "display"
        case .textCapture: "text.viewfinder"
        case .screenRecording: "record.circle"
        case .previousArea: "arrow.counterclockwise.square"
        }
    }
}

extension AfterCaptureAction {
    var onboardingTitle: String {
        switch self {
        case .showOverlay: String(localized: "Show the capture card")
        case .copy: String(localized: "Copy to clipboard")
        case .save: String(localized: "Save to folder")
        case .annotate: String(localized: "Open the editor")
        case .pin: String(localized: "Pin to screen")
        default: title
        }
    }

    var onboardingSymbol: String {
        switch self {
        case .showOverlay: "rectangle.portrait.on.rectangle.portrait"
        case .copy: "doc.on.clipboard"
        case .save: "folder"
        case .annotate: "pencil.tip"
        case .pin: "pin"
        case .upload: "icloud.and.arrow.up"
        case .openVideoEditor: "film"
        }
    }
}

// MARK: - Window

@MainActor
final class OnboardingWindowController: NSWindowController, NSWindowDelegate {
    private static var shared: OnboardingWindowController?
    static let size = NSSize(width: 540, height: 664)

    private let model = OnboardingModel()
    private var isFinishing = false
    private var isTerminating = false

    /// Opens the welcome flow on a fresh install. Returns false when it isn't
    /// needed, and the caller opens the Library instead.
    static func showIfNeeded() -> Bool {
        guard !ScreendropPreferences.onboardingCompleted else { return false }
        // Someone already capturing before this flow existed doesn't need it.
        if ScreendropPreferences.onboardingStep == 0, !ScreenshotHistoryStore.shared.items.isEmpty {
            ScreendropPreferences.onboardingCompleted = true
            return false
        }
        show()
        return true
    }

    static func show() {
        if shared == nil {
            shared = OnboardingWindowController()
        }
        shared?.showWindow(nil)
    }

    private init() {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        super.init(window: window)

        window.title = String(localized: "Welcome to Screendrop")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.animationBehavior = .none
        window.backgroundColor = .windowBackgroundColor
        window.delegate = self

        model.onFinish = { [weak self] in self?.finish() }
        let hosting = NSHostingController(rootView: OnboardingView(model: model))
        // The window has a fixed size; letting the hosting controller size
        // it from animated content loops.
        hosting.sizingOptions = []
        window.contentViewController = hosting
        window.setContentSize(Self.size)
        window.center()

        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.isTerminating = true }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func showWindow(_ sender: Any?) {
        guard let window else { return }
        let isOpening = !window.isVisible
        if isOpening { AppActivationPolicy.enter() }

        let animate = isOpening && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        window.alphaValue = animate ? 0 : 1
        super.showWindow(sender)
        window.makeKeyAndOrderFront(nil)
        guard animate else { return }
        window.displayIfNeeded()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.22
            window.animator().alphaValue = 1
        }
    }

    /// The last step's button, or closing the window: either way the Library
    /// opens on what's there.
    private func finish() {
        isFinishing = true
        close()
    }

    func windowWillClose(_ notification: Notification) {
        // Closing the window early skips the rest; quitting (macOS's "Quit &
        // Reopen") keeps the step so the relaunch picks up there.
        if !isTerminating {
            if !isFinishing {
                ScreendropPreferences.onboardingCompleted = true
                ScreendropPreferences.onboardingStep = 0
            }
            // Before leaving the activation policy, so the Dock icon stays.
            CaptureLibraryModel.shared.show()
        }
        AppActivationPolicy.leave()
        Self.shared = nil
    }
}
