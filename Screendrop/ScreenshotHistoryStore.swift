//
//  ScreenshotHistoryStore.swift
//  Screendrop
//
//  Created by Codex on 01/05/26.
//

import AppKit
import AVFoundation
@preconcurrency import CoreMedia
import Observation

nonisolated struct ScreenshotHistoryItem: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var createdAt: Date
    var updatedAt: Date
    var fileName: String
    var pixelWidth: Int
    var pixelHeight: Int
    var kind: PreviewMediaKind
    var duration: Double?
    var cloudURL: String?
    /// Whether this screenshot has an editable annotation sidecar document.
    var hasEdits: Bool
    /// Absolute path to the non-destructive recording package, when this video
    /// belongs to the new Studio workflow. Older video items remain bare files.
    var recordingSessionPath: String?
    /// A Library title, kept separate from the file name and editable sidecars.
    var displayName: String?
    /// The app the screenshot was taken from, when it could be told.
    var source: CaptureSource?
    /// Where the mouse pointer was in the screenshot, for the editor's
    /// Pointer to start from. Nil for videos, imports and older captures.
    var pointer: CapturedPointer?

    var recordingSession: RecordingSession? {
        guard let recordingSessionPath else { return nil }
        let session = RecordingSession(directoryURL: URL(fileURLWithPath: recordingSessionPath, isDirectory: true))
        return RecordingSession.isSessionDirectory(session.directoryURL) ? session : nil
    }

    var url: URL {
        if let recordingSession {
            return recordingSession.deliverableURL
        }
        return ScreenshotHistoryStore.historyDirectory.appendingPathComponent(fileName)
    }

    var editorURL: URL {
        recordingSession?.directoryURL ?? url
    }

    var isVideo: Bool { kind == .video }

    // Backward-compatible decoding: existing history.json entries have no
    // `kind` or `duration` fields, so they default to .image / nil.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        fileName = try container.decode(String.self, forKey: .fileName)
        pixelWidth = try container.decode(Int.self, forKey: .pixelWidth)
        pixelHeight = try container.decode(Int.self, forKey: .pixelHeight)
        kind = try container.decodeIfPresent(PreviewMediaKind.self, forKey: .kind) ?? .image
        duration = try container.decodeIfPresent(Double.self, forKey: .duration)
        cloudURL = try container.decodeIfPresent(String.self, forKey: .cloudURL)
        hasEdits = try container.decodeIfPresent(Bool.self, forKey: .hasEdits) ?? false
        recordingSessionPath = try container.decodeIfPresent(String.self, forKey: .recordingSessionPath)
        displayName = try container.decodeIfPresent(String.self, forKey: .displayName)
        source = try container.decodeIfPresent(CaptureSource.self, forKey: .source)
        pointer = try? container.decodeIfPresent(CapturedPointer.self, forKey: .pointer)
    }

    init(
        id: UUID,
        createdAt: Date,
        updatedAt: Date,
        fileName: String,
        pixelWidth: Int,
        pixelHeight: Int,
        kind: PreviewMediaKind = .image,
        duration: Double? = nil,
        cloudURL: String? = nil,
        hasEdits: Bool = false,
        recordingSessionPath: String? = nil,
        displayName: String? = nil,
        source: CaptureSource? = nil,
        pointer: CapturedPointer? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.fileName = fileName
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.kind = kind
        self.duration = duration
        self.cloudURL = cloudURL
        self.hasEdits = hasEdits
        self.recordingSessionPath = recordingSessionPath
        self.displayName = displayName
        self.source = source
        self.pointer = pointer
    }
}

@MainActor
@Observable
final class ScreenshotHistoryStore {
    static let shared = ScreenshotHistoryStore()

    nonisolated static var applicationSupportDirectory: URL {
        let baseURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return baseURL.appendingPathComponent("Screendrop", isDirectory: true)
    }

