//
//  SocialPreviewYouTubePhone.swift
//  Screendrop
//
//  YouTube's iPhone app on its home tab: the topics, then a feed of cards
//  with the person's video first and the neighbours after it.
//

import AppKit
import SwiftUI

struct SocialPreviewYouTubePhone: SocialPreviewPhonePage {
    let media: SocialPreviewMedia
    let account: SocialPreviewAccount
    let screenHeight: CGFloat

    @Environment(\.colorScheme) private var colorScheme

    private var colors: YouTubePhoneColors { colorScheme == .dark ? .dark : .light }

    var body: some View {
        SocialPreviewPhone(
            screenHeight: screenHeight,
            headerGround: colors.header,
            ground: colors.gap,
            footerClearance: YouTubePhoneTabBar.clearance
        ) {
            VStack(spacing: 0) {
                YouTubePhoneTopBar(colors: colors)
                YouTubePhoneTopics(colors: colors)
            }
            .accessibilityHidden(true)
        } content: {
            feed
        } footer: {
            YouTubePhoneTabBar(account: account, colors: colors)
                .accessibilityHidden(true)
        }
    }

    private var feed: some View {
        VStack(spacing: 20) {
            YouTubePhoneCard(
                picture: .own(media),
                title: media.title,
                handle: "@\(account.handle)",
                views: "128",
                age: "2 min ago",
                duration: media.durationText(),
                avatar: .account(account),
                colors: colors
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(media.title), \(account.name)")

            ForEach(SocialPreviewNeighbour.all) { neighbour in
                YouTubePhoneCard(
                    picture: .neighbour(neighbour.picture),
                    title: neighbour.title,
                    handle: "@" + neighbour.channel.lowercased().filter { $0.isLetter || $0.isNumber },
                    views: neighbour.views,
                    age: neighbour.age,
                    duration: neighbour.duration,
                    avatar: .initial(String(neighbour.channel.prefix(1)), neighbour.tint),
                    colors: colors
                )
                .accessibilityHidden(true)
            }
        }
        .padding(.top, 5.5)
    }
}

// MARK: - Colours

private struct YouTubePhoneColors {
    /// The desktop page's colours, for what the two share.
    let base: YouTubeColors
    let header: Color
    let card: Color
    let gap: Color
    let selectedTopic: Color
    let selectedTab: Color

    static let light = YouTubePhoneColors(
        base: .light, header: .youTube(0xF9F9F9), card: .youTube(0xFFFFFF), gap: .youTube(0xF2F2F5),
        selectedTopic: .youTube(0xEEEEEE), selectedTab: Color.black.opacity(0.08)
    )

    static let dark = YouTubePhoneColors(
        base: .dark, header: .youTube(0x0F0F0F), card: .youTube(0x0F0F0F), gap: .youTube(0x000000),
        selectedTopic: .youTube(0x272727), selectedTab: Color.white.opacity(0.14)
    )
}

// MARK: - Header

private struct YouTubePhoneTopBar: View {
    let colors: YouTubePhoneColors

    private var ink: Color { colors.base.text }

    var body: some View {
        ZStack {
            logo
                .frame(width: 393 - 16, alignment: .leading)
                .position(x: 393 / 2 + 8, y: 22)
            YouTubePhoneBell()
                .stroke(ink, style: StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round))
                .frame(width: 18.3, height: 21.6)
                .position(x: 320.8, y: 22)
            YouTubePhoneSearch()
                .stroke(ink, style: StrokeStyle(lineWidth: 1.9, lineCap: .round))
                .frame(width: 20, height: 20)
                .position(x: 365.1, y: 22)
        }
        .frame(width: 393, height: 44)
    }

    private var logo: some View {
        HStack(spacing: 2.5) {
            ZStack {
                YouTubeLogoShape()
                    .fill(Color.youTube(0xFF0033))
                YouTubeTriangle()
                    .fill(.white)
                    .frame(width: 8.2, height: 9.2)
                    .offset(x: 0.5)
            }
            .frame(width: 29, height: 20.5)
            Text("YouTube")
                .font(.system(size: 23, weight: .bold).width(.compressed))
                .tracking(-0.2)
                .foregroundStyle(ink)
                .fixedSize()
        }
    }
}

