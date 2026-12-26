//
//  SocialPreviewXPhone.swift
//  Screendrop
//
//  The person's post on X's iPhone app.
//

import SwiftUI

struct SocialPreviewXPhone: SocialPreviewPhonePage {
    let media: SocialPreviewMedia
    let account: SocialPreviewAccount
    let screenHeight: CGFloat

    @Environment(\.colorScheme) private var colorScheme

    private static let text = "Here's what I've been working on."
    private static let margin: CGFloat = 9.5

    private var theme: XTheme { XTheme(dark: colorScheme == .dark) }

    var body: some View {
        let theme = theme
        SocialPreviewPhone(
            screenHeight: screenHeight, headerGround: theme.background, ground: theme.background,
            footerClearance: 150
        ) {
            header
                .foregroundStyle(theme.text)
        } content: {
            VStack(spacing: 0) {
                post
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Post by \(account.name): \(Self.text)")
                Group {
                    XPhoneReply(theme: theme, widths: [104, 76], lines: [301, 188])
                    XPhoneReply(theme: theme, widths: [82, 92], lines: [246])
                }
                .accessibilityHidden(true)
            }
            .foregroundStyle(theme.text)
        } footer: {
            XPhoneFooter(theme: theme, dark: colorScheme == .dark)
                .accessibilityHidden(true)
        }
    }

    private var header: some View {
        ZStack {
            Text("Post")
                .font(.system(size: 17, weight: .bold))
            XBackChevron()
                .stroke(style: StrokeStyle(lineWidth: 2.3, lineCap: .round, lineJoin: .round))
                .frame(width: 9, height: 17)
                .position(x: 37, y: 22)
            XIcon(.grok, size: 23)
                .position(x: 307, y: 22)
            XDots(size: 4.2, spacing: 2.8)
                .position(x: 351, y: 22)
        }
        .frame(height: 44)
        .accessibilityHidden(true)
    }

    private var post: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 8.5) {
                SocialPreviewAvatar(account: account, size: 44)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 3) {
                        Text(account.name).font(.system(size: 16, weight: .bold)).lineLimit(1)
                        XVerifiedBadge(size: 15.5)
                    }
                    .frame(height: 18)
                    Text("@\(account.handle)")
                        .font(.system(size: 15))
                        .foregroundStyle(theme.secondary)
                        .lineLimit(1)
                        .frame(height: 18)
                }
                .padding(.top, 4)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Self.margin)

            Text(Self.text)
                .font(.system(size: 17))
                .frame(height: 23.4)
                .padding(.horizontal, Self.margin)
                .padding(.top, 23)

            picture
                .padding(.horizontal, Self.margin)
                .padding(.top, 23)

            dateLine
                .padding(.horizontal, Self.margin)
                .padding(.top, 22.5)

            actions
                .frame(height: 22)
                .padding(.top, 13)

            HStack(spacing: 5) {
                Text("Relevant")
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
                Spacer()
                Text("View quotes")
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
            }
            .font(.system(size: 14.5, weight: .semibold))
            .foregroundStyle(theme.secondary)
            .frame(height: 20)
            .padding(.leading, Self.margin)
            .padding(.trailing, 13)
            .padding(.top, 20)
            .padding(.bottom, 14)
        }
        .padding(.top, 22)
        .overlay(alignment: .bottom) { theme.border.frame(height: 1) }
    }

    private var picture: some View {
        let framing = SocialPreviewSite.x.framing(for: media)
        let width = SocialPreviewPhoneMetrics.width - 2 * Self.margin
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return SocialPreviewPicture(media: media, framing: framing)
            .frame(width: width, height: width / framing.aspect)
            .clipShape(shape)
            .overlay { shape.strokeBorder(theme.pictureBorder, lineWidth: 0.5) }
            .overlay(alignment: .bottomTrailing) {
                if media.duration != nil {
                    Image(systemName: "speaker.slash")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 25, height: 25)
                        .background(Color.black.opacity(0.6), in: Circle())
                        .padding(10)
                }
            }
    }

    private var dateLine: some View {
        let views = Text("128").fontWeight(.bold).foregroundStyle(theme.text)
        return Text("\(XDateLine.string("h:mm a")) · \(XDateLine.string("dd/MM/yy")) · \(views) Views")
            .font(.system(size: 14.5))
            .foregroundStyle(theme.secondary)
            .frame(height: 20)
    }

    private var actions: some View {
        XRow {
            icon(.reply, centre: 19.5)
            count("4", at: 38)
            icon(.repost, centre: 106.5)
            count("7", at: 126)
            icon(.like, centre: 194.5)
            count("58", at: 214)
            icon(.bookmark, centre: 283)
            count("12", at: 302)
            icon(.share, centre: 371)
        }
        .foregroundStyle(theme.secondary)
    }

    private func icon(_ kind: XIcon.Kind, centre: CGFloat) -> some View {
        XIcon(kind, size: 21).offset(x: centre - 10.5)
    }

    private func count(_ string: String, at x: CGFloat) -> some View {
        Text(string).font(.system(size: 14.5)).fixedSize().offset(x: x)
    }
}

