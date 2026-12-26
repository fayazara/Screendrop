//
//  SocialPreviewLinkedInPhone.swift
//  Screendrop
//
//  LinkedIn's iPhone app on the person's own activity, with their post on top.
//

import SwiftUI

struct SocialPreviewLinkedInPhone: SocialPreviewPhonePage {
    let media: SocialPreviewMedia
    let account: SocialPreviewAccount
    let screenHeight: CGFloat

    @Environment(\.colorScheme) private var colorScheme

    private var theme: LinkedInTheme { colorScheme == .dark ? .dark : .light }

    var body: some View {
        SocialPreviewPhone(
            screenHeight: screenHeight, headerGround: theme.card, ground: theme.card,
            footerClearance: LinkedInPhoneTabBar.height
        ) {
            LinkedInPhoneHeader(theme: theme)
                .accessibilityHidden(true)
        } content: {
            VStack(spacing: 0) {
                LinkedInPhoneProfile(account: account, theme: theme)
                    .accessibilityHidden(true)
                LinkedInPhoneChips(theme: theme, isDark: colorScheme == .dark)
                    .accessibilityHidden(true)
                LinkedInPhonePost(media: media, account: account, theme: theme)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Your post as it looks in LinkedIn's iPhone app")
                LinkedInPhoneOtherPost(theme: theme)
                    .accessibilityHidden(true)
            }
        } footer: {
            LinkedInPhoneTabBar(theme: theme)
                .accessibilityHidden(true)
        }
    }
}

// MARK: - Top

private struct LinkedInPhoneHeader: View {
    let theme: LinkedInTheme

    var body: some View {
        ZStack {
            linkedInText("All activity", 20, .semibold, theme.text)
            LinkedInPhoneBackArrow()
                .stroke(theme.secondary, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .miter))
                .frame(width: 15, height: 12)
                .padding(.leading, 20.5)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: 32)
        .frame(height: 39, alignment: .top)
        .overlay(alignment: .bottom) { LinkedInPhoneHairline() }
    }
}

private struct LinkedInPhoneProfile: View {
    let account: SocialPreviewAccount
    let theme: LinkedInTheme

    var body: some View {
        HStack(spacing: 9) {
            SocialPreviewAvatar(account: account, size: 40)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    linkedInText(account.name, 14.5, .semibold, theme.text)
                    LinkedInShield(color: theme.icon, width: 13)
                }
                .frame(height: 19)
                linkedInText("512 followers", 12, .regular, theme.secondary)
                    .frame(height: 16)
            }
            .frame(height: 40, alignment: .top)
            Spacer(minLength: 8)
            linkedInText("Manage followers", 13, .semibold, theme.blue)
                .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.top, 16)
    }
}

private struct LinkedInPhoneChips: View {
    let theme: LinkedInTheme
    let isDark: Bool

    private var green: Color {
        isDark ? Color(.sRGB, red: 0.44, green: 0.79, blue: 0.55) : Color(.sRGB, red: 1 / 255, green: 117 / 255, blue: 79 / 255)
    }

    var body: some View {
        HStack(spacing: 8) {
            chip("Posts", width: 64, selected: true)
            chip("Comments", width: 102)
            chip("Videos", width: 73.5)
            chip("Images", width: 76.5)
            chip("Reactions", width: 92)
        }
        .padding(.leading, 8)
        // The last one runs off the edge without widening the page.
        .frame(width: SocialPreviewPhoneMetrics.width, alignment: .leading)
        .clipped()
        .padding(.top, 16)
    }

    private func chip(_ label: String, width: CGFloat, selected: Bool = false) -> some View {
        linkedInText(label, 15, .semibold, selected ? (isDark ? .black.opacity(0.9) : .white) : theme.icon)
            .fixedSize()
            .frame(width: width, height: 32)
            .background(selected ? green : .clear, in: Capsule())
            .overlay {
                if !selected {
                    Capsule().strokeBorder(theme.pillBorder, lineWidth: 1)
                }
            }
    }
}

// MARK: - The post

