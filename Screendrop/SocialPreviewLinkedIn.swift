//
//  SocialPreviewLinkedIn.swift
//  Screendrop
//
//  LinkedIn's home feed with the person's post in it.
//

import SwiftUI

struct SocialPreviewLinkedIn: SocialPreviewPage {
    let media: SocialPreviewMedia
    let account: SocialPreviewAccount
    let viewport: CGSize

    @Environment(\.colorScheme) private var colorScheme

    private static let leftWidth: CGFloat = 217
    private static let feedWidth: CGFloat = 553
    private static let rightWidth: CGFloat = 313
    private static let gutter: CGFloat = 24

    private var theme: LinkedInTheme { colorScheme == .dark ? .dark : .light }
    private var showsLeft: Bool { viewport.width >= 842 }
    private var showsRight: Bool { viewport.width >= 1180 }

    var body: some View {
        VStack(spacing: 0) {
            LinkedInNav(account: account, theme: theme, width: viewport.width)
            HStack(alignment: .top, spacing: Self.gutter) {
                if showsLeft {
                    LinkedInProfile(account: account, theme: theme)
                        .frame(width: Self.leftWidth)
                        .accessibilityHidden(true)
                }
                feed.frame(width: Self.feedWidth)
                if showsRight {
                    LinkedInNews(theme: theme)
                        .frame(width: Self.rightWidth)
                        .accessibilityHidden(true)
                }
            }
            .padding(.top, Self.gutter)
            // Room for the next post to show under the person's.
            .padding(.bottom, 76)
        }
        .frame(width: viewport.width)
        .frame(minHeight: viewport.height, alignment: .top)
        .background(theme.page)
        .clipped()
    }

    private var feed: some View {
        VStack(spacing: 0) {
            LinkedInTabs(theme: theme)
                .accessibilityHidden(true)
            LinkedInComposer(account: account, theme: theme)
                .padding(.top, 8)
                .accessibilityHidden(true)
            sortLine
                .accessibilityHidden(true)
            LinkedInPost(media: media, account: account, theme: theme)
            // The next post takes no height of its own: the page's edge cuts it off.
            Color.clear
                .frame(height: 0)
                .overlay(alignment: .top) {
                    LinkedInOtherPost(theme: theme)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityHidden(true)
        }
    }

    private var sortLine: some View {
        HStack(spacing: 0) {
            theme.rule.frame(height: 1)
            Text("Sort by: \(Text("Top").fontWeight(.semibold))")
                .font(.system(size: 12))
                .foregroundStyle(theme.secondary)
                .fixedSize()
                .padding(.leading, 15)
            Image(systemName: "chevron.down")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(theme.secondary)
                .frame(width: 17, alignment: .trailing)
        }
        .frame(height: 25)
    }
}

// MARK: - Colours

struct LinkedInTheme {
    let page: Color
    let card: Color
    let border: Color
    let rule: Color
    let text: Color
    let secondary: Color
    let icon: Color
    let blue: Color
    let pillBorder: Color
    let placeholder: Color
    let video: Color
    let photo: Color
    let article: Color

    static let light = LinkedInTheme(
        page: rgb(0xF4F2EE), card: .white, border: .black.opacity(0.09), rule: .black.opacity(0.09),
        text: .black.opacity(0.9), secondary: .black.opacity(0.6), icon: .black.opacity(0.75),
        blue: rgb(0x0A66C2), pillBorder: .black.opacity(0.3), placeholder: .black.opacity(0.09),
        video: rgb(0x44712E), photo: rgb(0x0A66C2), article: rgb(0xA83D1F)
    )

    static let dark = LinkedInTheme(
        page: .black, card: rgb(0x1B1F23), border: .white.opacity(0.12), rule: .white.opacity(0.15),
        text: .white.opacity(0.9), secondary: .white.opacity(0.6), icon: .white.opacity(0.75),
        blue: rgb(0x71B7FB), pillBorder: .white.opacity(0.35), placeholder: .white.opacity(0.11),
        video: rgb(0x8FBF76), photo: rgb(0x71B7FB), article: rgb(0xF18F73)
    )

