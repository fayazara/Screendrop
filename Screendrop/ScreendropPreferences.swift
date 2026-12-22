//
//  ScreendropPreferences.swift
//  Screendrop
//
//  Created by Codex on 26/04/26.
//

import AppKit
import ImageIO
import UniformTypeIdentifiers

enum ScreendropPreferences {
    static let autoSaveKey = "autoSaveScreenshots"
    static let saveButtonUsesFolderKey = "saveButtonUsesConfiguredFolder"
    static let autoCopyKey = "autoCopyScreenshotsToClipboard"
    static let autoCompressKey = "autoCompressScreenshots"
    static let exportFormatKey = "exportFormat"
    static let compressionQualityKey = "compressionQuality"
    static let exportDirectoryPathKey = "exportDirectoryPath"
    static let fullscreenHotkeyKey = "captureHotkey.fullscreen"
    static let windowHotkeyKey = "captureHotkey.window"
    static let areaHotkeyKey = "captureHotkey.area"
    static let textCaptureHotkeyKey = "captureHotkey.textCapture"
    static let previousAreaHotkeyKey = "captureHotkey.previousArea"
    static let screenRecordingHotkeyKey = "captureHotkey.screenRecording"
    static let playSoundsKey = "playSounds"
    static let showMenuBarIconKey = "showMenuBarIcon"
    static let hideDockIconKey = "hideDockIcon"
    /// Settings → Experimental: the Studio and screenshot editor inspectors
    /// as cards instead of the plain list. The key keeps its first name so
    /// the choice already made carries over.
    static let studioCardInspectorKey = "studioCardInspector"
    /// Studio without a sidebar: one glass row of tools under the picture.
    /// Off until it has been tried out; read as a window opens.
    static let usesNewStudioKey = "labs.newStudio"
    /// The screenshot editor laid out the same way. Read as a window opens.
    static let usesNewScreenshotEditorKey = "labs.newScreenshotEditor"
    /// The new screenshot editor's Look card, left as it was last.
    static let annotationLookOpenKey = "annotationLookOpen"
    static let includeAppWindowsInCapturesKey = "includeAppWindowsInCaptures"
    static let captureWindowShadowKey = "captureWindowShadow"
    static let captureDelaySecondsKey = "captureDelaySeconds"
    static let previewPositionKey = "previewPosition"
    static let previewAutoCloseSecondsKey = "previewAutoCloseSeconds"
    static let previewCloseAfterDraggingKey = "previewCloseAfterDragging"
    /// Where the tucked shelf's handle sits along the screen edge, from 0
    /// (top) to 1 (bottom).
    static let shelfHandlePositionKey = "captureShelfHandlePosition"
    static let overlayCardLayoutKey = "overlayCardLayout"
    static let lowResolutionEditorPreviewKey = "lowResolutionEditorPreview"
    /// The tool the annotator opens with: a tool's raw value, or
    /// `startingToolLastUsed` to reopen with whatever was picked last.
    static let annotationStartingToolKey = "annotationStartingTool"
    static let startingToolLastUsed = "lastUsed"
    static let trimFullscreenMenuBarKey = "trimFullscreenMenuBar"
    static let hideDesktopIconsKey = "hideDesktopIcons"
    static let screenshotFileNameTemplateKey = "screenshotFileNameTemplate"
    /// The last area drawn for a screenshot, as `[x, y, width, height]` in
    /// global Quartz points (top-left origin), for Capture Previous Area.
    static let screenshotLastAreaKey = "screenshotLastArea"
    static let recordingCameraDeviceIDKey = "recordingCameraDeviceID"
    static let recordingBarOriginKey = "recordingBarOrigin"
    static let recordingMicrophoneDeviceIDKey = "recordingMicrophoneDeviceID"
    static let recordingSystemAudioKey = "recordingSystemAudio"
    static let recordingStartDelaySecondsKey = "recordingStartDelaySeconds"
    static let recordingTeleprompterEnabledKey = "recordingTeleprompterEnabled"
    static let recordingTeleprompterScriptKey = "recordingTeleprompterScript"
    static let recordingTeleprompterLineCountKey = "recordingTeleprompterLineCount"
    static let revealExportInFinderKey = "revealExportInFinder"
    /// Lets AI agents (Claude Code, Codex, ...) edit recordings through the
    /// local MCP server. On unless turned off.
    static let agentServerEnabledKey = "agentServerEnabled"
    /// The ratio an area recording's selection is locked to ("16:9"), or
    /// empty for freeform.
    static let recordingAreaAspectKey = "recordingAreaAspect"
    /// The last area recorded, so a retake starts from the same framing.
    static let recordingAreaLastSelectionKey = "recordingAreaLastSelection"

