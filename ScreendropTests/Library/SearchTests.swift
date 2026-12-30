import CoreGraphics
import Foundation
import Testing
@testable import Screendrop

/// Finding captures by their words, and naming and sorting them.
struct SearchTests {
    private func lines(_ texts: [(String, CGRect?)]) -> CaptureTextLines { CaptureTextLines(texts.map { CaptureTextLine(text: $0.0, box: $0.1) }) }

    @Test func accentsAndCaseDontMatter() {
        #expect(CaptureLibrarySearch.tokens("  Café  MENU ") == ["cafe", "menu"])
    }

    @Test func linesComeBackAsTheyWere() throws {
        let box = CGRect(x: 0.25, y: 0.5, width: 0.5, height: 0.125)
        let texts: [(String, CGRect?)] = [("héllo 👋", box), ("", nil), ("two\u{00A0}words", nil)]
        let all = lines(texts)
        #expect(all.map(\.text) == texts.map(\.0) && all.map(\.box) == texts.map(\.1))
        #expect(try JSONDecoder().decode(CaptureTextLines.self, from: JSONEncoder().encode(all)) .map(\.text) == texts.map(\.0))
        #expect(CaptureTextLines([]).isEmpty)
    }

    @Test func matchesAreOutlined() {
        let all = lines([("abcdabcd", CGRect(x: 0, y: 0, width: 0.8, height: 0.1)), ("ab", nil)])
        let rects = CaptureLibrarySearch.highlights(in: all, tokens: ["cd"])
        #expect(rects.count == 2 && abs(rects[0].minX - 0.2) < 1e-6 && abs(rects[1].minX - 0.6) < 1e-6 && abs(rects[0].width - 0.2) < 1e-6)
        #expect(CaptureLibrarySearch.highlights(in: all, tokens: ["a"], limit: 1).count == 1)
        #expect(CaptureLibrarySearch.highlights(in: all, tokens: []).isEmpty)
    }

    @Test func paragraphsReadAsText() {
        func at(_ y: Double, _ x: Double = 0.1) -> CGRect { CGRect(x: x, y: y, width: 0.5, height: 0.02) }
        let text = CaptureReadableText.paragraphs(from: lines([
            ("A line that goes hyphen-", at(0.1)), ("ated and on", at(0.125)), ("•", at(0.15)), ("Elsewhere", at(0.6)),
        ]))
        #expect(text == ["A line that goes hyphenated and on", "Elsewhere"])
        let code = CaptureReadableText.paragraphs(from: lines([("let a = 1;", at(0.1)), ("return a;", at(0.125))]))
        #expect(code == ["let a = 1;\nreturn a;"], "code keeps its lines")
    }

    @Test func rulesSortTheObvious() {
        func category(_ app: String?, _ text: String = "", isVideo: Bool = false) -> CaptureCategory {
            CaptureCategoryRules.category(source: app.map { CaptureSource(appName: $0) }, text: text, isVideo: isVideo)
        }
        #expect(category("Xcode") == .code && category("Slack") == .chat && category("Safari") == .website)
        #expect(category("Safari", "Fatal error: the build failed") == .error, "what it shows beats where it was taken")
        #expect(category(nil, "Order total: $ 12, paid") == .receipt && category(nil, "Order total, paid") == .other)
        #expect(category(nil, isVideo: true) == .media && category(nil, String(repeating: "word ", count: 100)) == .document)
    }

    // MARK: Names

    private let date = Calendar.current.date(from: DateComponents(year: 2026, month: 3, day: 4, hour: 5, minute: 6, second: 7))!

    @Test(arguments: [
        ("Screendrop_{date}-{time}", "Screendrop_2026-03-04-05-06-07"),
        ("{app} – {window}", "Safari – a-b-- c"),
        ("{APP}", "Safari"),
        ("../{app}", "-Safari"),
        ("  ", "Screendrop_2026-03-04-05-06-07"),
    ]) func fileNames(template: String, expected: String) {
        let source = CaptureSource(appName: "Safari", windowTitle: "a/b:\n c")
        #expect(ScreenshotFileNaming.stem(template: template, date: date, source: source) == expected.trimmingCharacters(in: CharacterSet(charactersIn: "-")))
    }

    @Test func namesAreNeverEmptyHiddenOrTooLong() {
        for template in ["{app}", "{window}", "...", "/", "{app}/{window}"] {
            let name = ScreenshotFileNaming.stem(template: template, date: date, source: nil)
            #expect(!name.isEmpty && !name.hasPrefix(".") && !name.contains("/"))
        }
        let long = CaptureSource(appName: "A", windowTitle: String(repeating: "長", count: 400))
        #expect(ScreenshotFileNaming.stem(template: "{window}", source: long).count <= 120)
    }
}