    private static func rgb(_ hex: UInt32) -> Color {
        Color(.sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255,
              blue: Double(hex & 0xFF) / 255)
    }
}

private extension View {
    func linkedInCard(_ theme: LinkedInTheme) -> some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return background(theme.card)
            .clipShape(shape)
            .overlay(shape.strokeBorder(theme.border, lineWidth: 1))
    }
}

func linkedInText(_ string: String, _ size: CGFloat, _ weight: Font.Weight = .regular, _ color: Color) -> some View {
    Text(string)
        .font(.system(size: size, weight: weight))
        .foregroundStyle(color)
        .lineLimit(1)
}

func linkedInSymbol(_ name: String, _ size: CGFloat, _ color: Color, _ weight: Font.Weight = .regular) -> some View {
    Image(systemName: name)
        .font(.system(size: size, weight: weight))
        .foregroundStyle(color)
}

/// The mark after a verified name: a ticked shield.
struct LinkedInShield: View {
    let color: Color
    let width: CGFloat

    var body: some View {
        LinkedInShieldOutline()
            .stroke(color, style: StrokeStyle(lineWidth: width * 0.12, lineCap: .round, lineJoin: .round))
            .frame(width: width, height: width * 1.1)
    }
}

private struct LinkedInShieldOutline: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 6.5, y: 0.8))
        path.addLine(to: CGPoint(x: 12.1, y: 2.7))
        path.addLine(to: CGPoint(x: 12.1, y: 7.4))
        path.addCurve(to: CGPoint(x: 6.5, y: 13.6), control1: CGPoint(x: 12.1, y: 10.4), control2: CGPoint(x: 9.7, y: 12.3))
        path.addCurve(to: CGPoint(x: 0.9, y: 7.4), control1: CGPoint(x: 3.3, y: 12.3), control2: CGPoint(x: 0.9, y: 10.4))
        path.addLine(to: CGPoint(x: 0.9, y: 2.7))
        path.closeSubpath()
        path.move(to: CGPoint(x: 4.3, y: 6.9))
        path.addLine(to: CGPoint(x: 5.9, y: 8.5))
        path.addLine(to: CGPoint(x: 8.9, y: 5.3))
        return path.applying(CGAffineTransform(scaleX: rect.width / 13, y: rect.height / 14.3))
    }
}

// MARK: - Top bar

private struct LinkedInNav: View {
    let account: SocialPreviewAccount
    let theme: LinkedInTheme
    let width: CGFloat

    private var containerWidth: CGFloat { min(1444, width - 32) }
    private var searches: Bool { width >= 1200 }
    private var labels: Bool { width >= 840 }
    private var itemWidth: CGFloat { labels ? 80 : 64 }

    var body: some View {
        HStack(spacing: 0) {
            LinkedInLogo()
                .frame(width: 35, height: 35)
            if searches {
                search
                    .padding(.leading, 12)
            } else {
                linkedInSymbol("magnifyingglass", 18, theme.icon)
                    .frame(width: 48)
            }
            Spacer(minLength: 8).frame(maxWidth: 126)
            item("Home", selected: true) {
                LinkedInHomeIcon()
                    .fill(theme.text)
                    .frame(width: 19, height: 20)
            }
            item("Network") {
                LinkedInNetworkIcon()
                    .stroke(theme.icon, style: StrokeStyle(lineWidth: 1.6, lineJoin: .round))
                    .frame(width: 22, height: 19)
            }
            item("Jobs") {
                LinkedInJobsIcon()
                    .stroke(theme.icon, style: StrokeStyle(lineWidth: 1.6, lineJoin: .round))
                    .frame(width: 21, height: 19)
            }
            item("Messaging") { linkedInSymbol("ellipsis.message", 19, theme.icon) }
            item("Notifications") { linkedInSymbol("bell", 19, theme.icon) }
            item("More", caret: true) { linkedInSymbol("line.3.horizontal", 21, theme.icon) }
            Spacer(minLength: 0)
            item("Me", caret: true) { SocialPreviewAvatar(account: account, size: 24) }
            theme.rule.frame(width: 1)
            item("For Business", caret: true, width: labels ? 108 : 64) {
                LinkedInGridIcon()
                    .fill(theme.icon)
                    .frame(width: 18, height: 18)
            }
        }
        // Where the reference has its Premium offer.
        .padding(.trailing, max(0, min(108, containerWidth - 1328)))
        .frame(width: containerWidth, height: 52)
        .frame(width: width)
        .background(theme.card)
        .overlay(alignment: .bottom) { theme.border.frame(height: 1) }
        .accessibilityHidden(true)
    }

