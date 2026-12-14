//
//  OnboardingView.swift
//  Screendrop
//
//  The welcome window's layout: one column with each step's real
//  controls. Lines of a new step slide and focus in from a blur,
//  one after another, in the direction the user is going.
//

import AppKit
import SwiftUI

struct OnboardingView: View {
    let model: OnboardingModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        OnboardingColumn(model: model)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea()
        .background(Color(nsColor: .windowBackgroundColor))
        .animation(reduceMotion ? nil : .smooth(duration: 0.5), value: model.step)
        .onAppear {
            model.permissions.beginWatching()
            model.reloadShortcuts()
        }
        .onDisappear { model.permissions.endWatching() }
    }
}

// MARK: - Column

private struct OnboardingColumn: View {
    let model: OnboardingModel
    @Namespace private var logoSpace

    private static let logoHeight: CGFloat = 112
    private static let badgeHeight: CGFloat = 30

    var body: some View {
        let isWelcome = model.step == .welcome
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                // Where the logo rests once the title page is behind us.
                Color.clear
                    .frame(width: OnboardingLogo.width(forHeight: Self.badgeHeight), height: Self.badgeHeight)
                    .matchedGeometryEffect(id: "logo.badge", in: logoSpace)
                Spacer()
                StepTicks(step: model.step)
                    .opacity(isWelcome ? 0 : 1)
            }
            .padding(.bottom, 20)

            content(for: model.step)

            Spacer(minLength: 0)

            BottomBar(model: model)
        }
        .padding(.horizontal, 44)
        .padding(.top, 52)
        .padding(.bottom, 30)
        .overlay {
            // One logo for the whole flow: it plays in the middle of the
            // title page, then shrinks into the corner and stops there.
            OnboardingLogo(height: Self.logoHeight, isPaused: !isWelcome)
                .scaleEffect(isWelcome ? 1 : Self.badgeHeight / Self.logoHeight)
                .matchedGeometryEffect(
                    id: isWelcome ? "logo.hero" : "logo.badge",
                    in: logoSpace,
                    properties: .position,
                    isSource: false
                )
                .animation(.spring(duration: 0.6, bounce: 0.18), value: isWelcome)
        }
    }

    @ViewBuilder
    private func content(for step: OnboardingStep) -> some View {
        // Each case is its own branch, so every line of a step leaves and
        // arrives with its own transition.
        VStack(alignment: .leading, spacing: 0) {
            switch step {
            case .welcome:
                VStack(spacing: 0) {
                    // The logo itself is drawn over the column, so it can
                    // travel to the corner; this holds its place.
                    Color.clear
                        .frame(width: OnboardingLogo.width(forHeight: Self.logoHeight), height: Self.logoHeight)
                        .matchedGeometryEffect(id: "logo.hero", in: logoSpace)
                    Text("Screendrop")
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(Palette.label)
                        .padding(.top, 34)
                        .reveal(1, model)
                    Text("Capture, mark up and find anything on your screen.")
                        .font(.system(size: 14))
                        .foregroundStyle(Palette.secondaryLabel)
                        .multilineTextAlignment(.center)
                        .padding(.top, 6)
                        .reveal(2, model)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // Reaches up over the top row, so the title page sits just
                // above the window's middle.
                .padding(.top, -50)

            case .permissions:
                Header(
                    title: String(localized: "Permissions"),
                    subtitle: String(localized: "Screen Recording is the one Screendrop needs. The others are for recordings.")
                )
                .reveal(0, model)
                PermissionsGroup(model: model)
                    .padding(.top, 24)
                    .reveal(1, model)
                Footnote(String(localized: "After you allow Screen Recording, macOS may ask to quit and reopen Screendrop. You'll land back on this page."))
                    .padding(.top, 12)
                    .reveal(2, model)

            case .shortcuts:
                Header(
                    title: String(localized: "Shortcuts"),
                    subtitle: String(localized: "They work in every app. Press one now to try it, or click it to change it.")
                )
                .reveal(0, model)
                ShortcutsGroup(model: model)
                    .padding(.top, 24)
                    .reveal(1, model)

            case .defaults:
                Header(
                    title: String(localized: "Defaults"),
                    subtitle: String(localized: "What happens after every capture, and how Screendrop runs.")
                )
                .reveal(0, model)
                AfterCaptureGroup(model: model)
                    .padding(.top, 24)
                    .reveal(1, model)
                AppGroup(model: model)
                    .padding(.top, 18)
                    .reveal(2, model)

            case .done:
                let area = model.shortcut(for: .area).displayTokens.joined()
                Header(
                    title: String(localized: "You're set"),
                    subtitle: String(localized: "Screendrop lives in the menu bar. Press \(area) in any app to capture an area.")
                )
                .reveal(0, model)
                SummaryGroup(model: model)
                    .padding(.top, 24)
                    .reveal(1, model)
                Footnote(String(localized: "All of this is in Settings too."))
                    .padding(.top, 12)
                    .reveal(2, model)
            }
        }
    }
}

