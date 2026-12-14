//
//  SettingsScreenshotsPane.swift
//  Screendrop
//

import SwiftUI

struct ScreenshotsSettingsPane: View {
    @AppStorage(ScreendropPreferences.autoCompressKey) private var autoCompress = false
    @AppStorage(ScreendropPreferences.exportFormatKey) private var exportFormatRawValue = ""
    @AppStorage(ScreendropPreferences.compressionQualityKey) private var compressionQuality = 0.8
    @AppStorage(ScreendropPreferences.captureWindowShadowKey) private var captureWindowShadow = false
    @AppStorage(ScreendropPreferences.captureDelaySecondsKey) private var captureDelaySeconds = 0
    @AppStorage(ScreendropPreferences.trimFullscreenMenuBarKey) private var trimFullscreenMenuBar = true
    @AppStorage(ScreendropPreferences.hideDesktopIconsKey) private var hideDesktopIcons = false
    @AppStorage(ScreendropPreferences.screenshotFileNameTemplateKey) private var fileNameTemplate = ScreenshotFileNaming.defaultTemplate

    /// What the preview fills `{app}` and `{window}` with.
    private static let sampleSource = CaptureSource(bundleIdentifier: nil, appName: "Safari", windowTitle: "Release Notes")

    private let delayOptions: [Int] = [0, 3, 5, 10]

    private var exportFormat: ScreenshotExportFormat {
        get {
            ScreenshotExportFormat(rawValue: exportFormatRawValue) ?? (autoCompress ? .jpeg : .png)
        }
        nonmutating set {
            exportFormatRawValue = newValue.rawValue
            autoCompress = newValue.usesLossyQuality
        }
    }

    private var fileNamePreview: String {
        ScreenshotFileNaming.fileName(template: fileNameTemplate, source: Self.sampleSource, extension: "png")
    }

    var body: some View {
        SettingsPage {
            Section("Capture") {
                SettingsRow {
                    SettingsSegmented(
                        options: delayOptions,
                        selection: $captureDelaySeconds,
                        title: { $0 == 0 ? String(localized: "Off") : "\($0)s" }
                    )
                } label: {
                    SettingsControlLabel(
                        String(localized: "Self-timer"),
                        detail: String(localized: "Show a countdown before the capture is taken.")
                    )
                }

                Toggle(isOn: $captureWindowShadow) {
                    SettingsControlLabel(
                        String(localized: "Capture window shadow"),
                        detail: String(localized: "Include the window's drop shadow when capturing a window.")
                    )
                }

                Toggle(isOn: $trimFullscreenMenuBar) {
                    SettingsControlLabel(
                        String(localized: "Trim menu bar from fullscreen captures"),
                        detail: String(localized: "On notched Macs, removes the empty black bar at the top of a fullscreen capture. A visible menu bar is kept.")
                    )
                }

                Toggle(isOn: $hideDesktopIcons) {
                    SettingsControlLabel(
                        String(localized: "Hide desktop icons"),
                        detail: String(localized: "Covers desktop icons and widgets with your wallpaper during fullscreen and area screenshots and screen recordings.")
                    )
                }
            }

            Section("File Name") {
                SettingsRow("Pattern") {
                    TextField("Pattern", text: $fileNameTemplate, prompt: Text(ScreenshotFileNaming.defaultTemplate))
                        .labelsHidden()
                        .frame(width: 240)
                }

                SettingsRow("Insert") {
                    HStack(spacing: Space.s) {
                        ForEach(ScreenshotFileNaming.tokens) { token in
                            SettingsButton(token.title) {
                                fileNameTemplate += token.placeholder
                            }
                            .help("Insert \(token.placeholder)")
                        }
                    }
                }

                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(fileNamePreview)
                        .font(.callout.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Text("Names new screenshots. Tokens with nothing to fill in, like the app for a fullscreen capture of an empty desktop, are left out.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            AfterCaptureActionsSection(type: .screenshot, title: String(localized: "After Capture"))

            Section("File Format") {
                SettingsRow("Format") {
                    SettingsSegmented(
                        options: ScreenshotExportFormat.allCases,
                        selection: Binding(
                            get: { exportFormat },
                            set: { exportFormat = $0 }
                        ),
                        title: \.title
                    )
                }

                if exportFormat.usesLossyQuality {
                    SettingsRow("Compression quality") {
                        HStack(spacing: 12) {
                            Slider(value: $compressionQuality, in: 0.1...1, step: 0.05)
                                .frame(width: 180)
                                .accessibilityLabel("Compression quality")
                                .accessibilityValue(compressionQuality.formatted(.percent.precision(.fractionLength(0))))

                            Text(compressionQuality, format: .percent.precision(.fractionLength(0)))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: 40, alignment: .trailing)
                        }
                    }

                    Text("Lower values produce smaller files with reduced image quality.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
