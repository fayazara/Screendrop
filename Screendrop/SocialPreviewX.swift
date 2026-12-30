//
//  SocialPreviewX.swift
//  Screendrop
//
//  The person's post on its own page on X: the nav rail, the post with its
//  replies, and the right rail. Measurements are CSS pixels at a 1731 wide
//  window.
//

import SwiftUI

struct SocialPreviewX: SocialPreviewPage {
    let media: SocialPreviewMedia
    let account: SocialPreviewAccount
    let viewport: CGSize

    @Environment(\.colorScheme) private var colorScheme

    private static let columnWidth: CGFloat = 600
    private static let text = "Here's what I've been working on."

    var body: some View {
        let layout = XLayout(width: viewport.width)
        let theme = XTheme(dark: colorScheme == .dark)
        HStack(alignment: .top, spacing: 0) {
            Color.clear.frame(width: layout.columnX - layout.navWidth, height: 1)
            column(theme)
                .frame(width: Self.columnWidth)
                .frame(minHeight: viewport.height, alignment: .top)
                .overlay(alignment: .leading) { theme.border.frame(width: 1) }
                .overlay(alignment: .trailing) { theme.border.frame(width: 1) }
            if let railWidth = layout.railWidth {
                XRightRail(account: account, theme: theme)
                    .frame(width: railWidth)
                    .padding(.leading, XLayout.railGap)
                    .accessibilityHidden(true)
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, layout.navWidth)
        .frame(width: viewport.width, alignment: .leading)
        .frame(minHeight: viewport.height, alignment: .top)
        // The nav is the window's height, not the page's, so the account is
        // at the bottom of the window as it first shows.
        .overlay(alignment: .topLeading) {
            XNavRail(account: account, theme: theme, collapsed: layout.collapsed, height: viewport.height)
                .frame(width: layout.navWidth, height: viewport.height, alignment: .top)
                .offset(x: layout.columnX - layout.navWidth)
                .accessibilityHidden(true)
        }
        .background(theme.background)
        .foregroundStyle(theme.text)
    }

    // MARK: Centre column

    private func column(_ theme: XTheme) -> some View {
        VStack(spacing: 0) {
            header
            post(theme)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Post by \(account.name): \(Self.text)")
            Group {
                replyBox(theme)
                XReply(theme: theme, widths: [128, 92], lines: [330])
                XReply(theme: theme, widths: [96, 78], lines: [468, 214])
            }
            .accessibilityHidden(true)
        }
    }

    private var header: some View {
        ZStack {
            Text("Post")
                .font(.system(size: 17, weight: .bold))
            XBackChevron()
                .stroke(style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                .frame(width: 7, height: 13)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 23)
        }
        .frame(height: 53)
        .accessibilityHidden(true)
    }

    private func post(_ theme: XTheme) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                SocialPreviewAvatar(account: account, size: 40)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 3) {
                        Text(account.name).font(.system(size: 15, weight: .bold)).lineLimit(1)
                        XVerifiedBadge(size: 16)
                    }
                    .frame(height: 20)
                    Text("@\(account.handle)")
                        .font(.system(size: 15))
                        .foregroundStyle(theme.secondary)
                        .lineLimit(1)
                        .frame(height: 20)
                }
                Spacer(minLength: 12)
                XIcon(.grok, size: 18)
                    .foregroundStyle(theme.secondary)
                    .padding(.trailing, 16)
                XDots(size: 3, spacing: 2.5)
                    .foregroundStyle(theme.secondary)
                    .opacity(0.6)
            }
            .padding(.trailing, 8)

            Text(Self.text)
                .font(.system(size: 17))
                .frame(height: 24)
                .padding(.top, 13)

            picture(theme)
                .padding(.top, 13)

            XDateLine(theme: theme)
                .padding(.top, 13)

            actions(theme)
                .frame(height: 20)
                .padding(.top, 20)

            HStack(spacing: 4) {
                Text("Relevant")
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                Spacer()
                Text("View activity")
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold))
            }
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(theme.secondary)
            .frame(height: 20)
            .padding(.top, 15)
            .padding(.bottom, 15)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .overlay(alignment: .bottom) { theme.border.frame(height: 1) }
    }

    private func picture(_ theme: XTheme) -> some View {
        let framing = SocialPreviewSite.x.framing(for: media)
        // Never taller than 510: it narrows instead, keeping its shape.
        let width = min(Self.columnWidth - 32, 510 * framing.aspect)
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return SocialPreviewPicture(media: media, framing: framing)
            .frame(width: width, height: width / framing.aspect)
            .clipShape(shape)
            .overlay { shape.strokeBorder(theme.pictureBorder, lineWidth: 1) }
            .overlay {
                if media.duration != nil {
                    XPlayButton()
                }
            }
            .overlay(alignment: .bottomLeading) {
                if let duration = media.durationText(padsMinutes: true) {
                    Text(duration)
                        .font(.system(size: 13, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .frame(height: 19)
                        .background(Color.black.opacity(0.77), in: RoundedRectangle(cornerRadius: 4))
                        .padding(12)
                }
            }
    }

    private func actions(_ theme: XTheme) -> some View {
        XRow {
            XAction(icon: .reply, count: "4").offset(x: 4.5)
            XAction(icon: .repost, count: "7").offset(x: 165)
            XAction(icon: .like, count: "58").offset(x: 324)
            XAction(icon: .bookmark, count: "12").offset(x: 483.5)
            XIcon(.share, size: 19).offset(x: 546)
        }
        .foregroundStyle(theme.secondary)
    }

    private func replyBox(_ theme: XTheme) -> some View {
        HStack(spacing: 12) {
            SocialPreviewAvatar(account: account, size: 40)
            Text("Post your reply")
                .font(.system(size: 17))
                .foregroundStyle(theme.secondary)
            Spacer()
            Text("Reply")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(theme.replyText)
                .frame(width: 72, height: 36)
                .background(theme.replyFill, in: Capsule())
        }
        .padding(.horizontal, 16)
        .frame(height: 93)
        .overlay(alignment: .bottom) { theme.border.frame(height: 1) }
    }
}

// MARK: - Layout and colours

private struct XLayout {
    static let railGap: CGFloat = 25

    let collapsed: Bool
    let navWidth: CGFloat
    let railWidth: CGFloat?
    /// The centre column's leading edge.
    let columnX: CGFloat

    init(width: CGFloat) {
        collapsed = width < 1265
        navWidth = collapsed ? 88 : 275
        railWidth = width >= 1005
            ? min(376, max(290, width - navWidth - 600 - Self.railGap - 12))
            : nil
        // What the column and rail claim of the page. The nav and this share
        // what is left over, which puts the column left of centre.
        var main: CGFloat = 600
        if let railWidth { main += Self.railGap + railWidth + (collapsed ? 0 : 42) }
        columnX = (navWidth + max(0, (width - navWidth - main) / 2)).rounded()
    }
}

struct XTheme {
    let background: Color
    let text: Color
    let secondary: Color
    let border: Color
    let cardBorder: Color
    let pictureBorder: Color
    let search: Color
    let postFill: Color
    let postText: Color
    let replyFill: Color
    let replyText: Color
    let placeholder: Color
    static let blue = Color(xHex: 0x1D9BF0)

    init(dark: Bool) {
        background = Color(xHex: dark ? 0x000000 : 0xFFFFFF)
        text = Color(xHex: dark ? 0xE7E9EA : 0x0F1419)
        secondary = Color(xHex: dark ? 0x71767B : 0x536471)
        border = Color(xHex: dark ? 0x2F3336 : 0xEFF3F4)
        cardBorder = Color(xHex: dark ? 0x2F3336 : 0xEFF1F1)
        pictureBorder = Color(xHex: dark ? 0x2F3336 : 0xCFD9DE)
        search = Color(xHex: dark ? 0x202327 : 0xF5F5F5)
        postFill = Color(xHex: dark ? 0xEFF3F4 : 0x141414)
        postText = Color(xHex: dark ? 0x0F1419 : 0xFFFFFF)
        replyFill = Color(xHex: dark ? 0x787A7A : 0x5B5B5B)
        replyText = Color(xHex: dark ? 0x000000 : 0xFFFFFF)
        placeholder = Color(xHex: dark ? 0x25292D : 0xE6EAEC)
    }
}

extension Color {
    init(xHex hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

// MARK: - Nav rail

private struct XNavRail: View {
    let account: SocialPreviewAccount
    let theme: XTheme
    let collapsed: Bool
    let height: CGFloat

    private static let items: [(XIcon.Kind, String)] = [
        (.home, "Home"), (.search, "Explore"), (.bell, "Notifications"), (.chat, "Chat"),
        (.call, "Calls"), (.grok, "Grok"), (.seal, "Subscription"), (.money, "Money"),
        (.bookmark, "History"), (.rocket, "Creator Studio"), (.article, "Articles"),
        (.profile, "Profile"), (.more, "More"),
    ]

    var body: some View {
        // A short window drops items into More, as the site does.
        let room = Int((height - 68.5 - 60 - 76) / 48)
        let count = min(Self.items.count, max(4, room))
        let shown = count == Self.items.count
            ? Self.items
            : Array(Self.items.prefix(count - 1)) + [Self.items[Self.items.count - 1]]

        VStack(alignment: collapsed ? .center : .leading, spacing: 0) {
            XLogo()
                .fill(style: FillStyle(eoFill: true))
                .frame(width: 30, height: 30)
                .frame(width: 26)
                .padding(.leading, collapsed ? 0 : 24)
                .frame(height: 57)
                .padding(.bottom, 11.5)

            ForEach(shown, id: \.1) { kind, label in
                HStack(spacing: 21) {
                    XIcon(kind, size: 27.5)
                        .frame(width: 26)
                    if !collapsed {
                        Text(label)
                            .font(.system(size: 17, weight: .semibold))
                            .fixedSize()
                    }
                }
                .padding(.leading, collapsed ? 0 : 23)
                .frame(height: 48.2)
            }

            Group {
                if collapsed {
                    XIcon(.compose, size: 24)
                        .foregroundStyle(theme.postText)
                        .frame(width: 50, height: 50)
                        .background(theme.postFill, in: Circle())
                } else {
                    Text("Post")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(theme.postText)
                        .frame(width: 232.5, height: 48)
                        .background(theme.postFill, in: Capsule())
                        .padding(.leading, 12)
                }
            }
            .padding(.top, 12)
        }
        .frame(width: collapsed ? 88 : 257, alignment: collapsed ? .center : .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .bottomLeading) { accountRow }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var accountRow: some View {
        HStack(spacing: 12) {
            SocialPreviewAvatar(account: account, size: 40)
            if !collapsed {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 3) {
                        Text(account.name).font(.system(size: 15, weight: .bold)).lineLimit(1)
                        XVerifiedBadge(size: 16)
                    }
                    .frame(height: 19)
                    Text("@\(account.handle)")
                        .font(.system(size: 15))
                        .foregroundStyle(theme.secondary)
                        .lineLimit(1)
                        .frame(height: 19)
                }
                Spacer(minLength: 8)
                XDots(size: 3.5, spacing: 2.5)
            }
        }
        .padding(.leading, collapsed ? 24 : 16)
        .padding(.trailing, 20)
        .frame(width: collapsed ? 88 : 257, height: 64, alignment: .leading)
    }
}

// MARK: - Right rail

private struct XRightRail: View {
    let account: SocialPreviewAccount
    let theme: XTheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                XIcon(.search, size: 18)
                Text("Search").font(.system(size: 15))
                Spacer()
            }
            .foregroundStyle(theme.secondary)
            .padding(.leading, 16)
            .frame(height: 40)
            .background(theme.search, in: Capsule())
            .padding(.top, 13)

            card { people }
                .padding(.top, 20)
            card { happening }
                .padding(.top, 17)
            footer
                .padding(.top, 30)
        }
        .padding(.bottom, 24)
    }

    private func card(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(theme.cardBorder, lineWidth: 1)
            }
    }

    private func title(_ string: String) -> some View {
        Text(string)
            .font(.system(size: 17, weight: .heavy))
            .frame(height: 24)
    }

    private var people: some View {
        VStack(alignment: .leading, spacing: 0) {
            title("Relevant people")
            HStack(alignment: .top, spacing: 8) {
                SocialPreviewAvatar(account: account, size: 40)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 3) {
                        Text(account.name).font(.system(size: 15, weight: .bold)).lineLimit(1)
                        XVerifiedBadge(size: 16)
                    }
                    .frame(height: 20)
                    Text("@\(account.handle)")
                        .font(.system(size: 15))
                        .foregroundStyle(theme.secondary)
                        .lineLimit(1)
                        .frame(height: 20)
                    SocialPreviewPlaceholder(width: 210, color: theme.placeholder)
                        .frame(height: 20)
                        .padding(.top, 4)
                    SocialPreviewPlaceholder(width: 84, color: theme.placeholder)
                        .frame(height: 20)
                    SocialPreviewPlaceholder(width: 156, color: theme.placeholder)
                        .frame(height: 20)
                }
            }
            .padding(.top, 18)
        }
        .padding(.horizontal, 21)
        .padding(.top, 15)
        .padding(.bottom, 18)
    }

    private var happening: some View {
        VStack(alignment: .leading, spacing: 0) {
            title("What\u{2019}s happening")
                .padding(.bottom, 14)
            ForEach(Array([(112.0, 58.0), (44, 64), (126, 66), (138, 56)].enumerated()), id: \.offset) { _, widths in
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Trending")
                            .font(.system(size: 13))
                            .foregroundStyle(theme.secondary)
                            .frame(height: 18)
                        SocialPreviewPlaceholder(width: widths.0, color: theme.placeholder)
                            .frame(height: 21)
                        SocialPreviewPlaceholder(width: widths.1, height: 8, color: theme.placeholder)
                            .frame(height: 19)
                    }
                    Spacer()
                    XDots(size: 3, spacing: 2)
                        .padding(.top, 7)
                }
                .frame(height: 82, alignment: .top)
            }
            Text("Show more")
                .font(.system(size: 15))
                .foregroundStyle(XTheme.blue)
                .frame(height: 20)
        }
        .padding(.horizontal, 21)
        .padding(.top, 15)
        .padding(.bottom, 17)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Terms  ·  Privacy  ·  Cookies  ·  Accessibility  ·  Ads Info  ·  More ···")
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(verbatim: "© \(Calendar(identifier: .gregorian).component(.year, from: Date())) X Corp.")
                .padding(.leading, 4)
        }
        .font(.system(size: 13))
        .foregroundStyle(theme.secondary)
        .padding(.leading, 16)
    }
}