private struct XPhoneReply: View {
    let theme: XTheme
    /// The name's bar and the handle's.
    let widths: [CGFloat]
    let lines: [CGFloat]

    var body: some View {
        HStack(alignment: .top, spacing: 8.5) {
            Circle()
                .fill(theme.placeholder)
                .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    SocialPreviewPlaceholder(width: widths[0], color: theme.placeholder)
                    SocialPreviewPlaceholder(width: widths[1], height: 8, color: theme.placeholder)
                    Spacer()
                    XDots(size: 3, spacing: 2.5)
                        .foregroundStyle(theme.secondary)
                        .opacity(0.6)
                }
                .frame(height: 18)
                .padding(.bottom, 2)
                ForEach(lines, id: \.self) { width in
                    SocialPreviewPlaceholder(width: width, color: theme.placeholder)
                        .frame(height: 22)
                }
                XRow {
                    XIcon(.reply, size: 19)
                    XIcon(.repost, size: 19).offset(x: 76)
                    XIcon(.like, size: 19).offset(x: 152)
                    XIcon(.bookmark, size: 19).offset(x: 260)
                    XIcon(.share, size: 19).offset(x: 298)
                }
                .foregroundStyle(theme.secondary)
                .frame(height: 20)
                .padding(.top, 10)
            }
        }
        .padding(.horizontal, 9.5)
        .padding(.top, 11)
        .padding(.bottom, 12)
        .overlay(alignment: .bottom) { theme.border.frame(height: 1) }
    }
}

/// The reply field floating above the tab bar.
private struct XPhoneFooter: View {
    let theme: XTheme
    let dark: Bool

    private var quiet: Color { dark ? theme.secondary : Color(xHex: 0x656565) }

    var body: some View {
        VStack(spacing: 14) {
            Text("Post your reply")
                .font(.system(size: 14.5))
                .foregroundStyle(quiet)
                .padding(.leading, 21)
                .frame(width: 353, height: 47, alignment: .leading)
                .socialPreviewPhoneGlass()
            tabs
                .frame(width: 353, height: 61)
                .socialPreviewPhoneGlass()
        }
        .padding(.bottom, 21)
    }

    private var tabs: some View {
        HStack(spacing: 0) {
            ForEach([XIcon.Kind.home, .search, .bell, .bookmark, .chat], id: \.self) { kind in
                XIcon(kind, size: 24)
                    .foregroundStyle(dark ? Color(xHex: 0xA6A8AA) : quiet)
                    .frame(width: 56)
            }
            XPhonePerson()
                .fill(dark ? Color.white : Color.black)
                .frame(width: 18, height: 21)
                .frame(width: 65, height: 53)
                .background(dark ? Color(white: 1, opacity: 0.14) : Color(white: 0, opacity: 0.07), in: Capsule())
                .padding(.leading, -4.5)
        }
        .padding(.leading, 9)
        .padding(.trailing, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The filled person of the selected profile tab.
private struct XPhonePerson: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        var path = Path(ellipseIn: CGRect(x: w * 0.26, y: 0, width: w * 0.48, height: w * 0.48))
        path.move(to: CGPoint(x: 0, y: h))
        path.addCurve(
            to: CGPoint(x: w / 2, y: h * 0.53),
            control1: CGPoint(x: 0, y: h * 0.71), control2: CGPoint(x: w * 0.2, y: h * 0.53)
        )
        path.addCurve(
            to: CGPoint(x: w, y: h),
            control1: CGPoint(x: w * 0.8, y: h * 0.53), control2: CGPoint(x: w, y: h * 0.71)
        )
        path.closeSubpath()
        return path
    }
}