    nonisolated static var historyDirectory: URL {
        applicationSupportDirectory.appendingPathComponent("History", isDirectory: true)
    }

    private nonisolated static var metadataURL: URL {
        applicationSupportDirectory.appendingPathComponent("history.json")
    }

    /// Older editors treat an unreadable sidecar as a cleared edit and restore the base on
    /// Done or Upload. Keep both files out of their namespace once a project embeds images.
    private struct EditFiles {
        let base: URL
        let document: URL

        init(_ url: URL, layered: Bool) {
            if layered {
                base = url.appendingPathExtension("screendrop-base")
                document = url.appendingPathExtension("layers.screendrop")
            } else {
                let stem = url.deletingPathExtension().appendingPathExtension("base")
                base = url.pathExtension.isEmpty ? stem : stem.appendingPathExtension(url.pathExtension)
                document = url.appendingPathExtension("screendrop")
            }
        }

        var exists: Bool { FileManager.default.fileExists(atPath: document.path) }
        var urls: [URL] { [base, document] }

        static func all(for url: URL) -> [URL] {
            EditFiles(url, layered: false).urls + EditFiles(url, layered: true).urls
        }
    }

    private static func editFiles(for url: URL) -> EditFiles {
        let layered = EditFiles(url, layered: true)
        return layered.exists ? layered : EditFiles(url, layered: false)
    }

    static func baseImageURL(for displayURL: URL) -> URL {
        editFiles(for: displayURL).base
    }

    func loadEditDocument(for displayURL: URL) throws -> AnnotationDocument? {
        let legacy = EditFiles(displayURL, layered: false)
        let layered = EditFiles(displayURL, layered: true)
        let files = layered.exists ? layered : legacy
        guard files.exists else { return nil }
        // If an older app edited the flattened copy too, neither history can silently win.
        guard !(layered.exists && legacy.exists) else {
            throw CocoaError(.fileReadUnknown, userInfo: [
                NSLocalizedDescriptionKey: "Two versions of this edit exist. Both have been preserved. Open a copy of the displayed screenshot to edit it."
            ])
        }
        let data = try Data(contentsOf: files.document)
        let document = try JSONDecoder().decode(AnnotationDocument.self, from: data)
        guard document.version <= AnnotationDocument.currentVersion,
              document.version < 2 || FileManager.default.fileExists(atPath: files.base.path) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return document
    }

    func hasEditDocument(for displayURL: URL) -> Bool {
        Self.editFiles(for: displayURL).exists
    }

    private(set) var items: [ScreenshotHistoryItem] = []

    var recentItems: [ScreenshotHistoryItem] {
        Array(items.prefix(5))
    }

    /// Bumped by every mutation (each one ends in `saveMetadata`). A background
    /// reload that began before a mutation must not overwrite it.
    private var mutationGeneration = 0
    private var reloadTask: Task<Void, Never>?

    private init() {
        // Callers expect the history to be ready as soon as the store exists.
        items = Self.readItems()
    }

    @discardableResult
    func importScreenshot(from sourceURL: URL, source: CaptureSource? = nil, pointer: CapturedPointer? = nil) -> URL {
        do {
            try FileManager.default.createDirectory(at: Self.historyDirectory, withIntermediateDirectories: true)
            let destinationURL = uniqueHistoryURL(for: sourceURL, source: source)

            if sourceURL != destinationURL {
                if FileManager.default.fileExists(atPath: destinationURL.path) {
                    try FileManager.default.removeItem(at: destinationURL)
                }
                try FileManager.default.copyItem(at: sourceURL, to: destinationURL)
            }

            let imageSize = ScreenshotImageLoader.imageSize(at: destinationURL) ?? .zero
            let item = ScreenshotHistoryItem(
                id: UUID(),
                createdAt: Date(),
                updatedAt: Date(),
                fileName: destinationURL.lastPathComponent,
                pixelWidth: Int(imageSize.width),
                pixelHeight: Int(imageSize.height),
                source: source,
                pointer: pointer
            )
            items.insert(item, at: 0)
            saveMetadata()
            return destinationURL
        } catch {
            print("Failed to import screenshot into history: \(error)")
            return sourceURL
        }
    }

