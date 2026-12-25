//
//  EditorLifetimeCheck.swift
//  Screendrop
//
//  Debug-only headless check that a closed editor is gone. Launch the binary
//  with `-editorLifetimeCheck <image> [-editorLifetimeCheckProject <copy of a
//  .screendroprec>]`: it opens and closes each editor's canvas a few times
//  out of sight, with work still under way, and fails if a model or view
//  outlives its window.
//

#if DEBUG
import AppKit
import SwiftUI

enum EditorLifetimeCheck {
    private final class Weak {
        let name: String
        weak var object: AnyObject?
        init(_ name: String, _ object: AnyObject) {
            self.name = name
            self.object = object
        }
    }

    static func runIfRequested() -> Bool {
        guard let image = UserDefaults.standard.string(forKey: "editorLifetimeCheck") else { return false }
        let project = UserDefaults.standard.string(forKey: "editorLifetimeCheckProject")
        Task {
            var failed = false
            for round in 1...3 {
                failed = await survivors(of: "screenshot editor", round, openScreenshot(at: image)) || failed
                if let project { failed = await survivors(of: "Studio", round, openStudio(at: project)) || failed }
            }
            exit(failed ? 1 : 0)
        }
        return true
    }

    private static func survivors(of editor: String, _ round: Int, _ objects: [Weak]) async -> Bool {
        // Work that was running ends in its own time, but not much of it.
        for _ in 0..<30 where objects.contains(where: { $0.object != nil }) {
            try? await Task.sleep(for: .milliseconds(100))
        }
        let alive = objects.filter { $0.object != nil }.map(\.name)
        let result = alive.isEmpty ? "PASS: all \(objects.count) objects gone" : "FAILED: still alive: \(alive)"
        print("\(editor), round \(round): \(result)")
        return !alive.isEmpty || objects.isEmpty
    }

    private static func openScreenshot(at path: String) async -> [Weak] {
        let model = AnnotationEditorModel()
        model.load(url: URL(fileURLWithPath: path), dismiss: EnvironmentValues().dismiss)
        guard let image = model.previewImage else { return [] }
        model.backgroundSettings.style = .solid(.blue)
        model.backgroundSettings.progressiveBlur.isEnabled = true
        model.backgroundSettings.progressiveBlur.edgeMode = .bleed
        var blur = RedactionProps()
        blur.w = 300
        blur.h = 200
        let shape = AnnoShape(x: 40, y: 40, kind: .redaction(blur))
        var text = TextProps()
        text.text = "Words"
        let words = AnnoShape(x: 60, y: 300, kind: .text(text))
        model.engine.replaceDocument(shapes: [shape, AnnoShape(x: 200, y: 200, kind: .geo(GeoProps())), words])
        let views = await show(AnnotationCanvas(model: model, image: image, onEditorInteraction: {})) {
            for _ in 0..<20 {
                model.engine.selectedIds = [shape.id]
                model.engine.nudgeSelected(dx: 3, dy: 2)
                try? await Task.sleep(for: .milliseconds(16))
            }
            // Closed in the middle of typing.
            model.engine.startEditingText(words.id)
        }
        model.releaseEditorResources()
        return views + [Weak("model", model), Weak("engine", model.engine)]
    }

    private static func openStudio(at path: String) async -> [Weak] {
        let model = RecordingStudioModel(url: URL(fileURLWithPath: path).standardizedFileURL)
        model.isAgentSession = true
        await model.load()
        guard model.isLoaded else { return [] }
        let views = await show(StudioCanvasComposition(
            model: model, canvasSize: CGSize(width: 960, height: 540), isEditingVideoCrop: false
        )) {
            model.togglePlayback()
            try? await Task.sleep(for: .milliseconds(500))
        }
        model.teardown()
        return views + [Weak("model", model)]
    }

    /// Hosts `content` in a window off every screen while `work` runs, then closes it.
    private static func show(_ content: some View, during work: () async -> Void) async -> [Weak] {
        let window = NSWindow(
            contentRect: CGRect(x: -30000, y: -30000, width: 1200, height: 800),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: content.frame(width: 1200, height: 800))
        window.contentView = host
        window.orderBack(nil)
        await work()
        var views = [Weak("hosting view", host)]
        func collect(_ view: NSView) {
            let name = String(describing: type(of: view))
            if ["AnnoCanvasNSView", "AnnoCanvasInputView", "AnnoTextEditorOverlay", "AnnoCaretView", "SurfaceHostView"].contains(name) || name.contains("Player") {
                views.append(Weak(name, view))
            }
            view.subviews.forEach(collect)
        }
        collect(host)
        window.contentView = nil
        window.close()
        print("  opened with \(views.map(\.name))")
        return views
    }
}
#endif