    private static let defaultCompressionQuality = 0.8

    static var autoSave: Bool {
        UserDefaults.standard.bool(forKey: autoSaveKey)
    }

    static var saveButtonUsesConfiguredFolder: Bool {
        if UserDefaults.standard.object(forKey: saveButtonUsesFolderKey) == nil {
            return autoSave
        }
        return UserDefaults.standard.bool(forKey: saveButtonUsesFolderKey)
    }
    
    static var autoCopy: Bool {
        UserDefaults.standard.bool(forKey: autoCopyKey)
    }
    
    static var autoCompress: Bool {
        UserDefaults.standard.bool(forKey: autoCompressKey)
    }

    static var exportFormat: ScreenshotExportFormat {
        if let rawValue = UserDefaults.standard.string(forKey: exportFormatKey),
           let format = ScreenshotExportFormat(rawValue: rawValue) {
            return format
        }

        return autoCompress ? .jpeg : .png
    }
    
    static var compressionQuality: Double {
        let value = UserDefaults.standard.object(forKey: compressionQualityKey) as? Double ?? defaultCompressionQuality
        return min(max(value, 0.1), 1)
    }
    
    static var exportDirectory: URL {
        if let path = UserDefaults.standard.string(forKey: exportDirectoryPathKey),
           !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        
        return defaultExportDirectory
    }
    
