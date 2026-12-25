//
//  CloudUploader.swift
//  Screendrop
//
//  Uploads screenshots to R2 via the Screendrop Cloud worker.
//
//  Flow:
//  1. PUT /api/upload for small files, multipart requests for large files
//  2. Worker streams the body or parts directly to R2 via binding
//  3. Worker creates the D1 metadata row, returns the shareable short URL
//
//  The user only needs a worker URL and upload token - no S3 credentials.
//

import AppKit
import AVFoundation
@preconcurrency import CoreMedia
import ImageIO
import UniformTypeIdentifiers

struct CloudUploadResult: Sendable {
    let id: String
    let url: String
    let filename: String
    let size: Int
}

@MainActor
@Observable
final class CloudUploader: NSObject {
    static let shared = CloudUploader()

    /// Upload progress keyed by preview item ID.
    private(set) var uploadProgress: [UUID: Double] = [:]

    /// Set of item IDs currently uploading.
    private(set) var uploadingItems: Set<UUID> = []

    /// Completed upload URLs keyed by preview item ID.
    private(set) var uploadedURLs: [UUID: String] = [:]

    /// Set of item IDs whose upload failed (cleared after shake animation).
    private(set) var failedItemIDs: Set<UUID> = []

    /// Active upload tasks keyed by item ID (for cancellation).
    private var activeTasks: [UUID: Task<CloudUploadResult, any Error>] = [:]

    private override init() {
        super.init()
    }

    var isConfigured: Bool {
        CloudCredentialStore.shared.isConfigured
    }

    func upload(
        itemID: UUID,
        fileURL: URL,
        title: String? = nil,
        socialEnabled: Bool = true
    ) async throws -> CloudUploadResult {
        guard isConfigured else {
            throw CloudUploadError.notConfigured
        }

        // The Dock mirrors the whole span - the deliverable render (when
        // one is needed) plus the upload itself.
        let dockProgressID = DockExportProgressCoordinator.shared.start()
        defer { DockExportProgressCoordinator.shared.finish(dockProgressID) }

        // One task from render to response, so a cancel at any point stops
        // whatever is running.
        activeTasks[itemID]?.cancel()
        let task = Task {
            try await render(fileURL, thenUploadAs: itemID, title: title,
                             socialEnabled: socialEnabled, dockProgressID: dockProgressID)
        }
        activeTasks[itemID] = task
        failedItemIDs.remove(itemID)
        uploadingItems.insert(itemID)
        uploadProgress[itemID] = 0

        let outcome = await withTaskCancellationHandler {
            await task.result
        } onCancel: {
            task.cancel()
        }

        // Unless it was cancelled, or another upload of the item took over.
        let isCurrent = activeTasks[itemID] == task
        if isCurrent {
            activeTasks.removeValue(forKey: itemID)
            uploadingItems.remove(itemID)
            uploadProgress.removeValue(forKey: itemID)
        }
        switch outcome {
        case .success(let result):
            uploadedURLs[itemID] = result.url
            return result
        case .failure(let error):
            // The network and the renderer each have their own word for it.
            if task.isCancelled { throw CancellationError() }
            if isCurrent { failedItemIDs.insert(itemID) }
            throw error
        }
    }

    private func render(
        _ fileURL: URL,
        thenUploadAs itemID: UUID,
        title: String?,
        socialEnabled: Bool,
        dockProgressID: UUID
    ) async throws -> CloudUploadResult {
        // A session recording must upload what the user sees, not the raw
        // screen master: render the saved project into the flattened
        // deliverable first (cached until the edits change).
        var fileURL = fileURL
        let sessionDirectory = fileURL.deletingLastPathComponent()
        if RecordingSession.isSessionDirectory(sessionDirectory) {
            fileURL = try await RecordingSessionRenderer.ensureDeliverable(
                for: RecordingSession(directoryURL: sessionDirectory)
            )
        }
        let historyItem = ScreenshotHistoryStore.shared.item(for: fileURL)
        let session = historyItem?.recordingSession ?? RecordingDeliverable.session(for: fileURL)
        let snapshot = try await UploadSnapshot.make(of: fileURL, session: session)
        let creds = CloudCredentialStore.shared.snapshot()
        do {
            try Task.checkCancellation()
            let media = await Self.mediaInfo(at: snapshot.fileURL)
            let result = try await Self.streamUpload(
                fileURL: snapshot.fileURL,
                filename: fileURL.lastPathComponent,
                contentType: media.contentType,
                mediaType: media.isVideo ? "video" : "image",
                width: media.size.map { Int($0.width) },
                height: media.size.map { Int($0.height) },
                duration: media.duration,
                title: title,
                socialEnabled: socialEnabled,
                creds: creds,
                progress: { fraction in
                    Task { @MainActor in
                        let uploader = CloudUploader.shared
                        guard uploader.uploadingItems.contains(itemID) else { return }
                        uploader.uploadProgress[itemID] = fraction
                        DockExportProgressCoordinator.shared.update(dockProgressID, progress: fraction)
                    }
                }
            )
            if media.isVideo {
                // Ships the share-page extras (poster, title, transcript)
                // after the video itself is up. Best-effort and detached:
                // the share link is already usable, sidecars enrich the page
                // when they land.
                let createdAt = historyItem?.createdAt ?? Date()
                Task.detached(priority: .utility) {
                    await CloudSidecarUploader.uploadVideoSidecars(
                        uploadID: result.id,
                        video: snapshot,
                        createdAt: createdAt,
                        customTitle: title,
                        creds: creds
                    )
                    snapshot.remove()
                }
            } else {
                snapshot.remove()
            }
            return result
        } catch {
            snapshot.remove()
            throw error
        }
    }

