import AppKit
import Testing
@testable import Screendrop

/// history.json and the files beside it. Losing a row loses someone's screenshot.
@Suite(.serialized) struct HistoryTests {
    private func row(_ name: String, _ age: Double) -> ScreenshotHistoryItem {
        let date = Date(timeIntervalSinceReferenceDate: 1000 - age)
        return ScreenshotHistoryItem(id: UUID(), createdAt: date, updatedAt: date, fileName: name, pixelWidth: 4, pixelHeight: 3)
    }

    /// Rows only count while their file exists, so make some.
    private func withFiles(_ names: [String], _ body: @MainActor (URL) async throws -> Void) async throws {
        let folder = ScreenshotHistoryStore.historyDirectory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in names { try Data("x".utf8).write(to: folder.appending(path: name)) }
        defer { for name in names { try? FileManager.default.removeItem(at: folder.appending(path: name)) } }
        try await Fixture.folder { try await body($0.appending(path: "history.json")) }
    }

    @Test func rowsComeBackNewestFirstWithoutTheMissing() async throws {
        try await withFiles(["old.png", "new.png"]) { url in
            let file = ScreenshotHistoryFile(url: url)
            #expect(file.load() == [], "no file is an empty history")
            let old = row("old.png", 9), new = row("new.png", 1)
            file.save([old, row("gone.png", 5), new])
            file.flush()
            #expect(file.load() == [new, old])
        }
    }

    @Test func aDamagedRowCostsOnlyItself() async throws {
        try await withFiles(["a.png"]) { url in
            let good = row("a.png", 1)
            var rows = try JSONValue(encodingDates: [good]).arrayValue ?? []
            rows.append(["id": "not an id"])
            let bytes = try JSONEncoder().encode(JSONValue.array(rows))
            try bytes.write(to: url)
            #expect(ScreenshotHistoryFile(url: url).load() == [good])
            #expect(try Data(contentsOf: url.appendingPathExtension("corrupt")) == bytes, "the damaged file is kept")
        }
    }

    @Test func anUnreadableFileIsNotAnEmptyHistory() async throws {
        try await withFiles([]) { url in
            try Data("[{".utf8).write(to: url)
            #expect(ScreenshotHistoryFile(url: url).load() == nil)
            #expect(FileManager.default.fileExists(atPath: url.appendingPathExtension("corrupt").path))
        }
    }

    @Test func rowsFromTheFirstVersionOpen() throws {
        let old = Data(#"{"id":"\#(UUID().uuidString)","createdAt":1,"updatedAt":2,"fileName":"a.png","pixelWidth":1,"pixelHeight":1}"#.utf8)
        let item = try JSONDecoder().decode(ScreenshotHistoryItem.self, from: old)
        #expect(item.kind == .image && !item.hasEdits && item.source == nil)
    }

    /// Imported, annotated, cleared and deleted, through the store itself.
    @Test func aScreenshotsLife() async throws {
        try await Fixture.folder { folder in
            func picture(_ name: String, _ width: Int) throws -> URL {
                let url = folder.appending(path: name)
                let png = NSBitmapImageRep(cgImage: AnnotationEngineTests.screenshot(width, 100)).representation(using: .png, properties: [:])!
                try png.write(to: url)
                return url
            }
            let store = ScreenshotHistoryStore.shared
            let shot = store.importScreenshot(from: try picture("shot.png", 200), source: CaptureSource(appName: "Safari"))
            #expect(shot.path.hasPrefix(ScreenshotHistoryStore.historyDirectory.path) && store.item(for: shot)?.pixelWidth == 200)
            let original = try Data(contentsOf: shot)

            let document = AnnotationDocument(shapes: [], background: AnnotationBackgroundSettings())
            try store.commitAnnotations(displayURL: shot, baseURL: shot, renderedURL: picture("render.png", 300), document: document)
            #expect(store.item(for: shot)?.hasEdits == true && store.item(for: shot)?.pixelWidth == 300 && store.hasEditDocument(for: shot))
            let base = ScreenshotHistoryStore.baseImageURL(for: shot)
            #expect(try Data(contentsOf: base) == original, "the untouched picture is kept")

            // A second edit keeps the first original.
            try store.commitAnnotations(displayURL: shot, baseURL: base, renderedURL: picture("again.png", 250), document: document)
            #expect(try Data(contentsOf: base) == original)
            try store.removeAnnotations(displayURL: shot)
            #expect(try Data(contentsOf: shot) == original && !store.hasEditDocument(for: shot) && store.item(for: shot)?.hasEdits == false)

            #expect(store.delete(url: shot))
            #expect(!FileManager.default.fileExists(atPath: shot.path) && store.item(for: shot) == nil)
        }
    }

    /// 120 characters of three bytes each: more than 255 bytes, which some disks refuse.
    @Test func aLongWindowTitleDoesntKeepAScreenshotOut() async throws {
        let key = ScreendropPreferences.screenshotFileNameTemplateKey
        UserDefaults.standard.set("{window}", forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        try await Fixture.folder { folder in
            let picture = folder.appending(path: "shot.png")
            let png = NSBitmapImageRep(cgImage: AnnotationEngineTests.screenshot(40, 30)).representation(using: .png, properties: [:])!
            try png.write(to: picture)
            let store = ScreenshotHistoryStore.shared
            let shot = store.importScreenshot(from: picture, source: CaptureSource(appName: "A", windowTitle: String(repeating: "長", count: 400)))
            #expect(shot != picture && store.item(for: shot) != nil)
            // The original and the edits are kept under longer names still.
            try store.commitAnnotations(displayURL: shot, baseURL: shot, renderedURL: picture,
                                        document: AnnotationDocument(shapes: [], background: AnnotationBackgroundSettings()))
            #expect(store.hasEditDocument(for: shot) && store.delete(url: shot))
        }
    }

    @Test func replacingFiles() async throws {
        try await Fixture.folder { folder in
            let file = folder.appending(path: "a.png")
            try FileReplacement.write(to: file) { try Data("one".utf8).write(to: $0) }
            #expect(throws: CocoaError.self) {
                try FileReplacement.write(to: file) { try Data("half".utf8).write(to: $0); throw CocoaError(.fileWriteOutOfSpace) }
            }
            try FileReplacement.copy(from: file, to: file)
            #expect(try String(contentsOf: file, encoding: .utf8) == "one")
            #expect(FileReplacement.uniqueURL(for: "a.png", in: folder).lastPathComponent == "a 1.png")
            #expect(FileReplacement.uniqueURL(for: "b.png", in: folder).lastPathComponent == "b.png")
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["a.png"], "nothing is left behind")
        }
    }
}

private extension JSONValue {
    /// History keeps dates as numbers, unlike the agent's JSON.
    init(encodingDates value: some Encodable) throws {
        self = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value))
    }
}