    static var defaultExportDirectory: URL {
        let picturesDirectory = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
        return (picturesDirectory ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures"))
            .appendingPathComponent("Screendrop", isDirectory: true)
    }

    /// Where the user last dragged the pre-record bar's panel, in screen
    /// coordinates. Nil until they move it; the bar then opens centered.
    static var recordingBarOrigin: CGPoint? {
        get {
            guard let string = UserDefaults.standard.string(forKey: recordingBarOriginKey) else { return nil }
            let point = NSPointFromString(string)
            guard point.x.isFinite, point.y.isFinite else { return nil }
            return point
        }
        set {
            if let newValue {
                UserDefaults.standard.set(NSStringFromPoint(newValue), forKey: recordingBarOriginKey)
            } else {
                UserDefaults.standard.removeObject(forKey: recordingBarOriginKey)
            }
        }
    }

    /// Unique ID of the camera recorded alongside the screen. Empty = camera off.
    static var recordingCameraDeviceID: String {
        get { UserDefaults.standard.string(forKey: recordingCameraDeviceIDKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: recordingCameraDeviceIDKey) }
    }

    /// Unique ID of the microphone captured during recordings. Empty = mic off.
    static var recordingMicrophoneDeviceID: String {
        get { UserDefaults.standard.string(forKey: recordingMicrophoneDeviceIDKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: recordingMicrophoneDeviceIDKey) }
    }

    /// Whether recordings include system audio. Defaults to off.
    static var recordingSystemAudio: Bool {
        get { UserDefaults.standard.bool(forKey: recordingSystemAudioKey) }
        set { UserDefaults.standard.set(newValue, forKey: recordingSystemAudioKey) }
    }

    /// Countdown delay (in seconds) before a recording starts. 0 means off.
    static var recordingStartDelaySeconds: Int {
        max(0, UserDefaults.standard.integer(forKey: recordingStartDelaySecondsKey))
    }

    static var recordingAreaAspect: RecordingAreaAspect? {
        get {
            UserDefaults.standard.string(forKey: recordingAreaAspectKey)
                .flatMap(RecordingAreaAspect.init(storageValue:))
        }
        set { UserDefaults.standard.set(newValue?.storageValue ?? "", forKey: recordingAreaAspectKey) }
    }

    /// The last area recorded, in global AppKit coordinates, with the display
    /// it was on. Restored only while that display is attached and still
    /// contains it.
    static var recordingAreaLastSelection: (displayID: CGDirectDisplayID, rect: CGRect)? {
        get {
            let parts = (UserDefaults.standard.string(forKey: recordingAreaLastSelectionKey) ?? "")
                .split(separator: ",")
                .compactMap { Double($0) }
            guard parts.count == 5, parts[3] > 0, parts[4] > 0 else { return nil }
            return (CGDirectDisplayID(parts[0]), CGRect(x: parts[1], y: parts[2], width: parts[3], height: parts[4]))
        }
        set {
            guard let newValue else {
                UserDefaults.standard.removeObject(forKey: recordingAreaLastSelectionKey)
                return
            }
            let rect = newValue.rect
            let value = [Double(newValue.displayID), rect.minX, rect.minY, rect.width, rect.height]
                .map { String($0) }
                .joined(separator: ",")
            UserDefaults.standard.set(value, forKey: recordingAreaLastSelectionKey)
        }
    }

    /// Whether the notch teleprompter appears during recordings. Defaults to off.
    static var recordingTeleprompterEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: recordingTeleprompterEnabledKey) }
        set { UserDefaults.standard.set(newValue, forKey: recordingTeleprompterEnabledKey) }
    }

    /// The script read from the teleprompter. Empty means nothing to show.
    static var recordingTeleprompterScript: String {
        get { UserDefaults.standard.string(forKey: recordingTeleprompterScriptKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: recordingTeleprompterScriptKey) }
    }

    static let teleprompterLineCountRange = 2...5

    /// How many script lines the teleprompter shows at once.
    static var recordingTeleprompterLineCount: Int {
        get {
            let stored = UserDefaults.standard.integer(forKey: recordingTeleprompterLineCountKey)
            guard stored != 0 else { return 3 }
            return min(max(stored, teleprompterLineCountRange.lowerBound), teleprompterLineCountRange.upperBound)
        }
        set { UserDefaults.standard.set(newValue, forKey: recordingTeleprompterLineCountKey) }
    }

    /// Whether to play the shutter sound after a screenshot. Defaults to on.
    static var playSounds: Bool {
        if UserDefaults.standard.object(forKey: playSoundsKey) == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: playSoundsKey)
    }

    /// Whether the menu bar icon is shown. Defaults to on.
    static var showMenuBarIcon: Bool {
        if UserDefaults.standard.object(forKey: showMenuBarIconKey) == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: showMenuBarIconKey)
    }

    /// Whether Screendrop's own windows and floating controls are visible in
    /// screenshots and screen recordings. Defaults to off for capture privacy.
    /// Keeps the app `.accessory` even while its windows are open, so the
    /// Dock icon never appears. Defaults to off.
    static var hideDockIcon: Bool {
        UserDefaults.standard.bool(forKey: hideDockIconKey)
    }

    static var includeAppWindowsInCaptures: Bool {
        UserDefaults.standard.bool(forKey: includeAppWindowsInCapturesKey)
    }

    /// Whether captured windows include their drop shadow. Defaults to off
    /// (tighter, shadow-free crops).
    static var captureWindowShadow: Bool {
        UserDefaults.standard.bool(forKey: captureWindowShadowKey)
    }

    /// Countdown delay (in seconds) before a capture is taken. 0 means off.
    static var captureDelaySeconds: Int {
        max(0, UserDefaults.standard.integer(forKey: captureDelaySecondsKey))
    }

    /// Which screen corner the preview overlay docks to.
    static var previewPosition: PreviewOverlayPosition {
        guard let raw = UserDefaults.standard.string(forKey: previewPositionKey),
              let position = PreviewOverlayPosition(rawValue: raw) else {
            return .right
        }
        return position
    }

    /// Seconds before the preview overlay auto-dismisses. 0 means never.
    static var previewAutoCloseSeconds: Int {
        max(0, UserDefaults.standard.integer(forKey: previewAutoCloseSecondsKey))
    }

    /// Whether dragging a preview card out dismisses it. Defaults to on.
    static var previewCloseAfterDragging: Bool {
        if UserDefaults.standard.object(forKey: previewCloseAfterDraggingKey) == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: previewCloseAfterDraggingKey)
    }

    /// Whether the annotation editor displays a downscaled preview of the
    /// screenshot to reduce memory usage. This only affects the on-screen
    /// editing preview - exported images are always rendered at full
    /// resolution. Defaults to on.
    static var lowResolutionEditorPreview: Bool {
        if UserDefaults.standard.object(forKey: lowResolutionEditorPreviewKey) == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: lowResolutionEditorPreviewKey)
    }
    
    /// Whether a finished Studio export selects the file in Finder. An export
    /// is a deliberate "hand me the file" action, so this defaults to on.
    static var revealExportInFinder: Bool {
        if UserDefaults.standard.object(forKey: revealExportInFinderKey) == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: revealExportInFinderKey)
    }

    static var usesNewScreenshotEditor: Bool {
        UserDefaults.standard.bool(forKey: usesNewScreenshotEditorKey)
    }

    static var usesNewStudio: Bool {
        UserDefaults.standard.bool(forKey: usesNewStudioKey)
    }

    static var agentServerEnabled: Bool {
        if UserDefaults.standard.object(forKey: agentServerEnabledKey) == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: agentServerEnabledKey)
    }

    /// Whether fullscreen captures on notched displays trim the empty black
    /// menu-bar strip at the top. The strip is only removed when it's solid
    /// black (menu bar hidden); a revealed menu bar is preserved. Defaults to on.
    static var trimFullscreenMenuBar: Bool {
        if UserDefaults.standard.object(forKey: trimFullscreenMenuBarKey) == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: trimFullscreenMenuBarKey)
    }

    /// Whether fullscreen and area captures and recordings cover the desktop
    /// icons (and widgets) with the wallpaper. Defaults to off.
    static var hideDesktopIcons: Bool {
        UserDefaults.standard.bool(forKey: hideDesktopIconsKey)
    }

    /// The name pattern for new screenshots; see `ScreenshotFileNaming`.
    static var screenshotFileNameTemplate: String {
        UserDefaults.standard.string(forKey: screenshotFileNameTemplateKey) ?? ScreenshotFileNaming.defaultTemplate
    }

    /// Global Quartz points, top-left origin.
    static var screenshotLastArea: CGRect? {
        get {
            guard let values = UserDefaults.standard.array(forKey: screenshotLastAreaKey) as? [Double],
                  values.count == 4, values.allSatisfy(\.isFinite), values[2] >= 1, values[3] >= 1 else { return nil }
            return CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
        }
        set {
            guard let rect = newValue?.standardized, rect.width >= 1, rect.height >= 1 else {
                UserDefaults.standard.removeObject(forKey: screenshotLastAreaKey)
                return
            }
            UserDefaults.standard.set(
                [rect.minX, rect.minY, rect.width, rect.height].map(Double.init),
                forKey: screenshotLastAreaKey
            )
        }
    }

}

