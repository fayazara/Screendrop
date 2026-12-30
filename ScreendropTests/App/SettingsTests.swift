import AppKit
import Carbon.HIToolbox
import Testing
@testable import Screendrop

struct SettingsTests {
    private func defaults(_ body: (UserDefaults) throws -> Void) throws {
        let name = "screendrop-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try body(defaults)
    }

    @Test func shortcutsAreKeptAndClashesFound() throws {
        try defaults { defaults in
            typealias Shortcuts = CaptureHotkeyPreferences
            #expect(Shortcuts.shortcut(for: .area, defaults: defaults) == CaptureHotkeyAction.area.defaultShortcut)
            let mine = HotkeyShortcut(modifiers: [.command, .shift], keyCode: kVK_ANSI_K)
            Shortcuts.saveShortcut(mine, for: .area, defaults: defaults)
            #expect(Shortcuts.shortcut(for: .area, defaults: defaults) == mine && mine.displayString == "⇧ ⌘ K")
            #expect(Shortcuts.conflictingAction(for: mine, excluding: .window, defaults: defaults) == .area)
            #expect(Shortcuts.conflictingAction(for: mine, excluding: .area, defaults: defaults) == nil)
            Shortcuts.saveShortcut(CaptureHotkeyAction.area.defaultShortcut, for: .area, defaults: defaults)
            #expect(defaults.data(forKey: CaptureHotkeyAction.area.preferencesKey) == nil)
            // A bare key would swallow typing everywhere.
            defaults.set(try JSONEncoder().encode(HotkeyShortcut(modifiers: [], keyCode: kVK_ANSI_K)), forKey: CaptureHotkeyAction.area.preferencesKey)
            #expect(Shortcuts.shortcut(for: .area, defaults: defaults) == CaptureHotkeyAction.area.defaultShortcut)
        }
    }

    @Test func actionsHaveTheirOwnShortcuts() {
        let actions = CaptureHotkeyAction.allCases
        #expect(Set(actions.map(\.hotKeyID)).count == actions.count && Set(actions.map(\.defaultShortcut)).count == actions.count)
        #expect(actions.allSatisfy { CaptureHotkeyAction(hotKeyID: $0.hotKeyID) == $0 })
    }

    @Test func whatHappensAfterACapture() {
        // Two screenshot actions share the keys of much older settings.
        #expect(AfterCaptureAction.copy.storageKey(for: .screenshot) == ScreendropPreferences.autoCopyKey)
        #expect(AfterCaptureAction.save.storageKey(for: .screenshot) == ScreendropPreferences.autoSaveKey)
        #expect(AfterCaptureAction.copy.storageKey(for: .recording) == "afterCapture.recording.copy")
        #expect(!AfterCaptureAction.actions(for: .recording).contains(.annotate))
    }

    // MARK: Social preview

    private func media(_ width: Int, _ height: Int, video: TimeInterval? = nil) -> SocialPreviewMedia {
        SocialPreviewMedia(image: AnnotationEngineTests.bitmap(width, height).makeImage()!,
                           kind: video.map { .video(duration: $0) } ?? .image, title: "")
    }

    @Test func sitesCropAsTheyDo() {
        let tall = media(100, 300), wide = media(300, 100), tallVideo = media(100, 300, video: 5)
        #expect(SocialPreviewSite.x.framing(for: tall) == .init(aspect: 3 / 4, fills: true))
        #expect(SocialPreviewSite.x.framing(for: wide) == .init(aspect: 3, fills: true))
        #expect(SocialPreviewSite.linkedIn.framing(for: tall) == .init(aspect: 4 / 5, fills: true))
        #expect(SocialPreviewSite.linkedIn.framing(for: tallVideo) == .init(aspect: 4 / 5, fills: false))
        #expect(SocialPreviewSite.youTube.framing(for: wide).note(for: wide) == "Shown with black bars")
        #expect(SocialPreviewSite.x.framing(for: wide).note(for: wide) == "Shown whole")
    }

    @Test(arguments: [(39.4, "0:39"), (725, "12:05"), (3729, "1:02:09"), (-1, "0:00")])
    func lengths(seconds: Double, text: String) {
        #expect(media(1, 1, video: seconds).durationText() == text)
    }

    @Test func oddLengths() {
        #expect(media(1, 1, video: 25).durationText(padsMinutes: true) == "00:25")
        #expect(media(1, 1, video: .nan).durationText() == nil && media(1, 1).durationText() == nil)
    }
}
