//
//  FileReplacement.swift
//  Screendrop
//
//  Writing over a file the user already has. The new file is made beside the
//  old one and swapped in only once it is complete, so a failed encode, a
//  full disk or a crash leaves the previous file as it was.
//

import Foundation

nonisolated enum FileReplacement {
    /// Has `write` produce a complete file at a staging URL, then moves it to
    /// `destination`, replacing whatever was there.
    static func write(to destination: URL, _ write: (URL) throws -> Void) throws {
        let staging = stagingURL(for: destination)
        defer { try? FileManager.default.removeItem(at: staging) }
        try write(staging)
        try install(staging, at: destination)
    }

    static func write(to destination: URL, _ write: @Sendable (URL) async throws -> Void) async throws {
        let staging = stagingURL(for: destination)
        defer { try? FileManager.default.removeItem(at: staging) }
        try await write(staging)
        try install(staging, at: destination)
    }

    static func copy(from source: URL, to destination: URL) throws {
        // Saving a file over itself is already done.
        guard source.standardizedFileURL != destination.standardizedFileURL else { return }
        try write(to: destination) { try FileManager.default.copyItem(at: source, to: $0) }
    }

    /// Putting a movie's index first makes AVFoundation rewrite the file, and
    /// it leaves the one it replaced beside it as `<name>.sb-…`: a second,
    /// full-size copy of every MP4 export. `url` has a unique name of ours,
    /// so anything called that is its leftover.
    static func removeWriterLeftovers(of url: URL) {
        let directory = url.deletingLastPathComponent()
        let prefix = url.lastPathComponent + ".sb-"
        for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        where name.hasPrefix(prefix) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    /// `name`, or `name 1`, `name 2`, … when that is taken.
    static func uniqueURL(for fileName: String, in directory: URL, separator: String = " ") -> URL {
        let original = directory.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: original.path) else { return original }

        let stem = original.deletingPathExtension().lastPathComponent
        let pathExtension = original.pathExtension
        func candidate(_ suffix: String) -> URL {
            let url = directory.appendingPathComponent(stem + separator + suffix)
            return pathExtension.isEmpty ? url : url.appendingPathExtension(pathExtension)
        }
        for index in 1...10_000 {
            let url = candidate("\(index)")
            if !FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return candidate(UUID().uuidString)
    }

    /// Hidden, in the same folder (so the swap is a rename), and with the
    /// destination's extension, which encoders and players go by.
    private static func stagingURL(for destination: URL) -> URL {
        let url = destination.deletingLastPathComponent()
            .appendingPathComponent(".Screendrop-\(UUID().uuidString)")
        return destination.pathExtension.isEmpty ? url : url.appendingPathExtension(destination.pathExtension)
    }

    private static func install(_ staged: URL, at destination: URL) throws {
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: staged)
        } else {
            try FileManager.default.moveItem(at: staged, to: destination)
        }
    }
}
