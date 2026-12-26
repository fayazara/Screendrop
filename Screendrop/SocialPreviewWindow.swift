//
//  SocialPreviewWindow.swift
//  Screendrop
//
//  The window that shows the screenshot or video as each site would post it,
//  and the button the editors open it with. The pages themselves are in
//  SocialPreviewX, SocialPreviewLinkedIn and SocialPreviewYouTube, and their
//  …Phone counterparts.
//

import AppKit
import SwiftUI

// MARK: - Button

/// The editors' way in: the same quiet toolbar button in all four.
struct SocialPreviewButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Preview on Social Media", systemImage: "rectangle.and.text.magnifyingglass")
                .labelStyle(.iconOnly)
        }
        .help("Preview on Social Media")
    }
}

extension SocialPreviewMedia {
    /// The file's name when someone chose it. Automatic names say nothing
    /// a viewer would read.
    static func title(fileName: String) -> String {
        fileName.hasPrefix("Screendrop_") ? "Your video title goes here" : fileName
    }
}

// Here rather than in ScreendropPreferences.swift, which the check scripts
// compile on its own.
extension ScreendropPreferences {
    static let socialPreviewSiteKey = "socialPreviewSite"
    static let socialPreviewDeviceKey = "socialPreviewDevice"

    /// The site the social preview last showed.
    static var socialPreviewSite: SocialPreviewSite {
        get { SocialPreviewSite(rawValue: UserDefaults.standard.integer(forKey: socialPreviewSiteKey)) ?? .x }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: socialPreviewSiteKey) }
    }

    /// Whether it last showed the site or its phone app.
    static var socialPreviewDevice: SocialPreviewDevice {
        get { SocialPreviewDevice(rawValue: UserDefaults.standard.integer(forKey: socialPreviewDeviceKey)) ?? .desktop }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: socialPreviewDeviceKey) }
    }
}

// MARK: - Model

@Observable
final class SocialPreviewModel {
    typealias Source = () async throws -> SocialPreviewMedia?

    private(set) var media: SocialPreviewMedia?
    /// Set only while there is no picture to show instead.
    private(set) var errorMessage: String?
    var site: SocialPreviewSite {
        didSet { ScreendropPreferences.socialPreviewSite = site }
    }
    var device: SocialPreviewDevice {
        didSet { ScreendropPreferences.socialPreviewDevice = device }
    }
    var scheme: ColorScheme

    @ObservationIgnored private var key: AnyHashable?
    @ObservationIgnored private var source: Source?
    @ObservationIgnored private var generation = 0

    init(scheme: ColorScheme) {
        self.site = ScreendropPreferences.socialPreviewSite
        self.device = ScreendropPreferences.socialPreviewDevice
        self.scheme = scheme
    }

    func step(by offset: Int) {
        let sites = SocialPreviewSite.allCases
        let index = sites.firstIndex(of: site) ?? 0
        site = sites[(index + offset + sites.count) % sites.count]
    }

    /// Takes over from whatever was being previewed. Another picture's
    /// preview must not linger while the new one renders.
    func setSource(_ source: @escaping Source, key: AnyHashable) {
        if key != self.key { media = nil }
        self.key = key
        self.source = source
        reload()
    }

    /// Asks the source again, keeping the old picture until the new one is
    /// ready. A nil result (the editor has closed) keeps it for good.
    func reload() {
        guard let source else { return }
        generation += 1
        let current = generation
        errorMessage = nil
        Task {
            do {
                var result = try await source()
                guard current == generation else { return }
                if let full = result {
                    result = SocialPreviewMedia(
                        image: await Self.downscaled(full.image),
                        kind: full.kind,
                        title: full.title
                    )
                }
                guard current == generation else { return }
                if let result {
                    media = result
                } else if media == nil {
                    errorMessage = "The editor was closed before the preview was ready."
                }
            } catch {
                guard current == generation, media == nil else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    func discard() {
        generation += 1
        source = nil
        key = nil
        media = nil
    }

    /// The pages never draw the picture wider than this, so more pixels
    /// would only cost memory and scrolling time.
    nonisolated private static let maxPixels = 2400

    @concurrent nonisolated private static func downscaled(_ image: CGImage) async -> CGImage {
        let longEdge = max(image.width, image.height)
        guard longEdge > maxPixels else { return image }
        let scale = CGFloat(maxPixels) / CGFloat(longEdge)
        let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(image.height) * scale).rounded()))
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: AnnotationRenderer.exportColorSpace(for: image),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }
}

