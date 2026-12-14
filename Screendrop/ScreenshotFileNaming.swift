//
//  ScreenshotFileNaming.swift
//  Screendrop
//
//  Names new screenshots from the template in Settings → Screenshots. The
//  name is given when a capture is imported into History; every later
//  export, save and drag takes its name from that file.
//

import Foundation

enum ScreenshotFileNaming {
    /// The name every screenshot had before templates existed:
    /// `Screendrop_2026-12-08-14-03-22`.
    static let defaultTemplate = "Screendrop_{date}-{time}"

    struct Token: Identifiable {
        let placeholder: String
        let title: String
        var id: String { placeholder }
    }

    static let tokens: [Token] = [
        Token(placeholder: String(localized: "{date}"), title: String(localized: "Date")),
        Token(placeholder: String(localized: "{time}"), title: String(localized: "Time")),
        Token(placeholder: String(localized: "{app}"), title: String(localized: "App")),
        Token(placeholder: String(localized: "{window}"), title: String(localized: "Window Title")),
    ]

    /// A temporary name, independent of the template: the file is renamed
    /// when it is imported into History.
    static func fileName(date: Date = Date(), extension pathExtension: String = "png") -> String {
        "Screendrop_\(timestampFormatter.string(from: date)).\(pathExtension)"
    }

    /// The file name for a new capture, from the user's template.
    static func fileName(
        template: String = ScreendropPreferences.screenshotFileNameTemplate,
        date: Date = Date(),
        source: CaptureSource?,
        extension pathExtension: String
    ) -> String {
        "\(stem(template: template, date: date, source: source)).\(pathExtension)"
    }

    /// The name without its extension. Tokens with no value (no app, no
    /// window title) drop out, and a template that leaves nothing falls back
    /// to the default.
    static func stem(template: String, date: Date = Date(), source: CaptureSource?) -> String {
        let values: [String: String] = [
            "{date}": dateFormatter.string(from: date),
            "{time}": timeFormatter.string(from: date),
            "{app}": source?.appName ?? "",
            "{window}": source?.windowTitle ?? "",
        ]
        var name = template
        for (placeholder, value) in values {
            name = name.replacingOccurrences(of: placeholder, with: sanitized(value), options: .caseInsensitive)
        }
        name = sanitized(name)
            .trimmingCharacters(in: CharacterSet(charactersIn: " -_.").union(.whitespacesAndNewlines))
        if name.count > maxStemLength {
            name = String(name.prefix(maxStemLength)).trimmingCharacters(in: .whitespaces)
        }
        guard !name.isEmpty else {
            return template == defaultTemplate ? "Screendrop" : stem(template: defaultTemplate, date: date, source: source)
        }
        return name
    }

    /// Leaves room under the 255-byte file name limit for the `-N` suffix
    /// History adds on a clash, `.base`, the extension, and `.screendrop`.
    private static let maxStemLength = 120

    /// Path separators, colons (shown as slashes in Finder) and control
    /// characters become dashes; runs of whitespace become one space.
    private static func sanitized(_ string: String) -> String {
        let illegal = CharacterSet(charactersIn: "/:\\").union(.controlCharacters).union(.newlines)
        let replaced = string.unicodeScalars.map { illegal.contains($0) ? "-" : String($0) }.joined()
        return replaced.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static let timestampFormatter = formatter("yyyy-MM-dd-HH-mm-ss")
    private static let dateFormatter = formatter("yyyy-MM-dd")
    private static let timeFormatter = formatter("HH-mm-ss")

    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        return formatter
    }
}
