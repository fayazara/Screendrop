//
//  SocialPreviewPhone.swift
//  Screendrop
//
//  The phone the sites' apps are shown on: a 393 point wide screen at its
//  real size. In a short window the screen gets shorter, as on a smaller
//  phone, rather than scaled down.
//

import SwiftUI

enum SocialPreviewPhoneMetrics {
    static let width: CGFloat = 393
    static let fullHeight: CGFloat = 852
    static let statusBarHeight: CGFloat = 59
    static let screenRadius: CGFloat = 55
    static let bezel: CGFloat = 9
    private static let margin: CGFloat = 20

    static func screenHeight(in available: CGFloat) -> CGFloat {
        min(fullHeight, max(available - 2 * (bezel + margin), 400))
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

    private var screen: RoundedRectangle {
        RoundedRectangle(cornerRadius: SocialPreviewPhoneMetrics.screenRadius, style: .continuous)
    }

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
        .clipShape(screen)
        .padding(SocialPreviewPhoneMetrics.bezel)
        .background {
            let edge = RoundedRectangle(
                cornerRadius: SocialPreviewPhoneMetrics.screenRadius + SocialPreviewPhoneMetrics.bezel,
                style: .continuous
            )
            edge.fill(.black)
                .overlay { edge.strokeBorder(Color(white: 0.32), lineWidth: 1) }
        }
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

    var body: some View {
        HStack(spacing: 0) {
            Text("9:41")
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 118)
            Spacer(minLength: 0)
            HStack(spacing: 5) {
                Image(systemName: "cellularbars")
                Image(systemName: "wifi")
                Image(systemName: "battery.100percent")
                    .font(.system(size: 19, weight: .regular))
            }
            .font(.system(size: 14, weight: .semibold))
            .frame(width: 118)
        }
        .foregroundStyle(color)
        .frame(height: SocialPreviewPhoneMetrics.statusBarHeight)
        .overlay(alignment: .top) {
            Capsule()
                .fill(.black)
                .frame(width: 126, height: 37)
                .padding(.top, 11)
        }
        .accessibilityHidden(true)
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