private struct LinkedInPhonePost: View {
    let media: SocialPreviewMedia
    let account: SocialPreviewAccount
    let theme: LinkedInTheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            linkedInText("Here's what I've been working on.", 13, .regular, theme.text)
                .frame(height: 20)
                .padding(.horizontal, 12)
                .padding(.top, 3)
                .padding(.bottom, 6)
            picture
            actions
            impressions
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 8.5) {
            SocialPreviewAvatar(account: account, size: 48)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    linkedInText(account.name, 14.5, .semibold, theme.text)
                    LinkedInShield(color: theme.icon, width: 13)
                    linkedInText("• You", 12, .regular, theme.secondary)
                        .fixedSize()
                }
                .frame(height: 19)
                SocialPreviewPlaceholder(width: 272, height: 8, color: theme.placeholder)
                    .frame(height: 16)
                HStack(spacing: 4) {
                    linkedInText("Now •", 12, .regular, theme.secondary)
                    linkedInSymbol("globe.americas.fill", 13, theme.icon)
                }
                .frame(height: 16)
                .offset(y: -2)
            }
            Spacer(minLength: 0)
        }
        .overlay(alignment: .topTrailing) {
            linkedInSymbol("ellipsis", 16, theme.icon, .bold)
                .frame(height: 24)
        }
        .frame(height: 51, alignment: .top)
        .padding(.leading, 12)
        .padding(.trailing, 13)
        .padding(.top, 20)
    }

    private var picture: some View {
        SocialPreviewPicture(media: media, framing: SocialPreviewSite.linkedIn.framing(for: media))
            .overlay {
                if let length = media.durationText(padsMinutes: true) {
                    video(length)
                }
            }
    }

    @ViewBuilder
    private func video(_ length: String) -> some View {
        Circle()
            .fill(.white.opacity(0.8))
            .frame(width: 48, height: 48)
            .overlay {
                linkedInSymbol("play.fill", 20, .black.opacity(0.9))
                    .offset(x: 2)
            }
        Text(length)
            .font(.system(size: 15, weight: .semibold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        linkedInSymbol("speaker.slash", 16, .white, .semibold)
            .frame(width: 32, height: 32)
            .background(.black.opacity(0.6), in: Circle())
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
    }

    private var actions: some View {
        HStack(spacing: 0) {
            SocialPreviewAvatar(account: account, size: 24)
            LinkedInPhoneCaret()
                .fill(theme.icon)
                .frame(width: 9, height: 5.5)
                .padding(.leading, 7.5)
            item(count: "48", width: 58) {
                linkedInSymbol("hand.thumbsup", 17, theme.icon)
            }
            .padding(.leading, 15)
            item(count: "6", width: 50) {
                LinkedInPhoneCommentIcon()
                    .stroke(theme.icon, style: StrokeStyle(lineWidth: 1.6, lineJoin: .round))
                    .frame(width: 19, height: 18)
            }
            item(count: "2", width: 47) {
                LinkedInPhoneRepostIcon()
                    .stroke(theme.icon, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                    .frame(width: 19, height: 19)
            }
            LinkedInPhoneSendIcon()
                .stroke(theme.icon, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                .frame(width: 18, height: 18)
            Spacer()
            HStack(spacing: -3) {
                badge("hand.thumbsup.fill", Color(.sRGB, red: 0.22, green: 0.54, blue: 0.82))
                badge("heart.fill", Color(.sRGB, red: 0.87, green: 0.44, blue: 0.3))
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 13)
        .frame(height: 44)
    }

    private func item(count: String, width: CGFloat, @ViewBuilder icon: () -> some View) -> some View {
        HStack(spacing: 5) {
            icon()
                .frame(width: 19)
            linkedInText(count, 13, .medium, theme.secondary)
                .fixedSize()
        }
        .frame(width: width, alignment: .leading)
    }

    private func badge(_ symbol: String, _ color: Color) -> some View {
        linkedInSymbol(symbol, 8, .white)
            .frame(width: 16, height: 16)
            .background(color, in: Circle())
            .overlay(Circle().strokeBorder(theme.card, lineWidth: 1))
    }

    private var impressions: some View {
        HStack(spacing: 0) {
            LinkedInPhoneChartIcon()
                .stroke(theme.icon, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                .frame(width: 18, height: 18)
            linkedInText("846 impressions", 13, .regular, theme.text)
                .fixedSize()
                .padding(.leading, 7)
            linkedInText("View analytics", 13, .semibold, theme.blue)
                .fixedSize()
                .padding(.leading, 9)
            Spacer()
        }
        .padding(.leading, 15)
        .frame(height: 44)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }
}

/// The start of whatever comes next: the grey band and a post by nobody.
private struct LinkedInPhoneOtherPost: View {
    let theme: LinkedInTheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            theme.page.frame(height: 8)
            HStack(spacing: 9) {
                Circle()
                    .fill(theme.placeholder)
                    .frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 8) {
                    SocialPreviewPlaceholder(width: 132, height: 10, color: theme.placeholder)
                    SocialPreviewPlaceholder(width: 228, height: 8, color: theme.placeholder)
                    SocialPreviewPlaceholder(width: 46, height: 8, color: theme.placeholder)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 14)
            VStack(alignment: .leading, spacing: 11) {
                SocialPreviewPlaceholder(width: 352, height: 9, color: theme.placeholder)
                SocialPreviewPlaceholder(width: 246, height: 9, color: theme.placeholder)
            }
            .padding(.horizontal, 12)
            .padding(.top, 16)
            theme.placeholder
                .frame(height: 220)
                .padding(.top, 16)
                .padding(.bottom, 12)
        }
    }
}

// MARK: - Tab bar

private struct LinkedInPhoneTabBar: View {
    let theme: LinkedInTheme

    /// With the room under the labels for the home indicator.
    static let height: CGFloat = 84

    var body: some View {
        HStack(spacing: 0) {
            tab("Home", selected: true) {
                LinkedInHomeIcon()
                    .fill(theme.text)
                    .frame(width: 18, height: 19)
            }
            tab("Jobs") {
                LinkedInPhoneJobsIcon()
                    .stroke(theme.secondary, style: StrokeStyle(lineWidth: 1.6, lineJoin: .round))
                    .frame(width: 20, height: 19)
            }
            tab("Network") {
                LinkedInNetworkIcon()
                    .stroke(theme.secondary, style: StrokeStyle(lineWidth: 1.6, lineJoin: .round))
                    .frame(width: 21, height: 19)
            }
            tab("Notifications") {
                linkedInSymbol("bell", 19, theme.secondary)
            }
            tab("More") {
                VStack(spacing: 3.3) {
                    ForEach(0..<3, id: \.self) { _ in
                        theme.secondary.frame(width: 18, height: 1.7)
                    }
                }
            }
        }
        .frame(height: Self.height, alignment: .top)
        .background(theme.card)
        .overlay(alignment: .top) { LinkedInPhoneHairline() }
    }

    private func tab(_ label: String, selected: Bool = false, @ViewBuilder icon: () -> some View) -> some View {
        VStack(spacing: 0) {
            icon()
                .frame(height: 20)
                .padding(.top, 8.5)
            linkedInText(label, 12, .regular, selected ? theme.text : theme.secondary)
                .fixedSize()
                .frame(height: 16)
                .padding(.top, 5)
        }
        .frame(width: SocialPreviewPhoneMetrics.width / 5, height: Self.height, alignment: .top)
        .overlay(alignment: .top) {
            if selected {
                theme.text
                    .frame(height: 2)
                    .padding(.horizontal, 2)
                    .padding(.top, 0.5)
            }
        }
    }
}

/// The app's lines are stronger than the ones between parts of the desktop's cards.
private struct LinkedInPhoneHairline: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        (colorScheme == .dark ? Color.white.opacity(0.18) : Color.black.opacity(0.21))
            .frame(height: 0.5)
    }
}

// MARK: - Icons

/// Two arrows going round: right along the top, left along the bottom.
private struct LinkedInPhoneRepostIcon: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 2, y: 9.2))
        path.addLine(to: CGPoint(x: 2, y: 6.4))
        path.addQuadCurve(to: CGPoint(x: 4.8, y: 3.6), control: CGPoint(x: 2, y: 3.6))
        path.addLine(to: CGPoint(x: 16, y: 3.6))
        path.move(to: CGPoint(x: 13.2, y: 0.8))
        path.addLine(to: CGPoint(x: 16, y: 3.6))
        path.addLine(to: CGPoint(x: 13.2, y: 6.4))
        path.move(to: CGPoint(x: 16, y: 8.8))
        path.addLine(to: CGPoint(x: 16, y: 11.6))
        path.addQuadCurve(to: CGPoint(x: 13.2, y: 14.4), control: CGPoint(x: 16, y: 14.4))
        path.addLine(to: CGPoint(x: 2, y: 14.4))
        path.move(to: CGPoint(x: 4.8, y: 11.6))
        path.addLine(to: CGPoint(x: 2, y: 14.4))
        path.addLine(to: CGPoint(x: 4.8, y: 17.2))
        return path.applying(CGAffineTransform(scaleX: rect.width / 18, y: rect.height / 18))
    }
}

