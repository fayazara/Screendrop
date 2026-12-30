import AppKit
import Testing
@testable import Screendrop

/// The fence between the tests and the person's own captures.
struct TestHostTests {
    private var accountHome: String { String(cString: getpwuid(getuid())!.pointee.pw_dir) }

    @Test func filesGoToAHomeOfTheirOwn() {
        let real = accountHome + "/Library/Application Support"
        #expect(!ScreenshotHistoryStore.applicationSupportDirectory.path.hasPrefix(real))
        #expect(!ScreenshotHistoryStore.historyDirectory.path.hasPrefix(real))
        #expect(!RecordingSessionStore.recordingsDirectory.path.hasPrefix(real))
    }

    /// A preference written here must not turn up in the Dev build's own.
    @Test func preferencesGoToAHomeOfTheirOwn() throws {
        let key = "testHostProbe"
        UserDefaults.standard.set(UUID().uuidString, forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        UserDefaults.standard.synchronize()
        let domain = try #require(Bundle.main.bundleIdentifier)
        let plist = URL(fileURLWithPath: accountHome + "/Library/Preferences/\(domain).plist")
        let stored = NSDictionary(contentsOf: plist)
        #expect(stored?[key] == nil)
    }

    @Test func theAppItselfIsNotRunning() {
        #expect(NSApp.delegate == nil)
        #expect(NSApp.activationPolicy() == .prohibited)
    }
}