// MARK: - Reveal

private extension View {
    /// Each line of a new step slides and focuses in a beat after the one
    /// above it; leaving, they all go at once.
    func reveal(_ index: Int, _ model: OnboardingModel) -> some View {
        modifier(RevealModifier(index: index, direction: model.direction))
    }
}

private struct RevealModifier: ViewModifier {
    let index: Int
    let direction: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.transition(
            reduceMotion ? .opacity : .asymmetric(
                insertion: AnyTransition(.blurReplace)
                    .combined(with: .offset(x: 22 * direction))
                    .animation(.spring(duration: 0.55, bounce: 0.16).delay(0.14 + Double(index) * 0.06)),
                removal: AnyTransition(.blurReplace)
                    .combined(with: .offset(x: -12 * direction))
                    .animation(.easeIn(duration: 0.16))
            )
        )
    }
}

// MARK: - Chrome

/// Where the user is: one tick per step, the current one long.
private struct StepTicks: View {
    let step: OnboardingStep

    var body: some View {
        HStack(spacing: 5) {
            ForEach(OnboardingStep.allCases.filter { $0 != .welcome }) { item in
                Capsule()
                    .fill(color(for: item))
                    .frame(width: item == step ? 22 : 7, height: 5)
            }
        }
        .animation(.spring(duration: 0.5, bounce: 0.25), value: step)
    }

    private func color(for item: OnboardingStep) -> Color {
        if step == .done || item == step { return Palette.accent }
        return item.rawValue < step.rawValue ? Palette.tertiaryLabel : Palette.hairline
    }
}

private struct Header: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(.system(size: 26, weight: .bold))
                .foregroundStyle(Palette.label)
            Text(subtitle)
                .font(.system(size: 13.5))
                .lineSpacing(2)
                .foregroundStyle(Palette.secondaryLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct Footnote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 11.5))
            .lineSpacing(2)
            .foregroundStyle(Palette.secondaryLabel)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
    }
}

private struct BottomBar: View {
    let model: OnboardingModel

    var body: some View {
        let step = model.step
        let canSkip = step == .permissions && !model.permissions.isGranted(.screenRecording)
        HStack {
            if step != .welcome {
                BackButton { model.back() }
                    .transition(.opacity)
            }
            Spacer()
            OnboardingButton(
                title: title(step, canSkip: canSkip),
                isProminent: !canSkip
            ) { model.advance() }
            .keyboardShortcut(.defaultAction)
        }
        .frame(height: 34)
    }

    private func title(_ step: OnboardingStep, canSkip: Bool) -> String {
        switch step {
        case .welcome: "Get Started"
        case .done: "Open Library"
        case .permissions where canSkip: "Skip for Now"
        default: "Continue"
        }
    }
}

private struct BackButton: View {
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Label("Back", systemImage: "chevron.left")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(isHovering ? Palette.label : Palette.secondaryLabel)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .padding(.leading, -10)
        .onHover { isHovering = $0 }
        .animation(.hover, value: isHovering)
    }
}

/// The step's way forward: a fixed-width capsule, so its label can change
/// without the button jumping.
struct OnboardingButton: View {
    let title: String
    var isProminent = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isProminent ? Palette.onAccent : Palette.label)
                .contentTransition(.interpolate)
                .frame(width: 140, height: 34)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassEffect(
            isProminent ? .regular.tint(Palette.accent).interactive() : .regular.interactive(),
            in: .capsule
        )
        .animation(.morphQuick, value: title)
    }
}

// MARK: - Groups