// MARK: - Content

private struct SocialPreviewView: View {
    @Bindable var model: SocialPreviewModel

    var body: some View {
        content
            .frame(
                minWidth: SocialPreviewWindowController.minimumSize.width, maxWidth: .infinity,
                minHeight: SocialPreviewWindowController.minimumSize.height, maxHeight: .infinity
            )
            .environment(\.colorScheme, model.scheme)
            .navigationTitle(model.site.name)
            .navigationSubtitle(model.media.map { model.site.framing(for: $0).note(for: $0) } ?? "")
            .toolbar {
                ToolbarItemGroup(placement: .navigation) {
                    Button("Previous Site", systemImage: "chevron.left") { model.step(by: -1) }
                        .help("Previous Site (←)")
                    Button("Next Site", systemImage: "chevron.right") { model.step(by: 1) }
                        .help("Next Site (→)")
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    let isPhone = model.device == .phone
                    let deviceTitle = isPhone ? "Show on Desktop" : "Show on Phone"
                    Button(deviceTitle, systemImage: isPhone ? "desktopcomputer" : "iphone") {
                        model.device = isPhone ? .desktop : .phone
                    }
                    .help(deviceTitle)

                    let isDark = model.scheme == .dark
                    let title = isDark ? "Show Light Page" : "Show Dark Page"
                    Button(title, systemImage: isDark ? "sun.max" : "moon") {
                        model.scheme = isDark ? .light : .dark
                    }
                    .help(title)
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        if let media = model.media {
            GeometryReader { proxy in
                switch model.device {
                case .desktop:
                    ScrollView(.vertical) {
                        page(media: media, viewport: proxy.size)
                            .background(OverlayScroller())
                    }
                    // A new site is a new page: it starts at the top, and
                    // swaps at once rather than sliding.
                    .id(model.site)
                case .phone:
                    phonePage(media: media, screenHeight: SocialPreviewPhoneMetrics.screenHeight(in: proxy.size.height))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .id(model.site)
                }
            }
            .background(model.device == .phone ? Palette.workspace : pageColor)
        } else if let message = model.errorMessage {
            EmptyStateView(
                systemImage: "exclamationmark.triangle",
                title: "No Preview",
                message: message
            )
            .background(pageColor)
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(pageColor)
        }
    }

    @ViewBuilder
    private func page(media: SocialPreviewMedia, viewport: CGSize) -> some View {
        let account = SocialPreviewAccount.author
        switch model.site {
        case .x: SocialPreviewX(media: media, account: account, viewport: viewport)
        case .linkedIn: SocialPreviewLinkedIn(media: media, account: account, viewport: viewport)
        case .youTube: SocialPreviewYouTube(media: media, account: account, viewport: viewport)
        }
    }

    @ViewBuilder
    private func phonePage(media: SocialPreviewMedia, screenHeight: CGFloat) -> some View {
        let account = SocialPreviewAccount.author
        switch model.site {
        case .x: SocialPreviewXPhone(media: media, account: account, screenHeight: screenHeight)
        case .linkedIn: SocialPreviewLinkedInPhone(media: media, account: account, screenHeight: screenHeight)
        case .youTube: SocialPreviewYouTubePhone(media: media, account: account, screenHeight: screenHeight)
        }
    }

    /// The site's ground, seen while loading and past the ends of a scroll.
    private var pageColor: Color {
        let isDark = model.scheme == .dark
        switch model.site {
        case .x:
            return isDark ? .black : .white
        case .linkedIn:
            return isDark ? .black : Color(red: 0.957, green: 0.949, blue: 0.933)
        case .youTube:
            return isDark ? Color(white: 0.059) : .white
        }
    }
}

/// Keeps the page its full width when the Mac is set to always show scroll
/// bars.
private struct OverlayScroller: NSViewRepresentable {
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) { view.apply() }

    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        func apply() {
            enclosingScrollView?.scrollerStyle = .overlay
        }
    }
}

