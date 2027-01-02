//
//  BrowserFrameInspector.swift
//  Screendrop
//

import SwiftUI
import UniformTypeIdentifiers

/// What the browser around a screenshot or recording is and says.
struct BrowserFrameInspector: View {
    @Binding var settings: BrowserFrameSettings
    let onEditorAction: () -> Void

    private enum Field: Hashable { case title, address, tab(Int) }
    @FocusState private var focus: Field?

    var body: some View {
        VStack(alignment: .leading, spacing: InspectorMetrics.rowSpacing) {
            InspectorSegmented(
                options: BrowserFrameSettings.Browser.allCases,
                isSelected: { $0 == settings.browser },
                onTap: { act(); settings.browser = $0 },
                label: { Text($0.title).font(.inspectorSegment) }
            )
            .accessibilityLabel("Browser")

            InspectorRow("Theme") {
                InspectorSegmented(
                    options: BrowserFrameSettings.Appearance.allCases,
                    isSelected: { $0 == settings.appearance },
                    onTap: { act(); settings.appearance = $0 },
                    label: { Text($0.rawValue.capitalized).font(.inspectorSegment) }
                )
            }

            InspectorRow("Address") {
                field("example.com", text: $settings.address, .address)
            }

            if settings.browser == .safari {
                InspectorSwitchField("Tab bar", isOn: Binding(
                    get: { settings.showsTabs },
                    set: { act(); settings.showsTabs = $0 }
                ))
            }
            if settings.metrics.showsTabs {
                // Only tabs say what the page is called.
            InspectorRow("Title") {
                HStack(spacing: 6) {
                    field("Page title", text: $settings.title, .title)
                    iconButton
                }
            }
                // Indices, as two tabs can say the same.
                ForEach(settings.otherTabs.indices, id: \.self) { index in
                    InspectorRow(index == 0 ? "Tabs" : "") {
                        HStack(spacing: 6) {
                            field("Tab title", text: tab(index), .tab(index))
                            InspectorIconButton(systemName: "xmark", help: "Remove this tab") {
                                act()
                                guard settings.otherTabs.indices.contains(index) else { return }
                                settings.otherTabs.remove(at: index)
                                // Safari puts its tab bar away with the last of them.
                                if settings.otherTabs.isEmpty { settings.showsTabs = false }
                            }
                        }
                    }
                }
                if settings.otherTabs.count < BrowserFrameSettings.maximumOtherTabs {
                    InspectorActionButton("Add Tab", systemImage: "plus") {
                        onEditorAction()
                        settings.otherTabs.append("New Tab")
                        // For Safari too, should the browser be changed.
                        settings.showsTabs = true
                        focus = .tab(settings.otherTabs.count - 1)
                    }
                }
            }

            InspectorSlider(
                "Size",
                value: Binding(get: { settings.size }, set: { act(); settings.size = $0 }),
                range: BrowserFrameSettings.sizeRange,
                format: .percent()
            )
        }
        .onClickOutside(enabled: focus != nil) { focus = nil }
    }

    private func act() {
        focus = nil
        onEditorAction()
    }

    private func field(_ prompt: String, text: Binding<String>, _ field: Field) -> some View {
        TextField(prompt, text: Binding(
            get: { text.wrappedValue },
            set: { text.wrappedValue = String($0.prefix(BrowserFrameSettings.maximumTextLength)) }
        ))
        .focused($focus, equals: field)
        .onSubmit { focus = nil }
        .inspectorTextField()
    }

    /// A field can write once more after its tab has gone.
    private func tab(_ index: Int) -> Binding<String> {
        Binding(
            get: { settings.otherTabs.indices.contains(index) ? settings.otherTabs[index] : "" },
            set: { if settings.otherTabs.indices.contains(index) { settings.otherTabs[index] = $0 } }
        )
    }

    private var iconButton: some View {
        Button(action: pickIcon) {
            Group {
                if let icon = settings.icon, let image = NSImage(data: icon) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 16, height: 16)
                        .clipShape(.rect(cornerRadius: 3))
                } else {
                    Image(systemName: "photo.badge.plus")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 30)
            .inspectorField()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .help(settings.icon == nil ? "Choose the page's icon" : "Change the page's icon")
        .accessibilityLabel("Page icon")
        .contextMenu {
            if settings.icon != nil {
                Button("Remove Icon") { settings.icon = nil }
            }
        }
    }

    private func pickIcon() {
        act()
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.title = "Choose the Page's Icon"
        panel.begin { response in
            guard response == .OK, let url = panel.url, let image = NSImage(contentsOf: url) else { return }
            settings.icon = BrowserFrameSettings.icon(from: image)
        }
    }
}