/// A titled, rounded group of rows with hairlines between them, the way a
/// Settings form reads.
private struct OnboardingGroup<Content: View>: View {
    var title: String? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let title {
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Palette.secondaryLabel)
                    .padding(.leading, 4)
            }
            VStack(spacing: 0) {
                Group(subviews: content()) { rows in
                    ForEach(rows) { row in
                        if row.id != rows.first?.id {
                            Rectangle()
                                .fill(Palette.hairline)
                                .frame(height: 0.5)
                                .padding(.leading, 46)
                        }
                        row
                    }
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Palette.fill)
            )
        }
    }
}

private struct OnboardingRow<Trailing: View>: View {
    let symbol: String
    let title: String
    var detail: String? = nil
    var mark: Bool = false
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(Palette.secondaryLabel)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Palette.label)
                    if mark {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Palette.success)
                            .transition(.blurPop)
                    }
                }
                if let detail {
                    Text(detail)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Palette.secondaryLabel)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .contentTransition(.opacity)
                }
            }

            Spacer(minLength: 10)

            trailing()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, detail == nil ? 0 : 7)
        .frame(minHeight: 38)
        .animation(.pop, value: mark)
    }
}

private struct RowToggle: View {
    let isOn: Bool
    let set: (Bool) -> Void

    var body: some View {
        Toggle("", isOn: Binding(get: { isOn }, set: set))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
    }
}

// MARK: - Permissions

private struct PermissionsGroup: View {
    let model: OnboardingModel

    var body: some View {
        OnboardingGroup {
            ForEach(SettingsPermissions.Kind.allCases) { kind in
                OnboardingRow(symbol: kind.onboardingSymbol, title: kind.title, detail: kind.detail) {
                    PermissionStatus(kind: kind, permissions: model.permissions)
                }
            }
        }
    }
}

/// "Allowed", or the button that asks.
private struct PermissionStatus: View {
    let kind: SettingsPermissions.Kind
    let permissions: SettingsPermissions

    var body: some View {
        let granted = permissions.isGranted(kind)
        ZStack(alignment: .trailing) {
            if granted {
                Label("Allowed", systemImage: "checkmark")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.success)
                    .transition(.blurPop)
            } else {
                SettingsButton(String(localized: "Allow"), isProminent: kind.isRequired) {
                    permissions.request(kind)
                }
                .transition(.blurPop)
            }
        }
        .motion(.pop, value: granted)
    }
}

private extension SettingsPermissions.Kind {
    var onboardingSymbol: String {
        switch self {
        case .screenRecording: "rectangle.dashed"
        case .microphone: "mic"
        case .camera: "video"
        }
    }
}

// MARK: - Shortcuts

private struct ShortcutsGroup: View {
    let model: OnboardingModel

    @State private var recorder = HotkeyShortcutRecorder()
    @State private var recordingAction: CaptureHotkeyAction?
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            OnboardingGroup {
                ForEach(OnboardingModel.shortcutOrder) { action in
                    row(for: action)
                }
            }

            hint
                .font(.system(size: 11.5))
                .padding(.horizontal, 4)
                .contentTransition(.opacity)
                .motion(.morphQuick, value: recordingAction)
        }
        .onAppear(perform: configureRecorder)
        .onDisappear {
            recorder.stop()
            recordingAction = nil
        }
    }

    @ViewBuilder
    private var hint: some View {
        if let errorMessage {
            Text(errorMessage)
                .foregroundStyle(Palette.record)
        } else if recordingAction != nil {
            Text("Press a key combination with at least one modifier. Esc cancels.")
                .foregroundStyle(Palette.secondaryLabel)
        } else {
            Text("A tick means it worked.")
                .foregroundStyle(Palette.secondaryLabel)
        }
    }

    private func row(for action: CaptureHotkeyAction) -> some View {
        let shortcut = model.shortcut(for: action)
        let isRecording = recorder.isRecording && recordingAction == action
        return OnboardingRow(
            symbol: action.onboardingSymbol,
            title: action.onboardingTitle,
            mark: model.tried.contains(action)
        ) {
            HStack(spacing: Space.m) {
                if shortcut != action.defaultShortcut, !isRecording {
                    InspectorResetButton(help: String(localized: "Restore the default shortcut")) {
                        apply(action.defaultShortcut, to: action)
                    }
                    .transition(.blurPop)
                }
                SettingsShortcutWell(tokens: shortcut.displayTokens, isRecording: isRecording) {
                    toggleRecording(for: action)
                }
            }
            .motion(.morphQuick, value: shortcut)
        }
    }

    private func toggleRecording(for action: CaptureHotkeyAction) {
        errorMessage = nil
        if recorder.isRecording && recordingAction == action {
            recorder.stop()
            recordingAction = nil
            return
        }
        recorder.stop()
        recordingAction = action
        recorder.start()
    }

    private func configureRecorder() {
        recorder.onShortcutRecorded = { shortcut in
            guard let recordingAction else { return }
            apply(shortcut, to: recordingAction)
        }
        recorder.onCancel = { recordingAction = nil }
    }

    private func apply(_ shortcut: HotkeyShortcut, to action: CaptureHotkeyAction) {
        defer {
            recorder.stop()
            recordingAction = nil
        }
        if let conflict = CaptureHotkeyPreferences.conflictingAction(for: shortcut, excluding: action) {
            errorMessage = String(localized: "\(shortcut.displayString) is already set for \(conflict.onboardingTitle).")
            NSSound.beep()
            return
        }
        do {
            try HotkeyManager.shared.setShortcut(shortcut, for: action)
            errorMessage = nil
        } catch {
            errorMessage = String(localized: "\(error.localizedDescription) The previous shortcut is kept.")
            NSSound.beep()
        }
        model.reloadShortcuts()
    }
}