    private var search: some View {
        HStack(spacing: 8) {
            linkedInSymbol("magnifyingglass", 13.5, theme.text, .medium)
            linkedInText("Search", 14, .regular, theme.secondary)
        }
        .padding(.leading, 17)
        .frame(width: 280, height: 35, alignment: .leading)
        .overlay(Capsule().strokeBorder(theme.pillBorder, lineWidth: 1))
    }

    private func item(
        _ label: String,
        selected: Bool = false,
        caret: Bool = false,
        width: CGFloat? = nil,
        @ViewBuilder icon: () -> some View
    ) -> some View {
        VStack(spacing: 0) {
            icon()
                .frame(height: 24)
                .padding(.top, 6)
            if labels {
                HStack(spacing: 3) {
                    linkedInText(label, 12, .regular, selected ? theme.text : theme.icon)
                    if caret {
                        linkedInSymbol("arrowtriangle.down.fill", 8, theme.icon)
                    }
                }
                .frame(height: 16)
            }
        }
        .frame(width: width ?? itemWidth)
        .frame(height: 52, alignment: labels ? .top : .center)
        .overlay(alignment: .bottom) {
            if selected {
                theme.text.frame(height: 2)
            }
        }
    }
}

private struct LinkedInLogo: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(Color(.sRGB, red: 10 / 255, green: 102 / 255, blue: 194 / 255))
            .overlay { LinkedInLetters().fill(.white) }
    }
}

/// The "in" of the logo, measured on a 118 point square.
private struct LinkedInLetters: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addEllipse(in: CGRect(x: 16, y: 14, width: 20, height: 20))
        path.addRect(CGRect(x: 17, y: 44, width: 18, height: 57))
        path.move(to: CGPoint(x: 46, y: 44))
        path.addLine(to: CGPoint(x: 63, y: 44))
        path.addLine(to: CGPoint(x: 63, y: 52))
        path.addCurve(to: CGPoint(x: 82, y: 43), control1: CGPoint(x: 67, y: 46), control2: CGPoint(x: 74, y: 43))
        path.addCurve(to: CGPoint(x: 102, y: 68), control1: CGPoint(x: 97, y: 43), control2: CGPoint(x: 102, y: 53))
        path.addLine(to: CGPoint(x: 102, y: 101))
        path.addLine(to: CGPoint(x: 84, y: 101))
        path.addLine(to: CGPoint(x: 84, y: 70))
        path.addCurve(to: CGPoint(x: 74, y: 58), control1: CGPoint(x: 84, y: 63), control2: CGPoint(x: 81, y: 58))
        path.addCurve(to: CGPoint(x: 64, y: 72), control1: CGPoint(x: 67, y: 58), control2: CGPoint(x: 64, y: 64))
        path.addLine(to: CGPoint(x: 64, y: 101))
        path.addLine(to: CGPoint(x: 46, y: 101))
        path.closeSubpath()
        return path.applying(CGAffineTransform(scaleX: rect.width / 118, y: rect.height / 118))
    }
}

/// A house with a doorway cut into its floor.
struct LinkedInHomeIcon: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 9.5, y: 0.3))
        path.addLine(to: CGPoint(x: 19, y: 8))
        path.addLine(to: CGPoint(x: 19, y: 18))
        path.addQuadCurve(to: CGPoint(x: 17, y: 20), control: CGPoint(x: 19, y: 20))
        path.addLine(to: CGPoint(x: 12.5, y: 20))
        path.addLine(to: CGPoint(x: 12.5, y: 13))
        path.addLine(to: CGPoint(x: 6.5, y: 13))
        path.addLine(to: CGPoint(x: 6.5, y: 20))
        path.addLine(to: CGPoint(x: 2, y: 20))
        path.addQuadCurve(to: CGPoint(x: 0, y: 18), control: CGPoint(x: 0, y: 20))
        path.addLine(to: CGPoint(x: 0, y: 8))
        path.closeSubpath()
        return path.applying(CGAffineTransform(scaleX: rect.width / 19, y: rect.height / 20))
    }
}