private struct LinkedInPhoneBackArrow: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.maxX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
        path.move(to: CGPoint(x: rect.minX + rect.height / 2, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.minX + rect.height / 2, y: rect.maxY))
        return path
    }
}

private struct LinkedInPhoneCaret: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addLines([CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.midX, y: rect.maxY)])
        path.closeSubpath()
        return path
    }
}

/// A round bubble with its tail underneath.
private struct LinkedInPhoneCommentIcon: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 7.4, y: 14.4))
        path.addCurve(to: CGPoint(x: 0.8, y: 7.6), control1: CGPoint(x: 3.4, y: 14), control2: CGPoint(x: 0.8, y: 11.4))
        path.addCurve(to: CGPoint(x: 8.4, y: 0.8), control1: CGPoint(x: 0.8, y: 3.6), control2: CGPoint(x: 4, y: 0.8))
        path.addLine(to: CGPoint(x: 10.6, y: 0.8))
        path.addCurve(to: CGPoint(x: 18.2, y: 7.6), control1: CGPoint(x: 15, y: 0.8), control2: CGPoint(x: 18.2, y: 3.6))
        path.addCurve(to: CGPoint(x: 7.4, y: 17.2), control1: CGPoint(x: 18.2, y: 12), control2: CGPoint(x: 13, y: 15))
        path.closeSubpath()
        return path.applying(CGAffineTransform(scaleX: rect.width / 19, y: rect.height / 18))
    }
}