// MARK: - Defaults

private struct AfterCaptureGroup: View {
    let model: OnboardingModel

    var body: some View {
        OnboardingGroup(title: String(localized: "After a capture")) {
            ForEach(OnboardingModel.routeOrder) { action in
                if action == .save {
                    OnboardingRow(
                        symbol: action.onboardingSymbol,
                        title: action.onboardingTitle,
                        detail: model.exportFolder.abbreviatedPath
                    ) {
                        HStack(spacing: Space.m) {
                            SettingsButton(String(localized: "Choose…")) { model.chooseExportFolder() }
                            RowToggle(isOn: model.isOn(action)) { model.set(action, $0) }
                        }
                    }
                } else {
                    OnboardingRow(symbol: action.onboardingSymbol, title: action.onboardingTitle) {
                        RowToggle(isOn: model.isOn(action)) { model.set(action, $0) }
                    }
                }
            }
        }
    }
}

private struct AppGroup: View {
    let model: OnboardingModel

    var body: some View {
        OnboardingGroup(title: String(localized: "App")) {
            OnboardingRow(symbol: "power", title: String(localized: "Open at login")) {
                RowToggle(isOn: model.launchAtLogin) { model.setLaunchAtLogin($0) }
            }
            OnboardingRow(symbol: "dock.rectangle", title: String(localized: "Hide Dock icon")) {
                RowToggle(isOn: model.hideDockIcon) { model.setHideDockIcon($0) }
            }
            OnboardingRow(symbol: "point.3.connected.trianglepath.dotted", title: String(localized: "MCP server for agents")) {
                RowToggle(isOn: model.agentServer) { model.setAgentServer($0) }
            }
            .help("Let Claude Code, Codex and other MCP clients edit and export your recordings. Everything stays on this Mac.")
        }
    }
}

// MARK: - Done

private struct SummaryGroup: View {
    let model: OnboardingModel

    var body: some View {
        let routes = OnboardingModel.routeOrder.filter { model.isOn($0) }
        OnboardingGroup {
            OnboardingRow(symbol: "rectangle.dashed", title: String(localized: "Screen Recording")) {
                PermissionStatus(kind: .screenRecording, permissions: model.permissions)
            }
            OnboardingRow(symbol: "keyboard", title: String(localized: "Shortcuts")) {
                Text("\(model.tried.count) of \(OnboardingModel.shortcutOrder.count) tried")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.secondaryLabel)
                    .monospacedDigit()
            }
            OnboardingRow(symbol: "arrow.triangle.branch", title: String(localized: "After a capture")) {
                Text(routes.isEmpty ? "Nothing" : routes.map(\.onboardingShortTitle).joined(separator: ", "))
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.secondaryLabel)
                    .lineLimit(1)
            }
        }
    }
}

private extension AfterCaptureAction {
    var onboardingShortTitle: String {
        switch self {
        case .showOverlay: String(localized: "Card")
        case .copy: String(localized: "Copy")
        case .save: String(localized: "Save")
        case .annotate: String(localized: "Edit")
        case .pin: String(localized: "Pin")
        case .upload: String(localized: "Upload")
        case .openVideoEditor: String(localized: "Studio")
        }
    }
}