    /// Adds a Studio recording to history without copying its potentially huge
    /// screen master. History owns the package and reopens the complete project
    /// (camera, event sidecar, and project edits), not a detached movie.
    @discardableResult
    func importRecordingSession(_ session: RecordingSession) async -> URL {
        let standardizedPath = session.directoryURL.standardizedFileURL.path
        if let existing = items.first(where: { $0.recordingSessionPath == standardizedPath }) {
            return existing.url
        }
        guard RecordingSession.isSessionDirectory(session.directoryURL) else {
            return session.screenURL
        }

        // The recorder has already persisted this metadata before invoking
        // the completion handler. Prefer it so the preview/editor can appear
        // immediately instead of opening the movie with AVFoundation again.
        let manifest = session.loadCaptureManifest()
        let metadata: (width: Int, height: Int, duration: Double?)
        if let manifest,
           manifest.pixelWidth > 0,
           manifest.pixelHeight > 0,
           manifest.duration > 0 {
            metadata = (
                width: manifest.pixelWidth,
                height: manifest.pixelHeight,
                duration: manifest.duration
            )
        } else {
            metadata = await videoMetadata(at: session.screenURL)
        }
        let displayName = session.directoryURL
            .deletingPathExtension()
            .lastPathComponent
            .appending(".\(VideoExportContainer.default.fileExtension)")
        let item = ScreenshotHistoryItem(
            id: UUID(),
            createdAt: manifest?.createdAt ?? Date(),
            updatedAt: Date(),
            fileName: displayName,
            pixelWidth: metadata.width,
            pixelHeight: metadata.height,
            kind: .video,
            duration: metadata.duration,
            recordingSessionPath: standardizedPath
        )
        items.insert(item, at: 0)
        saveMetadata()
        return session.deliverableURL
    }

    /// Non-destructive annotation commit.
    ///
    /// - Preserves the untouched base image (lazily, on first edit) so future
    ///   edits always re-render from the original pixels.
    /// - Overwrites the display image with the freshly rendered composite.
    /// - Writes the editable `.screendrop` sidecar document so the annotations
    ///   can be re-opened and edited later.
    @discardableResult
    func commitAnnotations(
        displayURL: URL,
        baseURL: URL,
        renderedURL: URL,
        document: AnnotationDocument
    ) throws -> URL {
        guard isHistoryURL(displayURL) else {
            let imported = importScreenshot(from: baseURL)
            guard isHistoryURL(imported) else { throw CocoaError(.fileWriteUnknown) }
            return try commitAnnotations(displayURL: imported, baseURL: baseURL,
                                         renderedURL: renderedURL, document: document)
        }
        let previous = Self.editFiles(for: displayURL)
        let files = document.shapes.contains(where: { $0.isImage })
            ? EditFiles(displayURL, layered: true) : previous
        let baseDestination = files.base
        var replacements: [(source: URL, destination: URL)] = []
        if baseURL.standardizedFileURL != baseDestination.standardizedFileURL {
            if baseURL.standardizedFileURL != displayURL.standardizedFileURL
                || !FileManager.default.fileExists(atPath: baseDestination.path) {
                replacements.append((baseURL, baseDestination))
            }
        }
        var document = document
        document.baseImageFileName = baseDestination.lastPathComponent
        let documentData = try JSONEncoder().encode(document)
        let temporaryDocument = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try documentData.write(to: temporaryDocument, options: .atomic)
        defer { try? FileManager.default.removeItem(at: temporaryDocument) }
        replacements.append((renderedURL, displayURL))
        replacements.append((temporaryDocument, files.document))
        // Stage the base before retiring the old pair, in the same recoverable transaction.
        let obsolete = previous.exists && previous.document != files.document ? previous.urls : []
        try ScreenshotEditFileTransaction.apply(replacements: replacements, removing: obsolete)

        if let index = items.firstIndex(where: { $0.fileName == displayURL.lastPathComponent }) {
            let imageSize = ScreenshotImageLoader.imageSize(at: displayURL) ?? .zero
            items[index].updatedAt = Date()
            items[index].pixelWidth = Int(imageSize.width)
            items[index].pixelHeight = Int(imageSize.height)
            items[index].hasEdits = true
            saveMetadata()
        }
        return displayURL
    }