private struct YouTubePhoneTopics: View {
    let colors: YouTubePhoneColors

    var body: some View {
        HStack(spacing: 0) {
            YouTubePhonePlus()
                .stroke(colors.base.text, style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
                .frame(width: 12.4, height: 12.4)
                .frame(width: 40, alignment: .leading)
                .offset(x: 18.7)
            topic("Home")
                .padding(.horizontal, 10.5)
                .frame(height: 36)
                .background(colors.selectedTopic, in: Capsule())
            HStack(spacing: 17.1) {
                ForEach(["Subs", "Music", "Live", "Podcasts", "More"], id: \.self, content: topic)
            }
            .padding(.leading, 6)
        }
        .fixedSize()
        .frame(width: 393, height: 49, alignment: .leading)
        .offset(y: 0.5)
        .clipped()
    }

    private func topic(_ name: String) -> some View {
        Text(name)
            .font(.system(size: 15.7, weight: .medium))
            .foregroundStyle(colors.base.text)
    }
}

// MARK: - Cards

private struct YouTubePhoneCard: View {
    enum Picture {
        case own(SocialPreviewMedia)
        case neighbour(NSImage?)
    }

    enum Avatar {
        case account(SocialPreviewAccount)
        case initial(String, Color)
    }

    let picture: Picture
    let title: String
    let handle: String
    let views: String
    let age: String
    let duration: String?
    let avatar: Avatar
    let colors: YouTubePhoneColors

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            thumbnail
                .frame(width: 393, height: 393 * 9 / 16)
                .overlay(alignment: .bottomTrailing) { badge }
            Text(title)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(colors.base.text)
                .lineSpacing(1)
                .lineLimit(2)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
                .padding(.top, 13)
            details
                .padding(.top, 12)
                .padding(.bottom, 18)
        }
        .frame(width: 393, alignment: .leading)
        .background(colors.card)
        .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 13, bottomTrailingRadius: 13))
    }

    @ViewBuilder private var thumbnail: some View {
        switch picture {
        case .own(let media):
            SocialPreviewPicture(media: media, framing: SocialPreviewSite.youTube.framing(for: media))
        case .neighbour(let picture):
            colors.base.placeholder
                .overlay {
                    if let picture {
                        Image(nsImage: picture)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fill)
                    }
                }
                .clipped()
        }
    }

    @ViewBuilder private var badge: some View {
        if let duration {
            Text(duration)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .fixedSize()
                .padding(.horizontal, 7)
                .frame(minWidth: 38.8, minHeight: 19.6)
                .background(Color.black.opacity(0.4), in: Capsule())
                .padding([.trailing, .bottom], 8)
        }
    }

    private var details: some View {
        HStack(spacing: 0) {
            avatarView
                .padding(.leading, 16)
                .padding(.trailing, 9)
            VStack(alignment: .leading, spacing: 3.6) {
                Text(handle)
                    .lineLimit(1)
                statistics
            }
            .font(.system(size: 13.75))
            .foregroundStyle(colors.base.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .offset(y: -0.3)
            HStack(spacing: 0) {
                icon(YouTubePhoneLike(), width: 16.2, height: 17.3)
                icon(YouTubePhoneComment(), width: 17.3, height: 17)
                icon(YouTubePhoneBookmark(), width: 14.2, height: 16.4)
                YouTubePhoneDots()
                    .fill(colors.base.text)
                    .frame(width: 13.2, height: 3.1)
                    .frame(width: 40, height: 36)
            }
            .padding(.leading, 6)
            .padding(.trailing, 6.2)
        }
        .frame(height: 36)
    }

    private var statistics: some View {
        HStack(spacing: 0) {
            YouTubeTriangle()
                .stroke(colors.base.secondary, style: StrokeStyle(lineWidth: 1.15, lineJoin: .round))
                .frame(width: 7, height: 8)
                .padding(.leading, 2)
                .padding(.trailing, 4.5)
                .offset(y: 0.3)
            Text(views)
            Text(age)
                .padding(.leading, 13)
        }
        .fixedSize()
    }

    private func icon(_ shape: some Shape, width: CGFloat, height: CGFloat) -> some View {
        shape
            .stroke(colors.base.text, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            .frame(width: width, height: height)
            .frame(width: 40, height: 36)
    }

    @ViewBuilder private var avatarView: some View {
        switch avatar {
        case .account(let account):
            SocialPreviewAvatar(account: account, size: 36)
        case .initial(let initial, let tint):
            Circle()
                .fill(tint)
                .frame(width: 36, height: 36)
                .overlay {
                    Text(initial)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.white)
                }
        }
    }
}