enum PreviewOverlayPosition: String, CaseIterable, Identifiable {
    case left
    case right

    var id: String { rawValue }

    var title: String {
        switch self {
        case .left: "Bottom left"
        case .right: "Bottom right"
        }
    }
}

enum ScreenshotExportFormat: String, CaseIterable, Identifiable {
    case png
    case jpeg
    case heic

    var id: String { rawValue }

    var title: String {
        switch self {
        case .png:
            "PNG"
        case .jpeg:
            "JPEG"
        case .heic:
            "HEIC"
        }
    }

    var fileExtension: String {
        switch self {
        case .png:
            "png"
        case .jpeg:
            "jpg"
        case .heic:
            "heic"
        }
    }

    var contentType: UTType {
        switch self {
        case .png:
            .png
        case .jpeg:
            .jpeg
        case .heic:
            .heic
        }
    }

    var usesLossyQuality: Bool {
        self != .png
    }
}

enum ScreenshotFileActions {
    static func copyImageToClipboard(from url: URL) throws {
        let contentType = UTType(filenameExtension: url.pathExtension)
        let dataType: NSPasteboard.PasteboardType = if contentType?.conforms(to: .jpeg) == true {
            NSPasteboard.PasteboardType(UTType.jpeg.identifier)
        } else {
            .png
        }

        try copyImageToClipboard(from: url, dataType: dataType)
    }