    /// Restores the base and removes the editable files as one recoverable save.
    @discardableResult
    func removeAnnotations(displayURL: URL) throws -> URL {
        guard isHistoryURL(displayURL) else { return displayURL }
        let baseDestination = Self.baseImageURL(for: displayURL)
        let documentURL = Self.editFiles(for: displayURL).document
        // Missing base pixels are a failed restore, not a successful clear.
        guard FileManager.default.fileExists(atPath: baseDestination.path) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        try ScreenshotEditFileTransaction.apply(
            replacements: [(baseDestination, displayURL)],
            removing: [baseDestination, documentURL]
        )
        if let index = items.firstIndex(where: { $0.fileName == displayURL.lastPathComponent }) {
            let imageSize = ScreenshotImageLoader.imageSize(at: displayURL) ?? .zero
            items[index].updatedAt = Date()
            items[index].pixelWidth = Int(imageSize.width)
            items[index].pixelHeight = Int(imageSize.height)
            items[index].hasEdits = false
            saveMetadata()
        }
        return displayURL
    }

    func delete(_ item: ScreenshotHistoryItem) {
        let auxiliaryURLs: [URL]
        if let recordingSession = item.recordingSession {
            auxiliaryURLs = [recordingSession.directoryURL]
        } else {
            auxiliaryURLs = [item.url] + EditFiles.all(for: item.url)
        }

        for url in auxiliaryURLs where FileManager.default.fileExists(atPath: url.path) {
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                print("Failed to delete history file: \(error)")
            }
        }