/// A paper plane seen flat, with its fold.
private struct LinkedInPhoneSendIcon: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 0.8, y: 7.2))
        path.addLine(to: CGPoint(x: 17.2, y: 0.8))
        path.addLine(to: CGPoint(x: 11.4, y: 17.2))
        path.addLine(to: CGPoint(x: 7.6, y: 10.4))
        path.closeSubpath()
        path.move(to: CGPoint(x: 7.6, y: 10.4))
        path.addLine(to: CGPoint(x: 10, y: 8))
        return path.applying(CGAffineTransform(scaleX: rect.width / 18, y: rect.height / 18))
    }
}

/// Three bars in a rounded square.
private struct LinkedInPhoneChartIcon: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addRoundedRect(in: CGRect(x: 0.8, y: 0.8, width: 16.4, height: 16.4), cornerSize: CGSize(width: 3, height: 3))
        for (x, top) in [(5.2, 9.6), (9.0, 5.6), (12.8, 8.0)] {
            path.move(to: CGPoint(x: x, y: 12.8))
            path.addLine(to: CGPoint(x: x, y: top))
        }
        return path.applying(CGAffineTransform(scaleX: rect.width / 18, y: rect.height / 18))
    }
}

/// A briefcase with its lid drawn as a band.
private struct LinkedInPhoneJobsIcon: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addRoundedRect(in: CGRect(x: 0.8, y: 4.4, width: 18.4, height: 13.8), cornerSize: CGSize(width: 2.5, height: 2.5))
        path.move(to: CGPoint(x: 0.8, y: 8.6))
        path.addQuadCurve(to: CGPoint(x: 3.2, y: 10.8), control: CGPoint(x: 0.8, y: 10.8))
        path.addLine(to: CGPoint(x: 16.8, y: 10.8))
        path.addQuadCurve(to: CGPoint(x: 19.2, y: 8.6), control: CGPoint(x: 19.2, y: 10.8))
        path.move(to: CGPoint(x: 6.4, y: 4.4))
        path.addLine(to: CGPoint(x: 6.4, y: 2.6))
        path.addQuadCurve(to: CGPoint(x: 8.2, y: 0.8), control: CGPoint(x: 6.4, y: 0.8))
        path.addLine(to: CGPoint(x: 11.8, y: 0.8))
        path.addQuadCurve(to: CGPoint(x: 13.6, y: 2.6), control: CGPoint(x: 13.6, y: 0.8))
        path.addLine(to: CGPoint(x: 13.6, y: 4.4))
        return path.applying(CGAffineTransform(scaleX: rect.width / 20, y: rect.height / 19))
    }
}