// MARK: - Post pieces

/// Things placed by their distance from the leading edge.
struct XRow<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ZStack(alignment: .leading) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct XAction: View {
    let icon: XIcon.Kind
    var count: String?

    var body: some View {
        HStack(spacing: 5) {
            XIcon(icon, size: 19)
            if let count {
                Text(count).font(.system(size: 13)).fixedSize()
            }
        }
    }
}

struct XDateLine: View {
    let theme: XTheme

    static func string(_ format: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        return formatter.string(from: Date())
    }

    var body: some View {
        let views = Text("128").fontWeight(.bold).foregroundStyle(theme.text)
        Text("\(Self.string("h:mm a")) · \(Self.string("MMM d, yyyy")) · \(views) Views")
            .font(.system(size: 15))
            .foregroundStyle(theme.secondary)
            .frame(height: 20)
    }
}

private struct XReply: View {
    let theme: XTheme
    /// The name's bar and the handle's.
    let widths: [CGFloat]
    let lines: [CGFloat]

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Circle()
                .fill(theme.placeholder)
                .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    SocialPreviewPlaceholder(width: widths[0], color: theme.placeholder)
                    SocialPreviewPlaceholder(width: widths[1], height: 8, color: theme.placeholder)
                    Spacer()
                    XDots(size: 3, spacing: 2.5)
                        .foregroundStyle(theme.secondary)
                        .opacity(0.6)
                }
                .frame(height: 20)
                ForEach(lines, id: \.self) { width in
                    SocialPreviewPlaceholder(width: width, color: theme.placeholder)
                        .frame(height: 20)
                }
                XRow {
                    XIcon(.reply, size: 19).offset(x: 2)
                    XIcon(.repost, size: 19).offset(x: 144)
                    XIcon(.like, size: 19).offset(x: 286)
                    XIcon(.grok, size: 18).offset(x: 427)
                    XIcon(.bookmark, size: 19).offset(x: 462)
                    XIcon(.share, size: 19).offset(x: 499)
                }
                .foregroundStyle(theme.secondary)
                .frame(height: 20)
                .padding(.top, 12)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 13)
        .overlay(alignment: .bottom) { theme.border.frame(height: 1) }
    }
}