        // Checked via the stored path, not `recordingSession`: the package
        // has already been removed by this point, so the lookup would fail.
        let wasRecordingProject = item.recordingSessionPath != nil
        items.removeAll { $0.id == item.id }
        saveMetadata()
        if wasRecordingProject {
            // The package is gone, so the Projects browser must stop listing it.
            RecordingProjectStore.shared.reload()
        }
    }

    /// Drops the History row for a recording project. The package itself is
    /// owned by `RecordingProjectStore`, which calls this so a deleted
    /// project can't linger in History as a dead entry.
    func deleteRecordingSession(_ session: RecordingSession) {
        let standardizedPath = session.directoryURL.standardizedFileURL.path
        guard items.contains(where: { $0.recordingSessionPath == standardizedPath }) else {
            return
        }
        items.removeAll { $0.recordingSessionPath == standardizedPath }
        saveMetadata()
    }

    @discardableResult
    func delete(url: URL) -> Bool {
        let standardizedURL = url.standardizedFileURL
        guard let item = items.first(where: { $0.url.standardizedFileURL == standardizedURL }) else {
            return false
        }

        delete(item)
        return true
    }

    /// Where the pointer was when the screenshot at `url` was taken.
    func capturedPointer(for url: URL) -> CapturedPointer? {
        let standardized = url.standardizedFileURL
        return items.first(where: { $0.url.standardizedFileURL == standardized })?.pointer
    }

    func setCloudURL(for fileURL: URL, cloudURL: String) {
        let standardized = fileURL.standardizedFileURL
        guard let index = items.firstIndex(where: { $0.url.standardizedFileURL == standardized }) else {
            return
        }
        items[index].cloudURL = cloudURL
        items[index].updatedAt = Date()
        saveMetadata()
    }

    /// Resolves a flattened recording URL back to its non-destructive project
    /// package. Every editor entry point uses this so overlay cards, History,
    /// and after-capture actions cannot accidentally open different editors.
    func editorURL(for mediaURL: URL) -> URL {
        let standardizedURL = mediaURL.standardizedFileURL
        return items.first(where: { $0.url.standardizedFileURL == standardizedURL })?.editorURL
            ?? mediaURL
    }

    /// Re-reads history.json and prunes rows whose files are gone. The disk work
    /// runs off the main actor; `items` keeps showing the current rows until the
    /// result is ready, and a result computed before a later mutation is dropped.
    func reload() {
        reloadTask?.cancel()
        let generation = mutationGeneration
        reloadTask = Task { [weak self] in
            let loaded = await Task.detached(priority: .userInitiated) {
                Self.readItems()
            }.value
            guard let self, !Task.isCancelled, generation == mutationGeneration else { return }
            if loaded != items { items = loaded }
        }
    }

    /// Copies a screenshot into a new History row named `name`, with its
    /// untouched base image and editable sidecar, so the copy reopens with
    /// the same annotations. It keeps the original's date, so it sits beside
    /// it in the Library. Returns the new row's ID.
    func duplicate(id: UUID, name: String) throws -> UUID {
        guard let original = items.first(where: { $0.id == id }), original.recordingSessionPath == nil else {
            throw CocoaError(.fileNoSuchFile)
        }
        let sourceURL = original.url
        let ext = sourceURL.pathExtension
        let stem = sourceURL.deletingPathExtension().lastPathComponent
        let fileManager = FileManager.default
        var destination: URL?
        for index in 1...10_000 {
            let candidateStem = index == 1 ? "\(stem) copy" : "\(stem) copy \(index)"
            let candidate = Self.historyDirectory.appendingPathComponent(candidateStem)
                .appendingPathExtension(ext)
            let parts = [candidate] + EditFiles.all(for: candidate)
            if !parts.contains(where: { fileManager.fileExists(atPath: $0.path) }) {
                destination = candidate
                break
            }
        }
        guard let destination else { throw CocoaError(.fileWriteFileExists) }

        var written: [URL] = []
        do {
            try fileManager.copyItem(at: sourceURL, to: destination)
            written.append(destination)
            let sourceBase = Self.baseImageURL(for: sourceURL)
            let files = EditFiles(destination, layered: EditFiles(sourceURL, layered: true).exists)
            let destinationBase = files.base
            if fileManager.fileExists(atPath: sourceBase.path) {
                try fileManager.copyItem(at: sourceBase, to: destinationBase)
                written.append(destinationBase)
            }
            // The sidecar names its base image, so the copy's must name the
            // copied one rather than the original's.
            if var document = try loadEditDocument(for: sourceURL) {
                document.baseImageFileName = destinationBase.lastPathComponent
                let documentURL = files.document
                try JSONEncoder().encode(document).write(to: documentURL, options: .atomic)
                written.append(documentURL)
            }
        } catch {
            for url in written { try? fileManager.removeItem(at: url) }
            throw error
        }

        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let copy = ScreenshotHistoryItem(
            id: UUID(),
            createdAt: original.createdAt,
            updatedAt: Date(),
            fileName: destination.lastPathComponent,
            pixelWidth: original.pixelWidth,
            pixelHeight: original.pixelHeight,
            kind: original.kind,
            duration: original.duration,
            hasEdits: hasEditDocument(for: destination),
            displayName: trimmed.isEmpty ? nil : trimmed,
            source: original.source
        )
        let index = items.firstIndex(where: { $0.id == id }) ?? 0
        items.insert(copy, at: index)
        saveMetadata()
        return copy.id
    }

    func rename(id: UUID, to name: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        items[index].displayName = trimmed.isEmpty ? nil : trimmed
        items[index].updatedAt = Date()
        saveMetadata()
    }

    /// Called only after Library has successfully moved the owned files to Trash.
    func removeTrashedItems(ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        items.removeAll { ids.contains($0.id) }
        saveMetadata()
    }

    func setLibraryCloudURL(id: UUID, cloudURL: String?) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].cloudURL = cloudURL
        items[index].updatedAt = Date()
        saveMetadata()
    }

    /// Decodes one history row without letting a damaged row fail the rest.
    private nonisolated struct LossyItem: Decodable {
        let item: ScreenshotHistoryItem?
        init(from decoder: any Decoder) throws {
            item = try? ScreenshotHistoryItem(from: decoder)
        }
    }

    private nonisolated static func readItems() -> [ScreenshotHistoryItem] {
        guard let data = try? Data(contentsOf: Self.metadataURL) else {
            return []
        }
        guard let rows = try? JSONDecoder().decode([LossyItem].self, from: data) else {
            keepUnreadableMetadata()
            return []
        }
        let decoded = rows.compactMap(\.item)
        if decoded.count != rows.count { keepUnreadableMetadata() }

        return decoded
            .filter { FileManager.default.fileExists(atPath: $0.url.path) }
            .sorted { $0.createdAt > $1.createdAt }
    }

    /// The next save rewrites history.json, so a file that could not be read
    /// (fully or in part) is copied aside first rather than lost.
    private nonisolated static func keepUnreadableMetadata() {
        let backupURL = Self.metadataURL.appendingPathExtension("corrupt")
        try? FileManager.default.removeItem(at: backupURL)
        try? FileManager.default.copyItem(at: Self.metadataURL, to: backupURL)
    }

    private func saveMetadata() {
        mutationGeneration += 1
        do {
            try FileManager.default.createDirectory(at: Self.applicationSupportDirectory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(items)
            try data.write(to: Self.metadataURL, options: .atomic)
        } catch {
            print("Failed to save screenshot history: \(error)")
        }
    }

    private func uniqueHistoryURL(for sourceURL: URL, source: CaptureSource? = nil) -> URL {
        let pathExtension = sourceURL.pathExtension.isEmpty ? "png" : sourceURL.pathExtension
        let fileName = ScreenshotFileNaming.fileName(source: source, extension: pathExtension)
        let initialURL = Self.historyDirectory.appendingPathComponent(fileName)

        guard FileManager.default.fileExists(atPath: initialURL.path) else {
            return initialURL
        }

        let baseName = initialURL.deletingPathExtension().lastPathComponent
        for index in 1...10_000 {
            let candidateURL = Self.historyDirectory
                .appendingPathComponent("\(baseName)-\(index)")
                .appendingPathExtension(pathExtension)
            if !FileManager.default.fileExists(atPath: candidateURL.path) {
                return candidateURL
            }
        }

        return Self.historyDirectory
            .appendingPathComponent("Screendrop_\(UUID().uuidString)")
            .appendingPathExtension(pathExtension)
    }

    private func videoMetadata(at url: URL) async -> (width: Int, height: Int, duration: Double?) {
        let asset = AVURLAsset(url: url)
        var width = 0
        var height = 0
        var duration: Double?

        if let track = try? await asset.loadTracks(withMediaType: .video).first {
            let size = try? await track.load(.naturalSize)
            let transform = try? await track.load(.preferredTransform)
            if let size, let transform {
                let transformed = size.applying(transform)
                width = Int(abs(transformed.width))
                height = Int(abs(transformed.height))
            } else if let size {
                width = Int(size.width)
                height = Int(size.height)
            }
        }

        if let loadedDuration = try? await asset.load(.duration) {
            let seconds = CMTimeGetSeconds(loadedDuration)
            if seconds.isFinite, seconds > 0 {
                duration = seconds
            }
        }
        return (width, height, duration)
    }

    private func isHistoryURL(_ url: URL) -> Bool {
        url.standardizedFileURL.path.hasPrefix(Self.historyDirectory.standardizedFileURL.path + "/")
    }

}