    func cancelUpload(for itemID: UUID) {
        activeTasks[itemID]?.cancel()
        activeTasks.removeValue(forKey: itemID)
        uploadingItems.remove(itemID)
        uploadProgress.removeValue(forKey: itemID)
    }

    func clearUploadState(for itemID: UUID) {
        uploadingItems.remove(itemID)
        uploadProgress.removeValue(forKey: itemID)
        uploadedURLs.removeValue(forKey: itemID)
        failedItemIDs.remove(itemID)
    }

    func clearFailed(for itemID: UUID) {
        failedItemIDs.remove(itemID)
    }

    // MARK: - Delete

    /// Deletes an upload from the cloud entirely: R2 files (main file, poster,
    /// transcript, storyboard) plus its D1 row and comments/likes/view events.
    /// Irreversible - the share link 404s immediately after.
    func deleteFromCloud(uploadID: String) async throws {
        let creds = CloudCredentialStore.shared.snapshot()
        guard creds.isConfigured else {
            throw CloudUploadError.notConfigured
        }
        try await Self.performDelete(uploadID: uploadID, creds: creds)
    }

    nonisolated private static func performDelete(uploadID: String, creds: CloudCredentials) async throws {
        let workerBase = normalizeWorkerURL(creds.workerURL)
        let token = creds.uploadToken.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let url = URL(string: "\(workerBase)/api/upload/\(uploadID)") else {
            throw CloudUploadError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        request.timeoutInterval = 30
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let (responseData, response) = try await URLSession.shared.data(for: request)

        guard let http = response as? HTTPURLResponse else {
            throw CloudUploadError.invalidResponse
        }

        guard http.statusCode == 200 else {
            let body = String(data: responseData, encoding: .utf8) ?? ""
            throw CloudUploadError.serverError(http.statusCode, body)
        }
    }

    // MARK: - Streaming Upload

    /// Uses PUT /api/upload for small files and bounded multipart requests for large files.
    /// Metadata (filename, dimensions, etc.) is passed via headers so the
    /// Worker can stream the body directly to R2 without buffering.
    /// `@concurrent`, so reading the file stays off the main actor.
    @concurrent
    nonisolated private static func streamUpload(
        fileURL: URL,
        filename: String,
        contentType: String,
        mediaType: String,
        width: Int?,
        height: Int?,
        duration: Double?,
        title: String?,
        socialEnabled: Bool,
        creds: CloudCredentials,
        progress: (@Sendable (Double) -> Void)?
    ) async throws -> CloudUploadResult {
        let workerBase = normalizeWorkerURL(creds.workerURL)
        let token = creds.uploadToken.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let url = URL(string: "\(workerBase)/api/upload") else {
            throw CloudUploadError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.timeoutInterval = 300
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        let headerFilename = headerSafeFilename(filename)
        request.setValue(headerFilename, forHTTPHeaderField: "X-Filename")
        request.setValue(mediaType, forHTTPHeaderField: "X-Media-Type")

        if let width { request.setValue(String(width), forHTTPHeaderField: "X-Width") }
        if let height { request.setValue(String(height), forHTTPHeaderField: "X-Height") }
        if let duration { request.setValue(String(duration), forHTTPHeaderField: "X-Duration") }
        // The title header is percent-encoded and keeps any characters, so a
        // file whose name had to be rewritten for X-Filename still shows its
        // own name on the share page.
        let title = title ?? (headerFilename == filename ? nil : (filename as NSString).deletingPathExtension)
        if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let encoded = title.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? title
            request.setValue(encoded, forHTTPHeaderField: "X-Title")
        }
        request.setValue(socialEnabled ? "true" : "false", forHTTPHeaderField: "X-Social-Enabled")

        let progressDelegate = UploadProgressDelegate { sent, expected in
            guard expected > 0 else { return }
            progress?(min(1, Double(sent) / Double(expected)))
        }

        let responseData: Data
        let response: URLResponse
        let size = try fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        if size >= 90 * 1024 * 1024 {
            (responseData, response) = try await MultipartCloudUpload.upload(
                fileURL: fileURL, request: request, progress: progress
            )
        } else {
            let data = try Data(contentsOf: fileURL, options: .mappedIfSafe)
            (responseData, response) = try await URLSession.shared.upload(
                for: request, from: data, delegate: progressDelegate
            )
        }

        guard let http = response as? HTTPURLResponse else {
            throw CloudUploadError.invalidResponse
        }

        guard http.statusCode == 201 else {
            let body = String(data: responseData, encoding: .utf8) ?? ""
            throw CloudUploadError.serverError(http.statusCode, body)
        }

        let json = try JSONSerialization.jsonObject(with: responseData) as? [String: Any]
        guard let id = json?["id"] as? String,
              let shareURL = json?["url"] as? String,
              let name = json?["filename"] as? String,
              let fileSize = json?["size"] as? Int else {
            throw CloudUploadError.invalidResponse
        }

        progress?(1)
        return CloudUploadResult(id: id, url: shareURL, filename: name, size: fileSize)
    }

    // MARK: - Helpers

    /// HTTP header values travel as Latin-1, and URLSession silently sends an
    /// empty or truncated value for anything else: a Chinese file name arrives
    /// empty and the Worker rejects the upload, and macOS's narrow no-break
    /// space cuts a timestamped name short. Transliterate the name to ASCII,
    /// replace whatever is left with spaces, and keep the extension.
    nonisolated static func headerSafeFilename(_ filename: String) -> String {
        let name = filename as NSString
        let latin = name.deletingPathExtension
            .applyingTransform(.toLatin, reverse: false)?
            .applyingTransform(.stripDiacritics, reverse: false) ?? ""
        let printable = String(latin.unicodeScalars.map { scalar in
            (0x20...0x7E).contains(scalar.value) ? Character(scalar) : " "
        })
        let stem = printable.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let ext = name.pathExtension
        let safeExtension = ext.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } ? ext : ""
        let safeStem = stem.isEmpty ? "upload" : stem
        return safeExtension.isEmpty ? safeStem : "\(safeStem).\(safeExtension)"
    }