private struct LinkedInGridIcon: Shape {
    func path(in rect: CGRect) -> Path {
        let dot = rect.width * 4 / 18
        var path = Path()
        for row in 0..<3 {
            for column in 0..<3 {
                let origin = CGPoint(x: rect.minX + CGFloat(column) * dot * 1.75, y: rect.minY + CGFloat(row) * dot * 1.75)
                path.addRoundedRect(in: CGRect(origin: origin, size: CGSize(width: dot, height: dot)),
                                    cornerSize: CGSize(width: 1, height: 1))
            }
        }
        return path
    }
}

// The rest of the outline icons, drawn where SF Symbols look unlike the site's.

/// Two people side by side, the second behind.
struct LinkedInNetworkIcon: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addEllipse(in: CGRect(x: 3.4, y: 0.8, width: 7.6, height: 8.4))
        path.addPath(Path { p in
            p.move(to: CGPoint(x: 0.8, y: 18.2))
            p.addLine(to: CGPoint(x: 0.8, y: 16))
            p.addCurve(to: CGPoint(x: 7.2, y: 11.4), control1: CGPoint(x: 0.8, y: 13), control2: CGPoint(x: 3.5, y: 11.4))
            p.addCurve(to: CGPoint(x: 13.4, y: 16), control1: CGPoint(x: 10.9, y: 11.4), control2: CGPoint(x: 13.4, y: 13))
            p.addLine(to: CGPoint(x: 13.4, y: 18.2))
            p.closeSubpath()
        })
        path.addEllipse(in: CGRect(x: 13, y: 5.4, width: 5.6, height: 6))
        path.move(to: CGPoint(x: 13.4, y: 18.2))
        path.addLine(to: CGPoint(x: 21.2, y: 18.2))
        path.addLine(to: CGPoint(x: 21.2, y: 17))
        path.addCurve(to: CGPoint(x: 15.8, y: 13.4), control1: CGPoint(x: 21.2, y: 14.8), control2: CGPoint(x: 18.8, y: 13.4))
        path.addCurve(to: CGPoint(x: 12.4, y: 14.2), control1: CGPoint(x: 14.4, y: 13.4), control2: CGPoint(x: 13.2, y: 13.7))
        return path.applying(CGAffineTransform(scaleX: rect.width / 22, y: rect.height / 19))
    }
}

private struct LinkedInJobsIcon: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addRoundedRect(in: CGRect(x: 0.8, y: 4.4, width: 19.4, height: 13.8), cornerSize: CGSize(width: 3, height: 3))
        path.move(to: CGPoint(x: 0.8, y: 10.2))
        path.addLine(to: CGPoint(x: 20.2, y: 10.2))
        path.move(to: CGPoint(x: 6.8, y: 4.4))
        path.addLine(to: CGPoint(x: 6.8, y: 2.8))
        path.addQuadCurve(to: CGPoint(x: 8.8, y: 0.8), control: CGPoint(x: 6.8, y: 0.8))
        path.addLine(to: CGPoint(x: 12.2, y: 0.8))
        path.addQuadCurve(to: CGPoint(x: 14.2, y: 2.8), control: CGPoint(x: 14.2, y: 0.8))
        path.addLine(to: CGPoint(x: 14.2, y: 4.4))
        return path.applying(CGAffineTransform(scaleX: rect.width / 21, y: rect.height / 19))
    }
}

private struct LinkedInPhotoIcon: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addRoundedRect(in: CGRect(x: 0.8, y: 0.8, width: 17.4, height: 15.4), cornerSize: CGSize(width: 3, height: 3))
        path.addEllipse(in: CGRect(x: 4, y: 3.8, width: 4, height: 4))
        path.move(to: CGPoint(x: 2, y: 15.8))
        path.addLine(to: CGPoint(x: 6, y: 11.6))
        path.addLine(to: CGPoint(x: 8.8, y: 13.8))
        path.addLine(to: CGPoint(x: 13, y: 9.2))
        path.addLine(to: CGPoint(x: 18, y: 14))
        return path.applying(CGAffineTransform(scaleX: rect.width / 19, y: rect.height / 17))
    }
}

