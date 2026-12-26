import Foundation

// Exercises the production file transaction without launching Screendrop.
// xcrun swiftc -module-cache-path /tmp/screendrop-save-module-cache \
//   Screendrop/ScreenshotEditFileTransaction.swift scripts/check-screenshot-save.swift \
//   -o /tmp/screendrop-save-check && /tmp/screendrop-save-check
@main
struct ScreenshotSaveChecks {
    static func main() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("screendrop-save-check-\(UUID())")
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        func file(_ name: String, _ contents: String) throws -> URL {
            let url = root.appendingPathComponent(name)
            try Data(contents.utf8).write(to: url)
            return url
        }
        func expect(_ url: URL, _ contents: String) throws {
            let actual = try String(contentsOf: url, encoding: .utf8)
            precondition(actual == contents, "Incorrect contents for \(url.lastPathComponent)")
        }
        func expectFailure(_ operation: () throws -> Void) {
            do {
                try operation()
                preconditionFailure("Expected transaction failure")
            } catch {}
        }
        func expectNoStagingFiles() throws {
            let files = try manager.contentsOfDirectory(atPath: root.path)
            precondition(!files.contains(where: { $0.hasPrefix(".screendrop-save-") }))
        }

        let display = try file("display.png", "original pixels")
        let render = try file("render.png", "edited pixels")
        let base = root.appendingPathComponent("base.png")
        let document = root.appendingPathComponent("edit.json")
        let newDocument = try file("new.json", "new document")
        try ScreenshotEditFileTransaction.apply(replacements: [
            (display, base), (render, display), (newDocument, document)
        ])
        try expect(base, "original pixels")
        try expect(display, "edited pixels")
        try expect(document, "new document")
        try expect(render, "edited pixels")
        try expectNoStagingFiles()

        // A later destination is invalid, after display has been replaced.
        let nextRender = try file("next.png", "later edits")
        let invalidDestination = root.appendingPathComponent("missing-parent/edit.json")
        expectFailure {
            try ScreenshotEditFileTransaction.apply(replacements: [
                (nextRender, display), (newDocument, invalidDestination)
            ])
        }
        try expect(display, "edited pixels")
        try expect(base, "original pixels")
        try expect(document, "new document")
        try expectNoStagingFiles()

        // Files newly created before a later failure must disappear again.
        let newBase = root.appendingPathComponent("new-base.png")
        expectFailure {
            try ScreenshotEditFileTransaction.apply(replacements: [
                (render, newBase), (newDocument, invalidDestination)
            ])
        }
        precondition(!manager.fileExists(atPath: newBase.path))
        try expectNoStagingFiles()

        // Staging failure must leave every existing file alone.
        expectFailure {
            try ScreenshotEditFileTransaction.apply(replacements: [
                (nextRender, display), (root.appendingPathComponent("missing-source"), document)
            ])
        }
        try expect(display, "edited pixels")
        try expect(document, "new document")
        try expectNoStagingFiles()

        // Clear annotations: restore original pixels and remove editable files.
        try ScreenshotEditFileTransaction.apply(replacements: [(base, display)], removing: [base, document])
        try expect(display, "original pixels")
        precondition(!manager.fileExists(atPath: base.path))
        precondition(!manager.fileExists(atPath: document.path))
        try expectNoStagingFiles()
        // Simulate a process exit at each boundary, including the two-sidecar state.
        let journal = root.appendingPathComponent("display.png.screendrop-migration")
        let layered = [root.appendingPathComponent("display.png.screendrop-base"), display,
                       root.appendingPathComponent("display.png.layers.screendrop")]
        let legacy = [base, document]
        let contents = ["original pixels", "new composite", "editable layers"]
        try ScreenshotEditFileTransaction.apply(
            replacements: [(display, layered[0]), (render, display), (newDocument, layered[2])],
            removing: legacy, journal: journal
        )
        try expect(layered[0], "original pixels")
        try expect(display, "edited pixels")
        try expect(layered[2], "new document")
        precondition(!manager.fileExists(atPath: journal.path))
        for completed in 0...5 {
            try manager.createDirectory(at: journal, withIntermediateDirectories: false)
            for url in layered + legacy { try? manager.removeItem(at: url) }
            for url in legacy + [display] { try Data("legacy".utf8).write(to: url) }
            for (index, value) in contents.enumerated() {
                try Data(value.utf8).write(to: journal.appendingPathComponent("new-\(index)"))
                if index < completed { try Data(value.utf8).write(to: layered[index]) }
            }
            try Data().write(to: journal.appendingPathComponent("ready"))
            for url in legacy.prefix(max(0, completed - 3)) { try manager.removeItem(at: url) }
            try ScreenshotEditFileTransaction.recover(journal: journal, destinations: layered, removing: legacy)
            try ScreenshotEditFileTransaction.recover(journal: journal, destinations: layered, removing: legacy)
            for (url, value) in zip(layered, contents) { try expect(url, value) }
            precondition((legacy + [journal]).allSatisfy { !manager.fileExists(atPath: $0.path) })
        }
        print("Screenshot save checks passed, including interrupted migration recovery.")
    }
}