private struct XPlayButton: View {
    var body: some View {
        ZStack {
            Circle().fill(Color.black.opacity(0.4))
            Image(systemName: "play.fill")
                .font(.system(size: 19))
                .foregroundStyle(.white)
                .offset(x: 1.5)
        }
        .frame(width: 48, height: 48)
    }
}

struct XVerifiedBadge: View {
    let size: CGFloat

    var body: some View {
        Image(systemName: "checkmark.seal.fill")
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, XTheme.blue)
            .font(.system(size: size * 0.86))
            .frame(width: size, height: size)
    }
}

struct XDots: View {
    let size: CGFloat
    let spacing: CGFloat

    var body: some View {
        HStack(spacing: spacing) {
            ForEach(0..<3, id: \.self) { _ in Circle().frame(width: size, height: size) }
        }
    }
}

struct XBackChevron: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        }
    }
}

// MARK: - Icons

private struct XLogo: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addLines([
            CGPoint(x: 18.244, y: 2.25), CGPoint(x: 21.552, y: 2.25), CGPoint(x: 14.325, y: 10.51),
            CGPoint(x: 22.827, y: 21.75), CGPoint(x: 16.17, y: 21.75), CGPoint(x: 10.956, y: 14.933),
            CGPoint(x: 4.99, y: 21.75), CGPoint(x: 1.68, y: 21.75), CGPoint(x: 9.41, y: 12.915),
            CGPoint(x: 1.254, y: 2.25), CGPoint(x: 8.08, y: 2.25), CGPoint(x: 12.793, y: 8.481),
        ])
        path.closeSubpath()
        path.addLines([
            CGPoint(x: 17.083, y: 19.77), CGPoint(x: 18.916, y: 19.77),
            CGPoint(x: 7.084, y: 4.126), CGPoint(x: 5.117, y: 4.126),
        ])
        path.closeSubpath()
        return path.applying(CGAffineTransform(scaleX: rect.width / 24, y: rect.height / 24))
    }
}