/// Two hooked arrows chasing each other.
struct LinkedInRepostIcon: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 9, y: 14.6))
        path.addLine(to: CGPoint(x: 5.4, y: 14.6))
        path.addQuadCurve(to: CGPoint(x: 3.4, y: 12.6), control: CGPoint(x: 3.4, y: 14.6))
        path.addLine(to: CGPoint(x: 3.4, y: 3.4))
        path.move(to: CGPoint(x: 0.6, y: 6.2))
        path.addLine(to: CGPoint(x: 3.4, y: 3.4))
        path.addLine(to: CGPoint(x: 6.2, y: 6.2))
        path.move(to: CGPoint(x: 9, y: 3.4))
        path.addLine(to: CGPoint(x: 12.6, y: 3.4))
        path.addQuadCurve(to: CGPoint(x: 14.6, y: 5.4), control: CGPoint(x: 14.6, y: 3.4))
        path.addLine(to: CGPoint(x: 14.6, y: 14.6))
        path.move(to: CGPoint(x: 11.8, y: 11.8))
        path.addLine(to: CGPoint(x: 14.6, y: 14.6))
        path.addLine(to: CGPoint(x: 17.4, y: 11.8))
        return path.applying(CGAffineTransform(scaleX: rect.width / 18, y: rect.height / 18))
    }
}

// MARK: - Left column

private struct LinkedInProfile: View {
    let account: SocialPreviewAccount
    let theme: LinkedInTheme

    var body: some View {
        VStack(spacing: 8) {
            profile
            numbers
        }
    }

    private var profile: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color(.sRGB, red: 0.21, green: 0.29, blue: 0.72)
                .frame(height: 56)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    linkedInText(account.name, 20, .semibold, theme.text)
                    LinkedInShield(color: theme.icon, width: 13)
                }
                .frame(height: 24)
                VStack(alignment: .leading, spacing: 7) {
                    SocialPreviewPlaceholder(width: 176, height: 8, color: theme.placeholder)
                    SocialPreviewPlaceholder(width: 148, height: 8, color: theme.placeholder)
                }
                .padding(.top, 7)
                SocialPreviewPlaceholder(width: 108, height: 8, color: theme.placeholder)
                    .padding(.top, 10)
                HStack(spacing: 8) {
                    SocialPreviewPlaceholder(width: 22, height: 22, radius: 3, color: theme.placeholder)
                    SocialPreviewPlaceholder(width: 72, height: 9, color: theme.placeholder)
                }
                .padding(.top, 14)
            }
            .padding(.horizontal, 17)
            // The lower half of the picture lies over this.
            .padding(.top, 66)
            .padding(.bottom, 14)
        }
        .overlay(alignment: .topLeading) {
            SocialPreviewAvatar(account: account, size: 75)
                .padding(1.5)
                .background(theme.card, in: Circle())
                .padding(.leading, 17)
                .padding(.top, 34)
        }
        .linkedInCard(theme)
    }

    private var numbers: some View {
        VStack(spacing: 0) {
            row("Profile viewers", "128")
            theme.rule.frame(height: 1)
            row("Post impressions", "846")
        }
        .padding(.horizontal, 17)
        .padding(.vertical, 6)
        .linkedInCard(theme)
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            linkedInText(label, 12, .medium, theme.text)
            Spacer()
            linkedInText(value, 16, .bold, theme.blue)
        }
        .frame(height: 48)
    }
}

// MARK: - Feed

private struct LinkedInTabs: View {
    let theme: LinkedInTheme

    var body: some View {
        HStack(spacing: 0) {
            linkedInText("For you", 14, .semibold, theme.text)
                .frame(width: 82, height: 41)
                .overlay(alignment: .bottom) { theme.text.frame(height: 2) }
            linkedInText("Network", 14, .semibold, theme.text)
                .frame(width: 90, height: 41)
            Spacer()
        }
        .padding(.leading, 16)
        .linkedInCard(theme)
    }
}