// MARK: - Tab bar

private struct YouTubePhoneTabBar: View {
    static let height: CGFloat = 52
    static let bottom: CGFloat = 34
    static let clearance = height + bottom + 8

    let account: SocialPreviewAccount
    let colors: YouTubePhoneColors

    private var ink: Color { colors.base.text }

    var body: some View {
        HStack(spacing: 0) {
            tab {
                YouTubeHomeShape()
                    .fill(ink)
                    .overlay {
                        YouTubeHomeShape()
                            .stroke(ink, style: StrokeStyle(lineWidth: 1, lineJoin: .round))
                    }
                    .frame(width: 20.6, height: 18.6)
            }
            .background {
                Capsule()
                    .fill(colors.selectedTab)
                    .frame(width: 82, height: 44)
            }
            tab {
                ZStack {
                    YouTubeShortsShape()
                        .stroke(ink, style: StrokeStyle(lineWidth: 2, lineJoin: .round))
                    YouTubeTriangle()
                        .fill(ink)
                        .frame(width: 5.5, height: 6.5)
                        .offset(x: 0.5)
                }
                .frame(width: 17.5, height: 22)
            }
            tab {
                ZStack {
                    Circle()
                        .strokeBorder(ink, lineWidth: 2)
                        .frame(width: 21.7, height: 21.7)
                    YouTubePhonePlus()
                        .stroke(ink, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .frame(width: 9, height: 9)
                }
            }
            tab {
                SocialPreviewAvatar(account: account, size: 24)
            }
        }
        .frame(height: Self.height)
        .socialPreviewPhoneGlass()
        .padding(.bottom, Self.bottom)
    }

    private func tab(@ViewBuilder icon: () -> some View) -> some View {
        icon()
            .frame(width: 89.8, height: Self.height)
    }
}

// MARK: - Icons

private struct YouTubePhoneBell: Shape {
    func path(in rect: CGRect) -> Path {
        let p = YouTubePhoneGrid(rect: rect, width: 18.3, height: 21.6)
        var path = Path()
        path.move(to: p(2.6, 11.7))
        path.addLine(to: p(2.6, 7.3))
        path.addCurve(to: p(9.15, 0.9), control1: p(2.6, 3.4), control2: p(5.4, 0.9))
        path.addCurve(to: p(15.7, 7.3), control1: p(12.9, 0.9), control2: p(15.7, 3.4))
        path.addLine(to: p(15.7, 11.7))
        path.addLine(to: p(17.4, 14.6))
        path.addQuadCurve(to: p(16.4, 16.3), control: p(18, 16.3))
        path.addLine(to: p(1.9, 16.3))
        path.addQuadCurve(to: p(0.9, 14.6), control: p(0.3, 16.3))
        path.closeSubpath()
        path.move(to: p(6.3, 17))
        path.addCurve(to: p(9.15, 20.6), control1: p(6.3, 19.2), control2: p(7.4, 20.6))
        path.addCurve(to: p(12, 17), control1: p(10.9, 20.6), control2: p(12, 19.2))
        return path
    }
}

private struct YouTubePhoneSearch: Shape {
    func path(in rect: CGRect) -> Path {
        let p = YouTubePhoneGrid(rect: rect, width: 20, height: 20)
        var path = Path()
        path.addEllipse(in: CGRect(origin: p(1, 1), size: CGSize(width: rect.width * 0.8, height: rect.height * 0.8)))
        path.move(to: p(14.6, 14.6))
        path.addLine(to: p(19, 19))
        return path
    }
}

private struct YouTubePhonePlus: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        return path
    }
}