// MARK: - Window

/// ← → step between sites and Escape or ⌘W close, whatever has focus: the
/// window answers before the scroll view can.
private final class SocialPreviewNSWindow: NSWindow {
    var onStep: ((Int) -> Void)?

    private static let commandModifiers: NSEvent.ModifierFlags = [.command, .option, .control, .shift]

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.modifierFlags.isDisjoint(with: Self.commandModifiers) {
            switch event.keyCode {
            case 123: onStep?(-1); return
            case 124: onStep?(1); return
            case 53: performClose(nil); return
            default: break
            }
        }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(Self.commandModifiers) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
final class SocialPreviewWindowController: NSWindowController, NSWindowDelegate {
    private static var shared: SocialPreviewWindowController?
    static let minimumSize = NSSize(width: 760, height: 560)

    private let model: SocialPreviewModel
    private var didEnterActivationPolicy = false
    private var hasResignedKey = false

    /// Opens the preview, or hands the open one a new source. `key` names
    /// what is previewed: asking again for the same one keeps its picture
    /// up while the new one renders.
    static func show(key: some Hashable, source: @escaping SocialPreviewModel.Source) {
        let controller = shared ?? SocialPreviewWindowController()
        shared = controller
        // Coming forward reloads by itself; this request replaces that one.
        controller.hasResignedKey = false
        controller.showWindow(nil)
        controller.model.setSource(source, key: AnyHashable(key))
    }

    private init() {
        let isDark = NSApp.effectiveAppearance.isDarkAppearance
        model = SocialPreviewModel(scheme: isDark ? .dark : .light)
        let window = SocialPreviewNSWindow(
            contentRect: NSRect(origin: .zero, size: CGSize(width: 1280, height: 820)),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        super.init(window: window)
        configure(window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configure(_ window: SocialPreviewNSWindow) {
        window.isReleasedWhenClosed = false
        window.toolbarStyle = .unified
        // As in Settings: an opacity entrance in `showWindow` instead.
        window.animationBehavior = .none
        window.delegate = self
        window.onStep = { [weak model] in model?.step(by: $0) }

        let hostingController = NSHostingController(rootView: SocialPreviewView(model: model))
        // The window sizes the page; only the minimum comes from the view,
        // since the hosting controller overwrites one set on the window.
        hostingController.sizingOptions = [.minSize]
        hostingController.sceneBridgingOptions = [.title, .toolbars]
        window.contentViewController = hostingController
        window.setContentSize(NSSize(width: 1280, height: 820))
        window.center()
        window.setFrameAutosaveName("SocialPreviewWindow")
        PreviewWindowCaptureExclusion.shared.register(window: window)
    }

    override func showWindow(_ sender: Any?) {
        guard let window else { return }

        if !didEnterActivationPolicy {
            AppActivationPolicy.enter()
            didEnterActivationPolicy = true
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }

        let shouldAnimate = !window.isVisible
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        window.alphaValue = shouldAnimate ? 0 : 1

        super.showWindow(sender)

        guard shouldAnimate else { return }
        window.displayIfNeeded()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            window.animator().alphaValue = 1
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        hasResignedKey = true
    }

    func windowDidBecomeKey(_ notification: Notification) {
        // An edit made in the meantime shows up.
        guard hasResignedKey else { return }
        hasResignedKey = false
        model.reload()
    }

    func windowWillClose(_ notification: Notification) {
        if didEnterActivationPolicy {
            AppActivationPolicy.leave()
            didEnterActivationPolicy = false
        }
        model.discard()
        SocialPreviewNeighbour.releaseMemory()
        window?.delegate = nil
        window?.contentViewController = nil
        Self.shared = nil
    }
}