/// X's outline icons, drawn on its 24 point grid.
struct XIcon: View {
    enum Kind: Hashable {
        case home, search, bell, chat, call, grok, seal, money, bookmark, rocket, article, profile, more
        case reply, repost, like, share, compose
    }

    let kind: Kind
    let size: CGFloat

    init(_ kind: Kind, size: CGFloat) {
        self.kind = kind
        self.size = size
    }

    var body: some View {
        Group {
            if kind == .grok {
                XGrokMark()
            } else {
                XIconShape(kind: kind)
                    .stroke(style: StrokeStyle(lineWidth: size / 11.6, lineCap: .round, lineJoin: .round))
            }
        }
        .frame(width: size, height: size)
    }
}

private struct XIconShape: Shape {
    let kind: XIcon.Kind

    func path(in rect: CGRect) -> Path {
        var p = Path()
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        func move(_ x: CGFloat, _ y: CGFloat) { p.move(to: pt(x, y)) }
        func line(_ x: CGFloat, _ y: CGFloat) { p.addLine(to: pt(x, y)) }
        func curve(_ x: CGFloat, _ y: CGFloat, _ ax: CGFloat, _ ay: CGFloat, _ bx: CGFloat, _ by: CGFloat) {
            p.addCurve(to: pt(x, y), control1: pt(ax, ay), control2: pt(bx, by))
        }
        func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) {
            p.addEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
        }