    static func copyPNGToClipboard(from url: URL) throws {
        try copyImageToClipboard(from: url, dataType: .png)
    }

    private static func copyImageToClipboard(from url: URL, dataType: NSPasteboard.PasteboardType) throws {
        let imageData = try Data(contentsOf: url, options: .mappedIfSafe)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()

        // Write several representations on a single pasteboard item so that
        // every kind of paste target can find a flavor it understands:
        //
        // - `.fileURL`: terminals and apps that "paste a file" (e.g. opencode's
        //   terminal, editors, Slack) read the file reference from disk.
        // - image data / `.tiff`: rich-text and web targets (Gmail, Notes, Mail,
        //   image editors) read raw pixels directly.
        //
        // Only providing image data is why pasting worked in Gmail but not in
        // terminal apps - those read the file URL flavor instead.
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .fileURL)
        item.setData(imageData, forType: dataType)
        if let tiffData = NSBitmapImageRep(data: imageData)?.tiffRepresentation
            ?? NSImage(data: imageData)?.tiffRepresentation {
            item.setData(tiffData, forType: .tiff)
        }

        pasteboard.writeObjects([item])
    }
    
    @discardableResult
    static func saveToDefaultLocation(from url: URL) throws -> URL {
        let destinationDirectory = ScreendropPreferences.exportDirectory
        try FileManager.default.createDirectory(
            at: destinationDirectory,
            withIntermediateDirectories: true
        )
        
        let destinationURL = uniqueDestinationURL(
            for: exportFileName(for: url),
            in: destinationDirectory
        )
        try save(from: url, to: destinationURL)
        return destinationURL
    }
    
    static func save(from sourceURL: URL, to destinationURL: URL) throws {
        if ScreendropPreferences.exportFormat == .png {
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try FileManager.default.removeItem(at: destinationURL)
            }
            
            try FileManager.default.copyItem(at: sourceURL, to: destinationURL)
        } else {
            try exportImage(from: sourceURL, to: destinationURL, contentType: ScreendropPreferences.exportFormat.contentType)
        }
    }

    /// Updates an already-associated export without changing its file format.
    /// The replacement is staged beside the destination and atomically swapped
    /// in only after encoding succeeds, so the last good export is never deleted
    /// first. Pixel dimensions are preserved; PNG-to-PNG updates copy bytes.
    static func replaceExistingExport(from sourceURL: URL, at destinationURL: URL) throws {
        guard let destinationType = exportContentType(for: destinationURL) else {
            throw CocoaError(.fileWriteUnknown)
        }

        let stagingURL = destinationURL
            .deletingLastPathComponent()
            .appendingPathComponent(".Screendrop-\(UUID().uuidString)-\(destinationURL.lastPathComponent)")
        defer { try? FileManager.default.removeItem(at: stagingURL) }

        if destinationType == .png, actualImageContentType(at: sourceURL) == .png {
            try FileManager.default.copyItem(at: sourceURL, to: stagingURL)
        } else {
            try exportImage(from: sourceURL, to: stagingURL, contentType: destinationType)
        }

        if FileManager.default.fileExists(atPath: destinationURL.path) {
            _ = try FileManager.default.replaceItemAt(destinationURL, withItemAt: stagingURL)
        } else {
            try FileManager.default.moveItem(at: stagingURL, to: destinationURL)
        }
    }
    
    static func exportFileName(for sourceURL: URL) -> String {
        return sourceURL
            .deletingPathExtension()
            .appendingPathExtension(ScreendropPreferences.exportFormat.fileExtension)
            .lastPathComponent
    }
    
    static var exportContentType: UTType {
        ScreendropPreferences.exportFormat.contentType
    }
    
    private static func exportImage(from sourceURL: URL, to destinationURL: URL, contentType: UTType) throws {
        if FileManager.default.fileExists(atPath: destinationURL.path) {
            try FileManager.default.removeItem(at: destinationURL)
        }
        
        guard let source = CGImageSourceCreateWithURL(
            sourceURL as CFURL,
            [kCGImageSourceShouldCache: false] as CFDictionary
        ) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        
        guard let destination = CGImageDestinationCreateWithURL(
            destinationURL as CFURL,
            contentType.identifier as CFString,
            1,
            nil
        ) else {
            throw CocoaError(.fileWriteUnknown)
        }
        
        let options: [CFString: Any] = contentType == .png ? [:] : [
            kCGImageDestinationLossyCompressionQuality: ScreendropPreferences.compressionQuality
        ]
        
        CGImageDestinationAddImageFromSource(destination, source, 0, options as CFDictionary)
        
        guard CGImageDestinationFinalize(destination) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    private static func exportContentType(for url: URL) -> UTType? {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return nil }
        if type.conforms(to: .png) { return .png }
        if type.conforms(to: .jpeg) { return .jpeg }
        if type.conforms(to: .heic) { return .heic }
        return nil
    }

    private static func actualImageContentType(at url: URL) -> UTType? {
        guard let source = CGImageSourceCreateWithURL(
            url as CFURL,
            [kCGImageSourceShouldCache: false] as CFDictionary
        ), let identifier = CGImageSourceGetType(source) else {
            return nil
        }

        guard let type = UTType(identifier as String) else { return nil }
        if type.conforms(to: .png) { return .png }
        if type.conforms(to: .jpeg) { return .jpeg }
        if type.conforms(to: .heic) { return .heic }
        return type
    }
    
    private static func uniqueDestinationURL(for fileName: String, in directory: URL) -> URL {
        let originalURL = directory.appendingPathComponent(fileName)
        
        guard FileManager.default.fileExists(atPath: originalURL.path) else {
            return originalURL
        }
        
        let baseName = originalURL.deletingPathExtension().lastPathComponent
        let pathExtension = originalURL.pathExtension
        
        for index in 1...10_000 {
            let numberedName = "\(baseName) \(index)"
            let candidateURL = directory
                .appendingPathComponent(numberedName)
                .appendingPathExtension(pathExtension)
            
            if !FileManager.default.fileExists(atPath: candidateURL.path) {
                return candidateURL
            }
        }
        
        return directory
            .appendingPathComponent("\(baseName) \(UUID().uuidString)")
            .appendingPathExtension(pathExtension)
    }
}

