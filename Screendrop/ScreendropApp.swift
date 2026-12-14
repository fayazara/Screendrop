//
//  ScreendropApp.swift
//  Screendrop
//
//  Created by Fayaz Ahmed Aralikatti on 26/04/26.
//

import SwiftUI
import UniformTypeIdentifiers
import UserNotifications
import Carbon

/// `Screendrop --mcp` is the agent relay and must never start the UI, so
/// the choice is made before SwiftUI gets the process.
@main
enum ScreendropMain {
    static func main() {
        if AgentRelay.isRequested {
            AgentRelay.run()
        }
        // Before anything writes a preference this launch.
        ScreendropPreferences.settleOnboardingForExistingInstall()
        ScreendropApp.main()
    }
}

struct ScreendropApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @Environment(\.openWindow) var openWindow
    @AppStorage(ScreendropPreferences.showMenuBarIconKey) private var showMenuBarIcon = true

    var body: some Scene {
        let _ = configurePreviewPresentation()

        MenuBarExtra("Screendrop", image: "MenuBarIcon", isInserted: $showMenuBarIcon) {
            MenuBarView()
        }

        Window("Screendrop Library", id: "CAPTURE_LIBRARY") {
            CaptureLibraryWindow()
        }
        .defaultSize(width: 1180, height: 760)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        // SwiftUI opens a window scene for every incoming URL or file unless
        // each one opts out. AppDelegate handles both, so without this every
        // `screendrop://` command (Raycast) also opened the Library.
        .handlesExternalEvents(matching: [])
        .commands {
            CommandGroup(after: .newItem) {
                Button("Show Library") { CaptureLibraryModel.shared.show() }
                    .keyboardShortcut("l", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .help) {
                Button("Welcome to Screendrop") { OnboardingWindowController.show() }
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { SettingsWindowController.show(tab: .general) }
                    .keyboardShortcut(",", modifiers: .command)
            }
        }
        
        WindowGroup("Screendrop Annotate", id: "ANNOTATION_EDITOR", for: URL.self) { value in
            AnnotationEditorWindow(url: value)
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1100, height: 760)
        .handlesExternalEvents(matching: [])

        WindowGroup("Screendrop Recording Editor", id: "VIDEO_EDITOR", for: URL.self) { value in
            RecordingStudioWindow(url: value)
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1360, height: 860)
        .handlesExternalEvents(matching: [])
        .commands { StudioCommands() }
    }

    @MainActor
    private func configurePreviewPresentation() {
        CaptureLibraryModel.shared.installOpener { [openWindow] in
            openWindow(id: "CAPTURE_LIBRARY")
        }
        CaptureShelfPresenter.shared.onAnnotate = { [openWindow] url in
            openWindow(id: "ANNOTATION_EDITOR", value: url)
        }
        let openVideoEditor: (URL) -> Void = { [openWindow] url in
            let editorURL = ScreenshotHistoryStore.shared.editorURL(for: url)
            openWindow(id: "VIDEO_EDITOR", value: editorURL)
            // Refocusing an existing Studio window does not run its load task
            // again. New windows dismiss their card after a successful load.
            if StudioProjectRegistry.shared.hasLoadedEditor(for: editorURL) {
                CaptureShelf.shared.dismissVideo(for: editorURL)
            }
        }
        CaptureShelfPresenter.shared.onEditVideo = openVideoEditor
        // The menu bar extra has no scene of its own, so it reaches Studio
        // through this opener.
        RecordingProjectOpener.shared.openHandler = openVideoEditor

        CaptureCoordinator.shared.onShowPreview = { [openWindow] url, displayID, source in
            // Set the editor openers first so auto-annotate can fire during add.
            CaptureShelfPresenter.shared.onAnnotate = { url in
                openWindow(id: "ANNOTATION_EDITOR", value: url)
            }
            CaptureShelfPresenter.shared.onEditVideo = openVideoEditor

            let historyURL = ScreenshotHistoryStore.shared.importScreenshot(from: url, source: source)
            CaptureShelf.shared.add(url: historyURL)

            if AfterCaptureActions.isEnabled(.showOverlay, for: .screenshot) {
                CaptureShelfPresenter.shared.show(displayID: displayID)
            }

            return historyURL
        }

        appDelegate.onOpenFiles = { [openWindow] urls in
            for url in urls where UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true {
                let historyURL = ScreenshotHistoryStore.shared.importScreenshot(from: url)
                openWindow(id: "ANNOTATION_EDITOR", value: historyURL)
            }
        }

        ScreenRecordingManager.shared.onFinishRecording = { session, displayID in
            Task { @MainActor in
                // A recording session is already an editable project: the
                // screen, camera, audio, and event tracks do not need to be
                // flattened before Studio can open them. Rendering here made
                // Stop behave like Export and blocked short recordings behind
                // a full-resolution transcode.
                let historyURL = await ScreenshotHistoryStore.shared.importRecordingSession(session)
                RecordingProjectStore.shared.reload()
                CaptureShelf.shared.addVideo(url: historyURL)
                if AfterCaptureActions.isEnabled(.showOverlay, for: .recording) {
                    CaptureShelfPresenter.shared.show(displayID: displayID)
                }
            }
        }
    }
}