        switch kind {
        case .home:
            move(3, 9.3); line(12, 2.8); line(21, 9.3); line(21, 19)
            curve(19, 21, 21, 20.2, 20.2, 21); line(15, 21); line(15, 16)
            curve(9, 16, 15, 12, 9, 12); line(9, 21); line(5, 21)
            curve(3, 19, 3.8, 21, 3, 20.2); p.closeSubpath()
        case .search:
            circle(10.5, 10.5, 7.5)
            move(16, 16); line(21.5, 21.5)
        case .bell:
            move(3.2, 17); line(4.8, 9.6)
            curve(12, 2.8, 5.2, 5.6, 8.3, 2.8)
            curve(19.2, 9.6, 15.7, 2.8, 18.8, 5.6)
            line(20.8, 17); p.closeSubpath()
            move(8.5, 17.5); curve(15.5, 17.5, 9, 23, 15, 23)
        case .chat:
            move(3, 20.5); line(4.4, 17)
            curve(2.5, 11.5, 3.2, 15.4, 2.5, 13.6)
            curve(12, 3, 2.5, 6.8, 6.8, 3)
            curve(21.5, 11.5, 17.2, 3, 21.5, 6.8)
            curve(12, 20.2, 21.5, 16.4, 17.2, 20.2)
            curve(8, 19.6, 10.6, 20.2, 9.3, 20)
            curve(3, 20.5, 6.6, 20.6, 4.8, 21)
        case .call:
            move(5, 3.5); line(8.8, 3.5); line(10.6, 8.2); line(8.4, 9.8)
            curve(14.2, 15.6, 9.8, 12.4, 11.6, 14.2)
            line(15.8, 13.4); line(20.5, 15.2); line(20.5, 19)
            curve(18.5, 21, 20.5, 20.2, 19.7, 21)
            curve(3, 5.5, 10, 20.5, 3.5, 14)
            curve(5, 3.5, 3, 4.3, 3.8, 3.5)
        case .grok:
            break // Filled, not stroked: XGrokMark.
        case .seal:
            let bumps = 8
            for i in 0...bumps {
                let angle = CGFloat(i) / CGFloat(bumps) * 2 * .pi - .pi / 2
                let at = pt(12 + cos(angle - .pi / 8) * 8.6, 12 + sin(angle - .pi / 8) * 8.6)
                if i == 0 {
                    p.move(to: at)
                } else {
                    let mid = angle - .pi / 4
                    p.addQuadCurve(to: at, control: pt(12 + cos(mid) * 12.2, 12 + sin(mid) * 12.2))
                }
            }
            move(8, 12.3); line(10.8, 15); line(16, 9.3)
        case .money:
            move(9.5, 2); line(14.5, 2); line(14.5, 4.5); line(19, 4.5); line(19, 8.8)
            line(10, 8.8); line(10, 10.3); line(15, 10.3)
            curve(20, 14.9, 18, 10.3, 20, 12.2)
            curve(15, 19.5, 20, 17.6, 18, 19.5)
            line(14.5, 19.5); line(14.5, 22); line(9.5, 22); line(9.5, 19.5)
            line(5, 19.5); line(5, 15.2); line(14, 15.2); line(14, 13.7); line(9, 13.7)
            curve(4, 9.1, 6, 13.7, 4, 11.8)
            curve(9, 4.5, 4, 6.4, 6, 4.5)
            line(9.5, 4.5); p.closeSubpath()
        case .bookmark:
            move(4.5, 5)
            curve(7, 2.8, 4.5, 3.6, 5.6, 2.8); line(17, 2.8)
            curve(19.5, 5, 18.4, 2.8, 19.5, 3.6); line(19.5, 21.5); line(12, 17.2); line(4.5, 21.5)
            p.closeSubpath()
        case .rocket:
            move(21.5, 2.5)
            curve(9.5, 8, 16, 2.5, 12.5, 4.5)
            line(5, 8.5); line(2.5, 13); line(7, 13)
            line(11, 17); line(11, 21.5); line(15.5, 19); line(16, 14.5)
            curve(21.5, 2.5, 19.5, 11.5, 21.5, 8)
            move(7, 13); curve(9.5, 8, 7.5, 11, 8.5, 9.4)
            move(11, 17); curve(16, 14.5, 13, 16.4, 14.6, 15.6)
            move(3.5, 17.5); line(3, 21); line(6.5, 20.5)
        case .article:
            move(20, 9.5); line(20, 5)
            curve(18, 3, 20, 3.8, 19.2, 3); line(5, 3)
            curve(3, 5, 3.8, 3, 3, 3.8); line(3, 19)
            curve(5, 21, 3, 20.2, 3.8, 21); line(9, 21)
            move(7, 8); line(15, 8)
            move(7, 12); line(11, 12)
            move(12.5, 21.5); line(13.2, 17.8); line(18.4, 12.6)
            curve(21.4, 15.6, 20.4, 10.6, 23.4, 13.6); line(16.2, 20.8); p.closeSubpath()
        case .profile:
            circle(12, 7, 4.2)
            move(3.8, 21)
            curve(12, 14.2, 3.8, 17, 7.2, 14.2)
            curve(20.2, 21, 16.8, 14.2, 20.2, 17)
            p.closeSubpath()
        case .more:
            circle(12, 12, 9.8)
            for x in [7.5, 12, 16.5] as [CGFloat] {
                circle(x, 12, 0.35)
            }
        case .reply:
            move(10, 3.5); line(14, 3.5)
            curve(21.8, 11, 18.4, 3.5, 21.8, 6.8)
            curve(12.5, 21.5, 21.8, 16, 16.8, 19.2)
            line(12.5, 18)
            line(10, 18)
            curve(2.2, 10.8, 5.6, 18, 2.2, 15)
            curve(10, 3.5, 2.2, 6.6, 5.6, 3.5)
        case .repost:
            move(1.8, 8.5); line(6, 4.5); line(10.2, 8.5)
            move(6, 4.8); line(6, 16)
            curve(9, 19, 6, 17.8, 7.2, 19); line(13, 19)
            move(22.2, 15.5); line(18, 19.5); line(13.8, 15.5)
            move(18, 19.2); line(18, 8)
            curve(15, 5, 18, 6.2, 16.8, 5); line(11, 5)
        case .like:
            move(12, 21)
            curve(2.5, 9, 6, 17.6, 2.5, 13.6)
            curve(7.4, 3.8, 2.5, 6, 4.6, 3.8)
            curve(12, 6.6, 9.4, 3.8, 11, 4.9)
            curve(16.6, 3.8, 13, 4.9, 14.6, 3.8)
            curve(21.5, 9, 19.4, 3.8, 21.5, 6)
            curve(12, 21, 21.5, 13.6, 18, 17.6)
        case .share:
            move(7.5, 7.5); line(12, 3); line(16.5, 7.5)
            move(12, 3.5); line(12, 15.5)
            move(3, 15); line(3, 18.5)
            curve(5.5, 21, 3, 20, 4, 21); line(18.5, 21)
            curve(21, 18.5, 20, 21, 21, 20); line(21, 15)
        case .compose:
            move(20, 3)
            curve(8, 16, 13, 4, 8.5, 9)
            curve(20, 3, 14, 15, 18.5, 10)
            move(8, 16); line(4, 21)
            move(12, 21); line(21, 21)
        }
        return p.applying(CGAffineTransform(scaleX: rect.width / 24, y: rect.height / 24))
    }
}

