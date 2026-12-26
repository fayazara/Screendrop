//
//  ScreenshotHistoryFile.swift
//  Screendrop
//
//  history.json on disk. The whole file is rewritten on every change, which
//  takes tens of milliseconds once there are thousands of captures, so reads
//  and writes happen on one background queue: they stay in order, and a burst
//  of changes is written once.
//

import Foundation
import os

nonisolated final class ScreenshotHistoryFile: Sendable {
    private static let logger = Logger(subsystem: "com.fayazahmed.Screendrop", category: "History")

    let url: URL
    private let queue = DispatchQueue(label: "com.fayazahmed.Screendrop.history", qos: .userInitiated)
    /// The newest rows waiting to be written.
    private let pending = OSAllocatedUnfairLock<[ScreenshotHistoryItem]?>(initialState: nil)

    init(url: URL) {
        self.url = url
    }

    func save(_ items: [ScreenshotHistoryItem]) {
        let isScheduled = pending.withLock { pending in
            defer { pending = items }
            return pending != nil
        }
        guard !isScheduled else { return }
        queue.async { [self] in writePending() }
    }

    /// Returns once everything saved so far is on disk. For quitting.
    func flush() {
        queue.sync { writePending() }
    }

    /// The rows on disk whose files still exist, newest first. Nil when there
    /// is a file but it can't be read, which is not the same as no history.
    func load() -> [ScreenshotHistoryItem]? {
        queue.sync { readRows() }
    }

    func load() async -> [ScreenshotHistoryItem]? {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: readRows()) }
        }
    }

    // MARK: On the queue

    private func writePending() {
        let items = pending.withLock { pending in
            defer { pending = nil }
            return pending
        }
        guard let items else { return }
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try JSONEncoder().encode(items).write(to: url, options: .atomic)
        } catch {
            Self.logger.error("Couldn't save the capture history: \(error)")
        }
    }

    /// Decodes one row without letting a damaged one fail the rest.
    private struct LossyItem: Decodable {
        let item: ScreenshotHistoryItem?
        init(from decoder: any Decoder) throws {
            item = try? ScreenshotHistoryItem(from: decoder)
        }
    }

    private func readRows() -> [ScreenshotHistoryItem]? {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let rows: [LossyItem]
        do {
            rows = try JSONDecoder().decode([LossyItem].self, from: Data(contentsOf: url))
        } catch {
            Self.logger.error("Couldn't read the capture history: \(error)")
            keepUnreadableCopy()
            return nil
        }
        let decoded = rows.compactMap(\.item)
        if decoded.count != rows.count { keepUnreadableCopy() }
        return decoded
            .filter { FileManager.default.fileExists(atPath: $0.url.path) }
            .sorted { $0.createdAt > $1.createdAt }
    }

    /// The next save rewrites the file, so one that could not be read (fully
    /// or in part) is kept aside first rather than lost.
    private func keepUnreadableCopy() {
        let backup = url.appendingPathExtension("corrupt")
        try? FileManager.default.removeItem(at: backup)
        do {
            try FileManager.default.copyItem(at: url, to: backup)
        } catch {
            // Bytes that can't be read can't be copied, but can be moved.
            try? FileManager.default.moveItem(at: url, to: backup)
        }
    }
}