private struct LinkedInComposer: View {
    let account: SocialPreviewAccount
    let theme: LinkedInTheme

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                SocialPreviewAvatar(account: account, size: 48)
                linkedInText("Start a post", 14, .semibold, theme.text)
                    .padding(.leading, 21)
                    .frame(maxWidth: .infinity, minHeight: 47, maxHeight: 47, alignment: .leading)
                    .overlay(Capsule().strokeBorder(theme.pillBorder, lineWidth: 1))
            }
            .padding(.leading, 16)
            .padding(.trailing, 16)
            .padding(.top, 11)
            ZStack {
                action("Video", center: 96) {
                    RoundedRectangle(cornerRadius: 3.5)
                        .strokeBorder(theme.video, lineWidth: 1.6)
                        .overlay {
                            linkedInSymbol("play.fill", 8, theme.video)
                                .offset(x: 0.5)
                        }
                        .frame(width: 18, height: 17)
                }
                action("Photo", center: 253) {
                    LinkedInPhotoIcon()
                        .stroke(theme.photo, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                        .frame(width: 19, height: 17)
                }
                action("Write article", center: 435) {
                    LinkedInArticleIcon()
                        .stroke(theme.article, lineWidth: 1.6)
                        .frame(width: 19, height: 17)
                }
            }
            .frame(height: 58)
        }
        .linkedInCard(theme)
    }

    private func action(_ label: String, center: CGFloat, @ViewBuilder icon: () -> some View) -> some View {
        HStack(spacing: 8) {
            icon()
            linkedInText(label, 14, .semibold, theme.icon)
        }
        .position(x: center, y: 28)
    }
}

/// A picture beside lines of text, between two rules.
private struct LinkedInArticleIcon: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for y in [0.8, 16.2] {
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: 19, y: y))
        }
        path.addRoundedRect(in: CGRect(x: 0.8, y: 4.8, width: 8.4, height: 7.4), cornerSize: CGSize(width: 1.5, height: 1.5))
        for y in [5.0, 8.5, 12.0] {
            path.move(to: CGPoint(x: 12, y: y))
            path.addLine(to: CGPoint(x: 19, y: y))
        }
        return path.applying(CGAffineTransform(scaleX: rect.width / 19, y: rect.height / 17))
    }
}

private struct LinkedInPost: View {
    let media: SocialPreviewMedia
    let account: SocialPreviewAccount
    let theme: LinkedInTheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            linkedInText("Here's what I've been working on.", 14, .regular, theme.text)
                .frame(height: 20)
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 9)
            picture
            actions
        }
        .linkedInCard(theme)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Your post as it looks on LinkedIn")
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 8) {
            SocialPreviewAvatar(account: account, size: 48)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    linkedInText(account.name, 15, .semibold, theme.text)
                    LinkedInShield(color: theme.icon, width: 12)
                    linkedInText("• You", 12, .regular, theme.secondary)
                        .fixedSize()
                }
                .frame(height: 19)
                SocialPreviewPlaceholder(width: 232, height: 8, color: theme.placeholder)
                    .frame(height: 16)
                HStack(spacing: 4) {
                    linkedInText("Now •", 12, .regular, theme.secondary)
                    linkedInSymbol("globe.americas.fill", 12, theme.secondary)
                }
                .frame(height: 16)
            }
            Spacer(minLength: 8)
            linkedInSymbol("ellipsis", 16, theme.icon, .bold)
                .frame(width: 32, height: 32)
        }
        .padding(.leading, 13)
        .padding(.trailing, 12)
        .padding(.top, 12)
    }

    private var picture: some View {
        SocialPreviewPicture(media: media, framing: SocialPreviewSite.linkedIn.framing(for: media))
            .overlay {
                if let length = media.durationText() {
                    ZStack {
                        Circle()
                            .fill(.black.opacity(0.6))
                            .frame(width: 64, height: 64)
                        linkedInSymbol("play.fill", 26, .white)
                            .offset(x: 2)
                    }
                    Text(length)
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 4))
                        .padding(12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                }
            }
            // The card's border stays outside the picture's sides.
            .padding(.horizontal, 1)
    }

    private var actions: some View {
        HStack(spacing: 0) {
            SocialPreviewAvatar(account: account, size: 24)
            linkedInSymbol("arrowtriangle.down.fill", 7.5, theme.text)
                .padding(.leading, 7)
            reaction("hand.thumbsup", "48").padding(.leading, 17)
            reaction("message", "6").padding(.leading, 17)
            HStack(spacing: 4) {
                LinkedInRepostIcon()
                    .stroke(theme.icon, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                    .frame(width: 18, height: 18)
                linkedInText("2", 14, .medium, theme.secondary)
            }
            .padding(.leading, 17)
            linkedInSymbol("paperplane", 17, theme.icon)
                .padding(.leading, 18)
            Spacer()
            HStack(spacing: -3) {
                badge("hand.thumbsup.fill", Color(.sRGB, red: 0.22, green: 0.54, blue: 0.82))
                badge("heart.fill", Color(.sRGB, red: 0.87, green: 0.44, blue: 0.3))
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 13)
        .frame(height: 45)
    }

    private func reaction(_ symbol: String, _ count: String) -> some View {
        HStack(spacing: 4) {
            linkedInSymbol(symbol, 17, theme.icon)
            linkedInText(count, 14, .medium, theme.secondary)
        }
    }

    private func badge(_ symbol: String, _ color: Color) -> some View {
        linkedInSymbol(symbol, 8, .white)
            .frame(width: 16, height: 16)
            .background(color, in: Circle())
            .overlay(Circle().strokeBorder(theme.card, lineWidth: 1))
    }
}

private struct LinkedInOtherPost: View {
    let theme: LinkedInTheme

    var body: some View {
        VStack(spacing: 0) {
            theme.rule
                .frame(height: 1)
                .padding(.top, 5.5)
                .padding(.bottom, 5.5)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(theme.placeholder)
                        .frame(width: 48, height: 48)
                    VStack(alignment: .leading, spacing: 8) {
                        SocialPreviewPlaceholder(width: 128, height: 10, color: theme.placeholder)
                        SocialPreviewPlaceholder(width: 196, height: 8, color: theme.placeholder)
                        SocialPreviewPlaceholder(width: 52, height: 8, color: theme.placeholder)
                    }
                    Spacer()
                }
                .padding(.top, 12)
                VStack(alignment: .leading, spacing: 11) {
                    SocialPreviewPlaceholder(width: 500, height: 9, color: theme.placeholder)
                    SocialPreviewPlaceholder(width: 342, height: 9, color: theme.placeholder)
                }
                .padding(.top, 18)
                SocialPreviewPlaceholder(height: 220, radius: 6, color: theme.placeholder)
                    .padding(.top, 16)
                    .padding(.bottom, 12)
            }
            .padding(.horizontal, 13)
            .linkedInCard(theme)
        }
    }
}