// MARK: - Library analysis

extension ScreendropPreferences {
    /// The master switch for reading and sorting captures in the background.
    static let libraryAnalyzeCapturesKey = "libraryAnalyzeCaptures"
    /// Whether captures from before `libraryAutoSortSince` are sorted by the
    /// model too. Off until the user opts in, since it can take hours.
    static let librarySortExistingKey = "librarySortExistingCaptures"
    static let librarySortOfferDismissedKey = "librarySortOfferDismissed"
    private static let libraryAutoSortSinceKey = "libraryAutoSortSince"

    static var libraryAnalyzeCaptures: Bool {
        UserDefaults.standard.object(forKey: libraryAnalyzeCapturesKey) as? Bool ?? true
    }

    static var librarySortExisting: Bool {
        UserDefaults.standard.bool(forKey: librarySortExistingKey)
    }

    /// Captures made from this moment on are sorted automatically; older ones
    /// wait for the opt-in. Fixed the first time it's read.
    static var libraryAutoSortSince: Date {
        let stored = UserDefaults.standard.double(forKey: libraryAutoSortSinceKey)
        if stored > 0 { return Date(timeIntervalSinceReferenceDate: stored) }
        let now = Date()
        UserDefaults.standard.set(now.timeIntervalSinceReferenceDate, forKey: libraryAutoSortSinceKey)
        return now
    }
}