/// Grok's mark, filled, from its 512 point SVG.
struct XGrokMark: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        func move(_ x: CGFloat, _ y: CGFloat) { p.move(to: pt(x, y)) }
        func line(_ x: CGFloat, _ y: CGFloat) { p.addLine(to: pt(x, y)) }
        func curve(_ x: CGFloat, _ y: CGFloat, _ ax: CGFloat, _ ay: CGFloat, _ bx: CGFloat, _ by: CGFloat) {
            p.addCurve(to: pt(x, y), control1: pt(ax, ay), control2: pt(bx, by))
        }
        move(197.7, 325.7)
        line(368, 199.9)
        curve(392.2, 205.7, 376.3, 193.7, 388.3, 196.1)
        curve(362.1, 358.6, 413.1, 256.2, 403.8, 316.9)
        curve(209.6, 388.6, 320.5, 400.3, 262.5, 409.4)
        line(151.8, 415.4)
        curve(398.5, 395.1, 234.8, 472.2, 335.5, 458.1)
        curve(449.4, 215.5, 448.4, 345.1, 463.9, 277)
        line(449.5, 215.6)
        curve(508.2, 15.4, 428.5, 125.3, 454.7, 89.2)
        curve(512, 10.1, 509.5, 13.7, 510.7, 11.9)
        line(441.6, 80.6)
        line(441.6, 80.4)
        p.closeSubpath()
        move(162.6, 356.3)
        curve(164.1, 160.4, 103.1, 299.3, 113.3, 211.2)
        curve(317, 130, 201.7, 122.8, 263.2, 107.4)
        line(374.7, 103.3)
        curve(335.7, 82, 364.3, 95.8, 351, 87.7)
        curve(127.6, 123.9, 266.6, 53.5, 183.8, 67.7)
        curve(85.7, 332.2, 73.6, 178, 56.6, 261.2)
        curve(35.8, 460.7, 107.5, 385.3, 71.8, 422.8)
        curve(0, 501.8, 23.1, 474.1, 10.3, 487.5)
        p.closeSubpath()
        return p.applying(CGAffineTransform(scaleX: rect.width / 512, y: rect.height / 512))
    }
}