// MARK: - App Delegate

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let updaterManager = UpdaterManager.shared
    private var openedFilesAtLaunch = false

    /// Files handed to us via Finder's "Open With" (or `open -a Screendrop`)
    /// before `onOpenFiles` is wired up, e.g. a cold launch where SwiftUI's
    /// scene body - and therefore the `openWindow` closure - hasn't run yet.
    private var pendingOpenURLs: [URL] = []
    /// `screendrop://` commands queued for the same reason: the preview and
    /// Library openers are installed in the same place as `onOpenFiles`.
    private var pendingCommands: [URL] = []
    var onOpenFiles: (([URL]) -> Void)? {
        didSet {
            guard let onOpenFiles else { return }
            if !pendingOpenURLs.isEmpty {
                let urls = pendingOpenURLs
                pendingOpenURLs = []
                onOpenFiles(urls)
            }
            performPendingCommands()
        }
    }

    /// The notification delegate has to be in place *before* launch
    /// finishes, or the system handles clicks on export notifications
    /// itself - activating the app and never calling us back to reveal the
    /// file. `applicationDidFinishLaunching` is already too late.
    func applicationWillFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = RecordingExportNotificationDelegate.shared
        RecordingExportNotifier.registerCategories()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        #if DEBUG
        if RecordingExportBenchmark.runIfRequested() { return }
        if RecordingInputSoundsCheck.runIfRequested() { return }
        if ViewportSteadyCheck.runIfRequested() { return }
        #endif
        HotkeyManager.shared.registerHotkeys()
        updaterManager.start()
        AgentServer.shared.updateForPreference()
        RecordingRecoveryCoordinator.recoverInterruptedRecordings()
        // Indexing is background work; let launch settle first.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            CaptureLibraryIndex.shared.start()
        }
        let launchEvent = NSAppleEventManager.shared().currentAppleEvent
        // A `screendrop://` launch is delivered after this returns. Mark it
        // handled now so the queued Library open below doesn't also run.
        if let launchEvent,
           launchEvent.eventClass == kInternetEventClass,
           launchEvent.eventID == kAEGetURL {
            openedFilesAtLaunch = true
        }
        let launchReason = launchEvent?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue
        let launchedInBackground = launchReason == keyAELaunchedAsLogInItem
            || launchReason == keyAELaunchedAsServiceItem
            || CommandLine.arguments.contains(AgentSocket.launchedByAgentArgument)
        // Let Finder's open-file event reach its editor without also opening a
        // Library. Login/service launches keep the existing quiet menu-bar mode.
        DispatchQueue.main.async { [weak self] in
            guard let self, !launchedInBackground, !self.openedFilesAtLaunch else { return }
            // A fresh install opens on the welcome flow instead.
            guard !OnboardingWindowController.showIfNeeded() else { return }
            CaptureLibraryModel.shared.show()
        }
    }

    /// Finder "Open With", `open -a Screendrop file.png`, and `screendrop://` commands.
    func application(_ application: NSApplication, open urls: [URL]) {
        // The Dev build registers `screendrop-dev` so it never steals links
        // from an installed release build (see SCREENDROP_URL_SCHEME).
        let commands = urls.filter { ["screendrop", "screendrop-dev"].contains($0.scheme?.lowercased()) }
        let files = urls.filter(\.isFileURL)
        if !commands.isEmpty || !files.isEmpty {
            openedFilesAtLaunch = true
        }
        if !commands.isEmpty {
            pendingCommands.append(contentsOf: commands)
            performPendingCommands()
        }
        guard !files.isEmpty else { return }
        guard let onOpenFiles else {
            pendingOpenURLs.append(contentsOf: files)
            return
        }
        onOpenFiles(files)
    }

    /// Runs once the SwiftUI openers exist. Host is the command:
    /// `screendrop://capture-area`, `screendrop://open-settings?tab=screenshots`.
    private func performPendingCommands() {
        guard onOpenFiles != nil, !pendingCommands.isEmpty else { return }
        let commands = pendingCommands
        pendingCommands = []
        for url in commands {
            switch url.host?.lowercased() {
            case "capture-fullscreen":
                CaptureCoordinator.shared.captureFullscreen()
            case "capture-window":
                CaptureCoordinator.shared.captureWindow()
            case "capture-area":
                CaptureCoordinator.shared.captureArea()
            case "capture-text":
                CaptureCoordinator.shared.captureText()
            case "record-screen":
                // Showing the picker mid-recording would swap out the
                // recording bar, so the same link stops it instead.
                if ScreenRecordingManager.shared.isActive {
                    ScreenRecordingManager.shared.stopRecording()
                } else {
                    RecordingPickerPresenter.shared.show()
                }
            case "stop-recording":
                ScreenRecordingManager.shared.stopRecording()
            case "open-library":
                CaptureLibraryModel.shared.show()
            case "open-settings":
                SettingsWindowController.show(tab: settingsTab(from: url))
            default:
                break
            }
        }
    }

    private func settingsTab(from url: URL) -> SettingsTab? {
        guard let raw = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first(where: { $0.name == "tab" })?
            .value else { return nil }
        return SettingsTab(rawValue: raw)
    }

    /// Finder, Spotlight and the Dock all reopen the same Library window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        CaptureLibraryModel.shared.show()
        return false
    }

    /// Removes the agent socket so a relay sees the app is gone and
    /// relaunches it, rather than connecting to a dead file.
    func applicationWillTerminate(_ notification: Notification) {
        AgentServer.shared.stop()
    }

    /// Guard against silently losing captures. Screenshots that were never
    /// saved to disk (Auto Save off and not manually saved) only live in the
    /// temporary directory, so quitting - including a Sparkle update relaunch,
    /// which terminates the app - discards them. Warn before that happens.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Studio's autosave is debounced. Flushing here means quitting never
        // costs the last edit - the project reopens on its draft.
        StudioProjectRegistry.shared.flushDrafts()
        let unsavedProjectCount = StudioProjectRegistry.shared.unsavedProjectCount
        let unsavedCount = CaptureShelf.shared.unsavedItems.count
        if ScreenRecordingManager.shared.isActive {
            NSApp.activate(ignoringOtherApps: true)

            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = String(localized: "A screen recording is still in progress")
            if unsavedCount == 0 {
                alert.informativeText = String(localized: "Screendrop will finish and save the recording before quitting. This can take a moment for a long recording.")
            } else if unsavedCount == 1 {
                alert.informativeText = String(localized: "Screendrop will finish and save the recording before quitting. You also have 1 unsaved capture that will be discarded.")
            } else {
                alert.informativeText = String(localized: "Screendrop will finish and save the recording before quitting. You also have \(unsavedCount) unsaved captures that will be discarded.")
            }
            alert.addButton(withTitle: String(localized: "Cancel"))
            alert.addButton(withTitle: String(localized: "Finish Recording and Quit"))

            guard alert.runModal() == .alertSecondButtonReturn else {
                return .terminateCancel
            }

            ScreenRecordingManager.shared.finishForTermination { session in
                Task { @MainActor in
                    if let session {
                        _ = await ScreenshotHistoryStore.shared.importRecordingSession(session)
                    }
                    sender.reply(toApplicationShouldTerminate: true)
                }
            }
            return .terminateLater
        }

        guard unsavedCount > 0 else { return .terminateNow }

        NSApp.activate(ignoringOtherApps: true)

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = unsavedCount == 1
            ? String(localized: "You have 1 unsaved capture")
            : String(localized: "You have \(unsavedCount) unsaved captures")
        var informativeText = String(localized: """
        These captures haven't been saved to your Mac and will be lost if you quit. \
        Turn on Auto Save in Settings to keep every capture automatically.
        """)
        if unsavedProjectCount > 0 {
            // Unlike captures, these are safe - say so, so the warning above
            // doesn't read as covering them too.
            informativeText += "\n\n" + (unsavedProjectCount == 1
                ? String(localized: "1 recording project has unsaved edits. Those are kept and restored the next time you open them.")
                : String(localized: "\(unsavedProjectCount) recording projects have unsaved edits. Those are kept and restored the next time you open them."))
        }
        alert.informativeText = informativeText

        // Cancel is the default (and leftmost-safe) action so an accidental
        // Return never discards work.
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.addButton(withTitle: String(localized: "Quit Anyway"))

        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }
}
