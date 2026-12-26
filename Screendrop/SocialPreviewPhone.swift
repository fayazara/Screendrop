//
//  SocialPreviewPhone.swift
//  Screendrop
//
//  The phone the sites' apps are shown on: a 393 point wide screen at its
//  real size, in the body from SocialPreviewPhoneFrame. In a short window
//  the screen gets shorter, as on a smaller phone, rather than scaled down.
//

import SwiftUI

enum SocialPreviewPhoneMetrics {
    static let width: CGFloat = 393
    static let fullHeight: CGFloat = 852
    static let statusBarHeight: CGFloat = 59
    private static let margin: CGFloat = 12

    static func screenHeight(in available: CGFloat) -> CGFloat {
        min(fullHeight, max(available - 2 * (SocialPreviewPhoneFrameMetrics.endInset + margin), 400))
    }
}

extension EnvironmentValues {
    /// Drawn offscreen, where scroll views and glass come out empty.
    @Entry var socialPreviewIsStill = false
}

/// A header that stays, what scrolls under it, and a footer over the bottom.
struct SocialPreviewPhone<Header: View, Content: View, Footer: View>: View {
    let screenHeight: CGFloat
    /// The colour behind the status bar and header.
    let headerGround: Color
    /// The colour behind the scrolling content.
    let ground: Color
    /// Room left after the content, so its end clears the footer.
    let footerClearance: CGFloat
    @ViewBuilder let header: Header
    @ViewBuilder let content: Content
    /// Laid over the screen's bottom edge; it brings its own margins.
    @ViewBuilder let footer: Footer

    @Environment(\.socialPreviewIsStill) private var isStill
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                SocialPreviewStatusBar(color: colorScheme == .dark ? .white : .black)
                header
            }
            .background(headerGround)
            scrolling
        }
        .frame(width: SocialPreviewPhoneMetrics.width, height: screenHeight, alignment: .top)
        .background(ground)
        .overlay(alignment: .bottom) { footer }
        .overlay(alignment: .bottom) {
            // The home indicator.
            Capsule()
                .fill(colorScheme == .dark ? .white : .black)
                .frame(width: 136, height: 5)
                .padding(.bottom, 8)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .clipShape(SocialPreviewPhoneShape(corner: SocialPreviewPhoneFrameMetrics.screenCorner))
        .padding(.horizontal, SocialPreviewPhoneFrameMetrics.sideInset)
        .padding(.vertical, SocialPreviewPhoneFrameMetrics.endInset)
        // The finish follows the page: black around dark, glacier around light.
        .background { SocialPreviewPhoneFrame(finish: colorScheme == .dark ? .black : .glacier) }
    }

    @ViewBuilder
    private var scrolling: some View {
        let column = VStack(spacing: 0) {
            content
            Color.clear.frame(height: footerClearance)
        }
        .frame(width: SocialPreviewPhoneMetrics.width)
        if isStill {
            Color.clear
                .overlay(alignment: .top) { column.fixedSize(horizontal: false, vertical: true) }
                .clipped()
        } else {
            ScrollView(.vertical) { column }
                .scrollIndicators(.never)
        }
    }
}

private struct SocialPreviewStatusBar: View {
    let color: Color

    /// Either side of the Dynamic Island.
    private static let sideWidth: CGFloat = 146

    var body: some View {
        HStack(spacing: 0) {
            Text("9:41")
                .font(.system(size: 17, weight: .semibold))
                .frame(width: Self.sideWidth)
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                Image(systemName: "cellularbars")
                    .font(.system(size: 16, weight: .semibold))
                Image(systemName: "wifi")
                    .font(.system(size: 15, weight: .semibold))
                Image(systemName: "battery.100percent")
                    .font(.system(size: 21, weight: .light))
            }
            .frame(width: Self.sideWidth)
        }
        // Level with the island's middle, a little below the bar's.
        .offset(y: 2)
        .foregroundStyle(color)
        .frame(height: SocialPreviewPhoneMetrics.statusBarHeight)
        .overlay(alignment: .top) { SocialPreviewDynamicIsland() }
        .accessibilityHidden(true)
    }
}

/// The cutout and the camera's lens in it.
private struct SocialPreviewDynamicIsland: View {
    private static let unit = SocialPreviewPhoneFrameMetrics.unit

    var body: some View {
        Capsule()
            .fill(.black)
            .frame(width: 188 * Self.unit, height: 72 * Self.unit)
            .overlay {
                ZStack {
                    Circle()
                        .fill(Color(red: 0.043, green: 0.059, blue: 0.102))
                        .frame(width: 26 * Self.unit)
                    Circle()
                        .fill(LinearGradient(
                            colors: [
                                Color(red: 0.26, green: 0.26, blue: 0.65),
                                Color(red: 0.03, green: 0.03, blue: 0.14),
                                Color(red: 0.08, green: 0.17, blue: 0.35),
                                Color(red: 0.23, green: 0.0, blue: 0.45),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ))
                        .frame(width: 14 * Self.unit)
                    Circle()
                        .fill(Color(red: 0.02, green: 0.04, blue: 0.09))
                        .frame(width: 8 * Self.unit)
                }
                // Right of the island's middle.
                .offset(x: 57.8 * Self.unit, y: 1.3 * Self.unit)
            }
            .padding(.top, 28 * Self.unit)
    }
}

extension View {
    /// The floating bars of the apps: Liquid Glass, as on the phone.
    func socialPreviewPhoneGlass() -> some View {
        modifier(SocialPreviewPhoneGlass())
    }
}

private struct SocialPreviewPhoneGlass: ViewModifier {
    @Environment(\.socialPreviewIsStill) private var isStill
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        if isStill {
            content
                .background(Capsule().fill(colorScheme == .dark ? Color(white: 0.13, opacity: 0.92) : Color(white: 1, opacity: 0.92)))
                .overlay { Capsule().strokeBorder(colorScheme == .dark ? Color(white: 1, opacity: 0.16) : Color(white: 0, opacity: 0.12), lineWidth: 0.5) }
        } else {
            content.glassEffect(.regular, in: .capsule)
        }
    }
}