extension ScreendropPreferences {
    /// Set once the welcome flow is finished or closed. Installs that
    /// already had captures when it shipped are marked done without seeing it.
    static let onboardingCompletedKey = "onboardingCompleted"
    /// The welcome step on screen, so a relaunch (macOS's "Quit & Reopen"
    /// after granting Screen Recording) lands back where the user was.
    static let onboardingStepKey = "onboardingStep"

    static var onboardingCompleted: Bool {
        get { UserDefaults.standard.bool(forKey: onboardingCompletedKey) }
        set { UserDefaults.standard.set(newValue, forKey: onboardingCompletedKey) }
    }

    static var onboardingStep: Int {
        get { UserDefaults.standard.integer(forKey: onboardingStepKey) }
        set { UserDefaults.standard.set(newValue, forKey: onboardingStepKey) }
    }

    /// Decides once, at the very start of launch, whether this install
    /// gets the welcome flow. Any preference saved by an earlier version
    /// means an existing user, who skips it; a fresh install has none yet.
    /// The answer is stored straight away, so the keys a first launch
    /// writes don't make its relaunch look like an existing install.
    static func settleOnboardingForExistingInstall() {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: onboardingCompletedKey) == nil else { return }
        let domain = Bundle.main.bundleIdentifier.flatMap { defaults.persistentDomain(forName: $0) } ?? [:]
        let ownKeys: Set = [onboardingCompletedKey, onboardingStepKey]
        onboardingCompleted = domain.keys.contains { !ownKeys.contains($0) }
    }
}

extension ScreendropPreferences {
    /// Whether Studio transcribes a narrated recording as it opens, so the
    /// Script is ready by the time it's looked at. Defaults to on.
    static let studioAutoTranscribeKey = "studioAutoTranscribe"
    /// Words the transcriber should expect: product names and jargon it
    /// would otherwise mishear. One per line.
    static let transcriptionVocabularyKey = "transcriptionVocabulary"

    static var studioAutoTranscribe: Bool {
        UserDefaults.standard.object(forKey: studioAutoTranscribeKey) as? Bool ?? true
    }

    static var transcriptionVocabulary: [String] {
        get {
            (UserDefaults.standard.string(forKey: transcriptionVocabularyKey) ?? "")
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        }
        set {
            UserDefaults.standard.set(newValue.joined(separator: "\n"), forKey: transcriptionVocabularyKey)
        }
    }

    /// Adds words to the vocabulary, skipping ones already there in any case.
    static func addTranscriptionVocabulary(_ words: [String]) {
        var vocabulary = transcriptionVocabulary
        var known = Set(vocabulary.map { $0.lowercased() })
        for word in words {
            let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, known.insert(trimmed.lowercased()).inserted else { continue }
            vocabulary.append(trimmed)
        }
        transcriptionVocabulary = vocabulary
    }
}
