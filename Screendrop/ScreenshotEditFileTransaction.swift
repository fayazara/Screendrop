import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Stage every file before changing the editable screenshot. Keep backups until
/// the image, base, and document have all been installed successfully.
nonisolated enum ScreenshotEditFileTransaction {
    /// A migration keeps the complete new set until the last legacy file is retired. Replaying
    /// the same replacements is safe even if the process stopped during an earlier recovery.
    static func recover(journal: URL, destinations: [URL], removing: [URL]) throws {
        let manager = FileManager.default
        guard manager.fileExists(atPath: journal.path) else { return }
        guard try manager.attributesOfItem(atPath: journal.path)[.type] as? FileAttributeType == .typeDirectory else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let ready = journal.appendingPathComponent("ready")
        if manager.fileExists(atPath: ready.path) {
            let sources = destinations.indices.map { journal.appendingPathComponent("new-\($0)") }
            for source in sources {
                guard try manager.attributesOfItem(atPath: source.path)[.type] as? FileAttributeType == .typeRegular else {
                    throw CocoaError(.fileReadCorruptFile)
                }
            }
            for (source, destination) in zip(sources, destinations) {
                try publish(source, at: destination)
            }
            for url in removing where manager.fileExists(atPath: url.path) {
                try manager.removeItem(at: url)
            }
            try manager.removeItem(at: ready)
        }
        // No marker means either staging hadn't finished or publication already completed.
        try manager.removeItem(at: journal)
    }

    private static func publish(_ source: URL, at destination: URL) throws {
        let copy = source.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try FileManager.default.copyItem(at: source, to: copy)
        try install(copy, at: destination)
    }

    static func apply(
        replacements: [(source: URL, destination: URL)], removing: [URL] = [], journal: URL? = nil
    ) throws {
        let manager = FileManager.default
        guard let directory = (replacements.first?.destination ?? removing.first)?.deletingLastPathComponent() else { return }
        let staging = journal ?? directory.appendingPathComponent(".screendrop-save-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        var keepBackup = false
        defer { if !keepBackup { try? manager.removeItem(at: staging) } }

        let destinations = replacements.map(\.destination) + removing
        var backups: [URL: URL] = [:]
        var staged: [URL] = []
        for (index, replacement) in replacements.enumerated() {
            let copy = staging.appendingPathComponent("new-\(index)")
            try manager.copyItem(at: replacement.source, to: copy)
            staged.append(copy)
        }
        for (index, destination) in destinations.enumerated() where manager.fileExists(atPath: destination.path) {
            let backup = staging.appendingPathComponent("original-\(index)")
            try manager.copyItem(at: destination, to: backup)
            backups[destination] = backup
        }

        let ready = staging.appendingPathComponent("ready")
        if journal != nil { try Data().write(to: ready, options: .atomic) }
        var attempted: [URL] = []
        do {
            for (index, replacement) in replacements.enumerated() {
                attempted.append(replacement.destination)
                if journal != nil {
                    try publish(staged[index], at: replacement.destination)
                } else {
                    try install(staged[index], at: replacement.destination)
                }
            }
            for destination in removing where manager.fileExists(atPath: destination.path) {
                attempted.append(destination)
                try manager.removeItem(at: destination)
            }
            if journal != nil { try manager.removeItem(at: ready) }
        } catch {
            let saveError = error
            for destination in attempted.reversed() {
                do {
                    if let backup = backups[destination] {
                        try install(backup, at: destination)
                    } else if manager.fileExists(atPath: destination.path) {
                        try manager.removeItem(at: destination)
                    }
                } catch {
                    keepBackup = true
                }
            }
            if journal != nil, !keepBackup {
                do { try manager.removeItem(at: ready) } catch { keepBackup = true }
            }
            if keepBackup {
                throw NSError(domain: "Screendrop.ScreenshotSave", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "The screenshot could not be saved or fully restored. Recovery files are kept at \(staging.path).",
                    NSUnderlyingErrorKey: saveError
                ])
            }
            throw saveError
        }
    }

    private static func install(_ source: URL, at destination: URL) throws {
        // Staging is on the destination volume. Publish each file with a single atomic
        // rename, including when recovery repeats an already completed replacement.
        try source.withUnsafeFileSystemRepresentation { from in
            try destination.withUnsafeFileSystemRepresentation { to in
                guard let from, let to else { throw CocoaError(.fileWriteInvalidFileName) }
                guard rename(from, to) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            }
        }
    }
}