private struct YouTubePhoneLike: Shape {
    func path(in rect: CGRect) -> Path {
        let p = YouTubePhoneGrid(rect: rect, width: 16.2, height: 17.3)
        var path = Path()
        path.move(to: p(0.3, 8.6))
        path.addLine(to: p(3.4, 8.6))
        path.addLine(to: p(7, 0.3))
        path.addCurve(to: p(10, 3), control1: p(9, 0.3), control2: p(10, 1.2))
        path.addLine(to: p(8.8, 7.1))
        path.addLine(to: p(13.6, 7.1))
        path.addCurve(to: p(15.6, 9.2), control1: p(15, 7.1), control2: p(15.9, 8))
        path.addCurve(to: p(14.7, 11.8), control1: p(15.9, 10.2), control2: p(15.6, 11.2))
        path.addCurve(to: p(13.8, 14.3), control1: p(15.1, 12.8), control2: p(14.7, 13.8))
        path.addCurve(to: p(11.6, 16.9), control1: p(13.9, 15.8), control2: p(13, 16.9))
        path.addLine(to: p(7.4, 16.9))
        path.addCurve(to: p(3.3, 15.2), control1: p(5.8, 16.9), control2: p(4.6, 15.2))
        path.addLine(to: p(0.3, 15.2))
        path.closeSubpath()
        return path
    }
}

/// A speech bubble holding two lines of text.
private struct YouTubePhoneComment: Shape {
    func path(in rect: CGRect) -> Path {
        let p = YouTubePhoneGrid(rect: rect, width: 17.3, height: 17)
        var path = Path()
        path.move(to: p(5, 13.4))
        path.addLine(to: p(3, 13.4))
        path.addQuadCurve(to: p(0.3, 10.7), control: p(0.3, 13.4))
        path.addLine(to: p(0.3, 3))
        path.addQuadCurve(to: p(3, 0.3), control: p(0.3, 0.3))
        path.addLine(to: p(14.3, 0.3))
        path.addQuadCurve(to: p(17, 3), control: p(17, 0.3))
        path.addLine(to: p(17, 10.7))
        path.addQuadCurve(to: p(14.3, 13.4), control: p(17, 13.4))
        path.addLine(to: p(10, 13.4))
        path.addLine(to: p(5.2, 16.5))
        path.addLine(to: p(5, 13.4))
        path.closeSubpath()
        path.move(to: p(4.5, 5))
        path.addLine(to: p(12.8, 5))
        path.move(to: p(4.5, 8.4))
        path.addLine(to: p(9.6, 8.4))
        return path
    }
}

private struct YouTubePhoneBookmark: Shape {
    func path(in rect: CGRect) -> Path {
        let p = YouTubePhoneGrid(rect: rect, width: 14.2, height: 16.4)
        var path = Path()
        path.move(to: p(0.5, 0.3))
        path.addLine(to: p(13.7, 0.3))
        path.addLine(to: p(13.7, 16.1))
        path.addLine(to: p(7.1, 11.9))
        path.addLine(to: p(0.5, 16.1))
        path.closeSubpath()
        return path
    }
}

private struct YouTubePhoneDots: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for column in 0..<3 {
            let x = rect.minX + CGFloat(column) * (rect.width - rect.height) / 2
            path.addEllipse(in: CGRect(x: x, y: rect.minY, width: rect.height, height: rect.height))
        }
        return path
    }
}

/// Maps an icon's own measurements onto the frame it is drawn in.
private struct YouTubePhoneGrid {
    let rect: CGRect
    let width: CGFloat
    let height: CGFloat

    func callAsFunction(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: rect.minX + x / width * rect.width, y: rect.minY + y / height * rect.height)
    }
}