// MARK: - Right column

private struct LinkedInNews: View {
    let theme: LinkedInTheme

    /// The widths of each made-up story's headline and details.
    private static let stories: [(CGFloat, CGFloat)] = [(248, 112), (274, 112), (206, 112), (262, 44), (222, 124)]

    var body: some View {
        VStack(spacing: 16) {
            news
            footer
        }
    }

    private var news: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                linkedInText("LinkedIn News", 19, .semibold, theme.text)
                Spacer()
                linkedInSymbol("info.square", 13, theme.icon, .medium)
            }
            .frame(height: 26)
            .padding(.trailing, 2)
            linkedInText("Top stories", 16, .semibold, theme.secondary)
                .frame(height: 20)
                .padding(.top, 11)
                .padding(.bottom, 3)
            ForEach(Array(Self.stories.enumerated()), id: \.offset) { _, story in
                VStack(alignment: .leading, spacing: 10) {
                    SocialPreviewPlaceholder(width: story.0, height: 10, color: theme.placeholder)
                    SocialPreviewPlaceholder(width: story.1, height: 8, color: theme.placeholder)
                }
                .frame(height: 48)
            }
            HStack(spacing: 6) {
                linkedInText("Show more news", 14, .semibold, theme.icon)
                linkedInSymbol("chevron.down", 11, theme.icon, .semibold)
            }
            .frame(height: 32)
            }
        .padding(.horizontal, 21)
        .padding(.top, 13.5)
        .padding(.bottom, 9)
        .linkedInCard(theme)
    }

    private var footer: some View {
        VStack(spacing: 10) {
            links(["About", "Accessibility", "Help Center"])
            links(["Privacy & Terms ▾", "Ad Choices", "Advertising"])
            links(["Business Services ▾", "Get the LinkedIn app"])
            links(["More"])
        }
    }

    private func links(_ titles: [String]) -> some View {
        HStack(spacing: 17) {
            ForEach(titles, id: \.self) { linkedInText($0, 12, .regular, theme.secondary) }
        }
        .frame(height: 14)
    }
}