    nonisolated private static func normalizeWorkerURL(_ raw: String) -> String {
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return trimmed.lowercased().hasPrefix("http") ? trimmed : "https://\(trimmed)"
    }

    nonisolated private struct MediaInfo: Sendable {
        var contentType: String
        var isVideo: Bool { contentType.hasPrefix("video/") }
        var size: CGSize?
        var duration: Double?
    }

    @concurrent
    nonisolated private static func mediaInfo(at url: URL) async -> MediaInfo {
        var info = MediaInfo(contentType: contentType(of: url))
        guard info.isVideo else {
            info.size = imageSize(at: url)
            return info
        }
        let asset = AVURLAsset(url: url)
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let size = try? await track.load(.naturalSize) {
            let transform = (try? await track.load(.preferredTransform)) ?? .identity
            let shown = size.applying(transform)
            info.size = CGSize(width: abs(shown.width), height: abs(shown.height))
        }
        if let seconds = try? await asset.load(.duration).seconds, seconds.isFinite, seconds > 0 {
            info.duration = seconds
        }
        return info
    }

    nonisolated private static func contentType(of url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "png": "image/png"
        case "jpg", "jpeg": "image/jpeg"
        case "heic": "image/heic"
        case "gif": "image/gif"
        case "webp": "image/webp"
        case "mov": "video/quicktime"
        case "mp4", "m4v": "video/mp4"
        case "mkv": "video/x-matroska"
        case "webm": "video/webm"
        default: "application/octet-stream"
        }
    }

    nonisolated private static func imageSize(at url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else {
            return nil
        }
        return CGSize(width: width, height: height)
    }
}

// MARK: - Upload Snapshot

/// What is being uploaded, held still. An upload can take minutes; editing the
/// recording or the screenshot meanwhile must not change the file under it, or
/// give the share page the transcript of a different cut.
nonisolated struct UploadSnapshot: Sendable {
    let fileURL: URL
    /// The project the video shows, when it came from one.
    let document: RecordingEditDocument?
    /// Whether the video is the edited cut, rather than the raw recording
    /// whose clock the transcript is on.
    let isEditedCut: Bool

    private var directory: URL { fileURL.deletingLastPathComponent() }

    @concurrent
    static func make(of source: URL, session: RecordingSession?) async throws -> UploadSnapshot {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Screendrop/Uploads/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let copy = directory.appendingPathComponent(source.lastPathComponent)
        do {
            if let session, session.isFinalVideo(source) {
                let document = try session.snapshotFinalVideo(source, to: copy)
                return UploadSnapshot(fileURL: copy, document: document, isEditedCut: true)
            }
            try FileManager.default.copyItem(at: source, to: copy)
            return UploadSnapshot(fileURL: copy, document: session?.effectiveEditDocument(), isEditedCut: false)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}

// MARK: - Upload Progress Delegate

private final class UploadProgressDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    private let onProgress: @Sendable (Int64, Int64) -> Void

    init(onProgress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.onProgress = onProgress
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        onProgress(totalBytesSent, totalBytesExpectedToSend)
    }
}

// MARK: - Errors

enum CloudUploadError: LocalizedError {
    case notConfigured
    case invalidURL
    case serverError(Int, String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            "Cloud upload is not configured. Set your worker URL and upload token in Settings."
        case .invalidURL:
            "Invalid worker URL."
        case .serverError(let code, let body):
            "Server error (\(code)): \(body)"
        case .invalidResponse:
            "Invalid response from server."
        }
    }
}
