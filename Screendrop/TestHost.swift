//
//  TestHost.swift
//  Screendrop
//
//  The unit tests run inside the app's process, so they can reach its types.
//  They must not start the app itself: that would register hotkeys, take the
//  agent socket and index the Library, and every build shares one folder in
//  Application Support with the person's real captures. A test run gets an
//  empty app instead, in a home folder of its own.
//

#if DEBUG
import AppKit

enum TestHost {
    static var isRequested: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    static func run() -> Never {
        // The scheme moves the home folder with CFFIXED_USER_HOME. Without
        // it the tests would write among real captures and settings.
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        let support = supportDirectory.standardizedFileURL
        guard let account = getpwuid(getuid())?.pointee.pw_dir,
              home.path != URL(fileURLWithPath: String(cString: account)).standardizedFileURL.path,
              support.path.hasPrefix(home.path + "/") else {
            FileHandle.standardError.write(Data("""
            Tests need a home folder of their own. Run them with the "Screendrop Dev" scheme \
            (scripts/test.sh), which sets CFFIXED_USER_HOME.\n
            """.utf8))
            exit(1)
        }
        // Nothing a previous run left behind.
        try? FileManager.default.removeItem(at: home)
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        if let domain = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: domain)
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.run()
        exit(0)
    }

    private static var supportDirectory: URL { ScreenshotHistoryStore.applicationSupportDirectory }
}
#endif
