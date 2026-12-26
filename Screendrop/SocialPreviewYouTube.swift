//
//  SocialPreviewYouTube.swift
//  Screendrop
//
//  YouTube's home page: the top bar, the slim rail, the chips and the grid,
//  with the person's video as one tile among the neighbours. Sizes are CSS
//  pixels; fonts are fitted so SF sets lines as wide as Roboto does.
//

import AppKit
import SwiftUI

struct SocialPreviewYouTube: SocialPreviewPage {
    let media: SocialPreviewMedia
    let account: SocialPreviewAccount
    let viewport: CGSize

    @Environment(\.colorScheme) private var colorScheme

    private var colors: YouTubeColors { colorScheme == .dark ? .dark : .light }

    /// Below this width YouTube drops the rail.
    private var showsRail: Bool { viewport.width >= 791 }
    private var gridLeading: CGFloat { showsRail ? 96 : 24 }
    private var gridWidth: CGFloat { max(viewport.width - gridLeading - 24, 0) }

    private var columns: Int {
        switch gridWidth {
        case ..<560: 1
        case ..<1000: 2
        case ..<1900: 3
        default: 4
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            YouTubeTopBar(account: account, width: viewport.width, colors: colors)
                .accessibilityHidden(true)
            ZStack(alignment: .topLeading) {
                if showsRail {
                    YouTubeRail(colors: colors)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 35.5) {
                    YouTubeChips(width: viewport.width - gridLeading, colors: colors)
                        .accessibilityHidden(true)
                    grid
                }
                .padding(.top, 13)
                .padding(.leading, gridLeading)
            }
            .frame(width: viewport.width, alignment: .topLeading)
        }
        .frame(width: viewport.width)
        .frame(minHeight: viewport.height, alignment: .top)
        .background(colors.page)
        .clipped()
    }

    // MARK: The grid

    private var tiles: [YouTubeTile] {
        var tiles = SocialPreviewNeighbour.all.map { neighbour in
            YouTubeTile(
                id: neighbour.id,
                picture: .neighbour(neighbour.picture),
                title: neighbour.title,
                channel: neighbour.channel,
                views: neighbour.views,
                age: neighbour.age,
                duration: neighbour.duration,
                avatar: .initial(String(neighbour.channel.prefix(1)), neighbour.tint)
            )
        }
        let own = YouTubeTile(
            id: 0,
            picture: .own(media),
            title: media.title,
            channel: account.name,
            views: "128",
            age: "2 min ago",
            duration: media.durationText(),
            avatar: .account(account)
        )
        tiles.insert(own, at: columns > 1 ? 1 : 0)
        return tiles
    }

    private var grid: some View {
        let tiles = tiles
        let columns = columns
        let gap: CGFloat = 16
        let width = (gridWidth - gap * CGFloat(columns - 1)) / CGFloat(columns)
        // Only full rows.
        let count = tiles.count / columns * columns

        return VStack(alignment: .leading, spacing: 36) {
            ForEach(Array(stride(from: 0, to: count, by: columns)), id: \.self) { start in
                HStack(alignment: .top, spacing: gap) {
                    ForEach(tiles[start..<start + columns]) { tile in
                        YouTubeTileView(tile: tile, width: width, colors: colors)
                    }
                }
            }
        }
        .padding(.bottom, 36)
    }
}

// MARK: - Colours

struct YouTubeColors {
    let page: Color
    let text: Color
    let secondary: Color
    let chip: Color
    let selectedChip: Color
    let selectedChipText: Color
    let fieldFill: Color
    let fieldBorder: Color
    let searchButton: Color
    let searchButtonBorder: Color
    let searchPrompt: Color
    let placeholder: Color

    static let light = YouTubeColors(
        page: .youTube(0xFFFFFF), text: .youTube(0x0F0F0F), secondary: .youTube(0x606060),
        chip: .youTube(0xF2F2F2), selectedChip: .youTube(0x0F0F0F), selectedChipText: .youTube(0xFFFFFF),
        fieldFill: .youTube(0xFFFFFF), fieldBorder: .youTube(0xCCCCCC),
        searchButton: .youTube(0xF8F8F8), searchButtonBorder: .youTube(0xD3D3D3),
        searchPrompt: .youTube(0x888888), placeholder: .youTube(0xE5E5E5)
    )

    static let dark = YouTubeColors(
        page: .youTube(0x0F0F0F), text: .youTube(0xF1F1F1), secondary: .youTube(0xAAAAAA),
        chip: .youTube(0x272727), selectedChip: .youTube(0xF1F1F1), selectedChipText: .youTube(0x0F0F0F),
        fieldFill: .youTube(0x121212), fieldBorder: .youTube(0x303030),
        searchButton: .youTube(0x222222), searchButtonBorder: .youTube(0x303030),
        searchPrompt: .youTube(0x888888), placeholder: .youTube(0x272727)
    )
}

extension Color {
    static func youTube(_ hex: Int) -> Color {
        Color(
            red: Double(hex >> 16 & 0xFF) / 255,
            green: Double(hex >> 8 & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

// MARK: - Top bar

private struct YouTubeTopBar: View {
    let account: SocialPreviewAccount
    let width: CGFloat
    let colors: YouTubeColors

    private var region: String? {
        let code = Locale.current.region?.identifier
        return code == "US" ? nil : code
    }

    var body: some View {
        // The search sits a little right of the middle, and gives way to
        // the buttons on both sides.
        let left: CGFloat = 196
        let right: CGFloat = 224
        let block = max(min(657, width - left - right - 24), 0)
        let start = min(max(width / 2 + 10 - block / 2, left), width - right - 12 - block)

        ZStack(alignment: .leading) {
            YouTubeMenuIcon()
                .fill(colors.text)
                .frame(width: 18, height: 14)
                .offset(x: 27)
            logo
                .offset(x: 72)
            search
                .frame(width: block)
                .offset(x: start)
            buttons
                .frame(width: width - 20, alignment: .trailing)
        }
        .frame(width: width, height: 56, alignment: .leading)
    }

    private var logo: some View {
        HStack(alignment: .top, spacing: 2) {
            HStack(spacing: 2) {
                ZStack {
                    YouTubeLogoShape()
                        .fill(Color.youTube(0xFF0033))
                    YouTubeTriangle()
                        .fill(.white)
                        .frame(width: 8, height: 9)
                        .offset(x: 0.5)
                }
                .frame(width: 29, height: 20)
                Text("YouTube")
                    .font(.system(size: 21, weight: .bold).width(.condensed))
                    .tracking(-0.8)
                    .foregroundStyle(colors.text)
                    .fixedSize()
            }
            if let region {
                Text(region)
                    .font(.system(size: 10))
                    .foregroundStyle(colors.secondary)
                    .offset(y: -6)
                    .fixedSize()
            }
        }
    }

    private var search: some View {
        HStack(spacing: 0) {
            Text("Search")
                .font(.system(size: 15.3))
                .foregroundStyle(colors.searchPrompt)
                .lineLimit(1)
                .padding(.leading, 16)
                .frame(maxWidth: .infinity, minHeight: 40, maxHeight: 40, alignment: .leading)
                .background(colors.fieldFill, in: fieldShape)
                .overlay(fieldShape.strokeBorder(colors.fieldBorder, lineWidth: 1))
            Image(systemName: "magnifyingglass")
                .font(.system(size: 18))
                .foregroundStyle(colors.text)
                .frame(width: 64, height: 40)
                .background(colors.searchButton, in: buttonShape)
                .overlay(buttonShape.strokeBorder(colors.searchButtonBorder, lineWidth: 1))
            Image(systemName: "mic")
                .font(.system(size: 18))
                .foregroundStyle(colors.text)
                .frame(width: 40, height: 40)
                .background(colors.chip, in: Circle())
                .padding(.leading, 17)
        }
    }

    private var fieldShape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: 20, bottomLeadingRadius: 20)
    }

    private var buttonShape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(bottomTrailingRadius: 20, topTrailingRadius: 20)
    }

    private var buttons: some View {
        HStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "plus")
                    .font(.system(size: 17, weight: .light))
                Text("Create")
                    .font(.system(size: 13.4, weight: .medium))
                    .fixedSize()
            }
            .foregroundStyle(colors.text)
            .frame(width: 102, height: 40)
            .background(colors.chip, in: Capsule())
            .padding(.trailing, 8)
            Image(systemName: "bell")
                .font(.system(size: 19))
                .foregroundStyle(colors.text)
                .frame(width: 40, height: 40)
                .padding(.trailing, 22)
            SocialPreviewAvatar(account: account, size: 32)
        }
    }
}

// MARK: - Rail

private struct YouTubeRail: View {
    let colors: YouTubeColors

    var body: some View {
        ZStack(alignment: .top) {
            Capsule()
                .fill(colors.chip)
                .frame(width: 48, height: 40)
                .offset(y: 13)
            item(y: 33) {
                YouTubeHomeShape()
                    .fill(colors.text)
                    .frame(width: 19, height: 18)
            }
            item(y: 75) {
                ZStack {
                    YouTubeShortsShape()
                        .stroke(colors.text, style: StrokeStyle(lineWidth: 1.8, lineJoin: .round))
                    YouTubeTriangle()
                        .fill(colors.text)
                        .frame(width: 6, height: 7)
                }
                .frame(width: 17, height: 21)
            }
            item(y: 117) {
                YouTubePersonShape()
                    .stroke(colors.text, lineWidth: 1.8)
                    .frame(width: 19, height: 19)
            }
            item(y: 159) {
                YouTubeLibraryIcon(color: colors.text)
                    .frame(width: 21, height: 20)
            }
            item(y: 201) {
                Image(systemName: "ellipsis")
                    .font(.system(size: 18, weight: .bold))
            }
        }
        .foregroundStyle(colors.text)
        .frame(width: 72, height: 230, alignment: .top)
    }

    private func item(y: CGFloat, @ViewBuilder icon: () -> some View) -> some View {
        icon()
            .frame(width: 24, height: 24)
            .offset(y: y - 12)
    }
}

// MARK: - Chips

private struct YouTubeChips: View {
    /// From the first chip to the window's edge.
    let width: CGFloat
    let colors: YouTubeColors

    private static let topics = [
        "All", "Gaming", "Music", "Trailers", "Podcasts", "Software Development", "AI", "Design",
        "Mixes", "Live", "Electrical Engineering", "Algorithms", "Storytelling", "History",
        "Cooking", "Architecture", "Photography", "Travel", "Science", "Recently uploaded", "New to you",
    ]

    /// The topics that fit whole; the rest are behind the arrow.
    private var fitting: [String] {
        let font = NSFont.systemFont(ofSize: 13.25, weight: .medium)
        var used: CGFloat = 141 // Custom feed
        return Array(Self.topics.prefix { topic in
            used += 12 + ceil((topic as NSString).size(withAttributes: [.font: font]).width) + 24
            return used <= width - 52
        })
    }

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 7) {
                Image(systemName: "plus")
                    .font(.system(size: 14, weight: .regular))
                label("Custom feed")
            }
            .foregroundStyle(colors.text)
            .frame(width: 122, height: 32)
            .background(colors.chip, in: chipShape)

            ForEach(fitting, id: \.self) { topic in
                let selected = topic == "All"
                label(topic)
                    .foregroundStyle(selected ? colors.selectedChipText : colors.text)
                    .padding(.horizontal, 12)
                    .frame(height: 32)
                    .background(selected ? colors.selectedChip : colors.chip, in: chipShape)
            }
        }
        .frame(width: width, alignment: .leading)
        .overlay(alignment: .trailing) {
            Image(systemName: "chevron.right")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(colors.text)
                .frame(width: 40, height: 32)
                .padding(.trailing, 7)
        }
    }

    private var chipShape: RoundedRectangle { RoundedRectangle(cornerRadius: 8, style: .continuous) }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13.25, weight: .medium))
            .fixedSize()
    }
}

// MARK: - Tiles

private struct YouTubeTile: Identifiable {
    enum Picture {
        case own(SocialPreviewMedia)
        case neighbour(NSImage?)
    }

    enum Avatar {
        case account(SocialPreviewAccount)
        case initial(String, Color)
    }

    let id: Int
    let picture: Picture
    let title: String
    let channel: String
    let views: String
    let age: String
    let duration: String?
    let avatar: Avatar
}

private struct YouTubeTileView: View {
    let tile: YouTubeTile
    let width: CGFloat
    let colors: YouTubeColors

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            thumbnail
                .frame(width: width, height: width * 9 / 16)
                .overlay(alignment: .bottomTrailing) { badge }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            details
        }
        .frame(width: width, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(tile.title), \(tile.channel)")
        // Only the person's post is worth reading out.
        .accessibilityHidden(tile.id != 0)
    }

    @ViewBuilder private var thumbnail: some View {
        switch tile.picture {
        case .own(let media):
            SocialPreviewPicture(media: media, framing: SocialPreviewSite.youTube.framing(for: media))
        case .neighbour(let picture):
            colors.placeholder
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
        if let duration = tile.duration {
            Text(duration)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.white)
                .fixedSize()
                .padding(.horizontal, 4)
                .frame(height: 18)
                .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                .padding(8)
        }
    }

    private var details: some View {
        HStack(alignment: .top, spacing: 8) {
            avatar
            VStack(alignment: .leading, spacing: 3) {
                Text(tile.title)
                    .font(.system(size: 14.85, weight: .semibold))
                    .foregroundStyle(colors.text)
                    .lineSpacing(3)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 20)
                metadata
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, 4)
            YouTubeMoreIcon()
                .fill(colors.text)
                .frame(width: 4, height: 16)
                .frame(width: 24, height: 24)
                .padding(.trailing, -2)
                .padding(.top, 2)
        }
    }

    @ViewBuilder private var avatar: some View {
        switch tile.avatar {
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

    /// The channel gives way first, so the numbers are always whole.
    private var metadata: some View {
        HStack(spacing: 0) {
            Text(tile.channel)
                .lineLimit(1)
            YouTubeTriangle()
                .stroke(colors.secondary, style: StrokeStyle(lineWidth: 1.1, lineJoin: .round))
                .frame(width: 7, height: 8.5)
                .padding(.leading, 10)
                .padding(.trailing, 4)
            Text(tile.views)
                .fixedSize()
            Text(tile.age)
                .fixedSize()
                .padding(.leading, 8)
        }
        .font(.system(size: 13.3))
        .foregroundStyle(colors.secondary)
        .frame(height: 19)
    }
}

// MARK: - Icons

struct YouTubeTriangle: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// The red plate, whose sides bulge very slightly.
struct YouTubeLogoShape: Shape {
    func path(in rect: CGRect) -> Path {
        let (w, h) = (rect.width, rect.height)
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * w, y: rect.minY + y * h) }
        var path = Path()
        path.move(to: p(0.5, 0))
        path.addCurve(to: p(0.96, 0.14), control1: p(0.82, 0), control2: p(0.93, 0.02))
        path.addCurve(to: p(1, 0.5), control1: p(0.99, 0.24), control2: p(1, 0.34))
        path.addCurve(to: p(0.96, 0.86), control1: p(1, 0.66), control2: p(0.99, 0.76))
        path.addCurve(to: p(0.5, 1), control1: p(0.93, 0.98), control2: p(0.82, 1))
        path.addCurve(to: p(0.04, 0.86), control1: p(0.18, 1), control2: p(0.07, 0.98))
        path.addCurve(to: p(0, 0.5), control1: p(0.01, 0.76), control2: p(0, 0.66))
        path.addCurve(to: p(0.04, 0.14), control1: p(0, 0.34), control2: p(0.01, 0.24))
        path.addCurve(to: p(0.5, 0), control1: p(0.07, 0.02), control2: p(0.18, 0))
        path.closeSubpath()
        return path
    }
}

struct YouTubeHomeShape: Shape {
    func path(in rect: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x / 19 * rect.width, y: rect.minY + y / 18 * rect.height)
        }
        var path = Path()
        path.move(to: p(9.5, 0))
        path.addLine(to: p(19, 5.8))
        path.addLine(to: p(19, 7))
        path.addLine(to: p(17.4, 7))
        path.addLine(to: p(17.4, 16.6))
        path.addQuadCurve(to: p(16, 18), control: p(17.4, 18))
        path.addLine(to: p(12, 18))
        path.addLine(to: p(12, 11.5))
        path.addLine(to: p(7, 11.5))
        path.addLine(to: p(7, 18))
        path.addLine(to: p(3, 18))
        path.addQuadCurve(to: p(1.6, 16.6), control: p(1.6, 18))
        path.addLine(to: p(1.6, 7))
        path.addLine(to: p(0, 7))
        path.addLine(to: p(0, 5.8))
        path.closeSubpath()
        return path
    }
}

/// An outlined head and shoulders in a ring.
private struct YouTubePersonShape: Shape {
    func path(in rect: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x / 19 * rect.width, y: rect.minY + y / 19 * rect.height)
        }
        var path = Path()
        path.addEllipse(in: rect)
        path.addEllipse(in: CGRect(origin: p(6.3, 3.9), size: CGSize(width: rect.width * 6.4 / 19, height: rect.height * 6.4 / 19)))
        path.move(to: p(3.4, 16))
        path.addCurve(to: p(9.5, 12.4), control1: p(4.6, 13.7), control2: p(6.8, 12.4))
        path.addCurve(to: p(15.6, 16), control1: p(12.2, 12.4), control2: p(14.4, 13.7))
        return path
    }
}

private struct YouTubeMenuIcon: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for row in 0..<3 {
            let y = rect.midY + CGFloat(row - 1) * 6
            path.addRoundedRect(
                in: CGRect(x: rect.minX, y: y - 0.9, width: rect.width, height: 1.8),
                cornerSize: CGSize(width: 0.9, height: 0.9)
            )
        }
        return path
    }
}

private struct YouTubeMoreIcon: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for row in 0..<3 {
            path.addEllipse(in: CGRect(x: rect.midX - 1.9, y: rect.minY + CGFloat(row) * 6, width: 3.8, height: 3.8))
        }
        return path
    }
}

/// The Shorts mark: two slanted lobes joined by a pinched waist.
struct YouTubeShortsShape: Shape {
    func path(in rect: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x / 17 * rect.width, y: rect.minY + y / 21 * rect.height)
        }
        var path = Path()
        path.move(to: p(10, 1.2))
        path.addCurve(to: p(16, 4), control1: p(12.8, -0.4), control2: p(16, 1.2))
        path.addCurve(to: p(13.6, 8.2), control1: p(16, 5.8), control2: p(15, 7.3))
        path.addLine(to: p(12.4, 8.9))
        path.addLine(to: p(13.8, 9.6))
        path.addCurve(to: p(16.4, 13), control1: p(15.4, 10.3), control2: p(16.4, 11.4))
        path.addCurve(to: p(13.8, 16.6), control1: p(16.4, 14.6), control2: p(15.4, 15.6))
        path.addLine(to: p(7, 19.8))
        path.addCurve(to: p(1, 17), control1: p(4.2, 21.4), control2: p(1, 19.8))
        path.addCurve(to: p(3.4, 12.8), control1: p(1, 15.2), control2: p(2, 13.7))
        path.addLine(to: p(4.6, 12.1))
        path.addLine(to: p(3.2, 11.4))
        path.addCurve(to: p(0.6, 8), control1: p(1.6, 10.7), control2: p(0.6, 9.6))
        path.addCurve(to: p(3.2, 4.4), control1: p(0.6, 6.4), control2: p(1.6, 5.4))
        path.closeSubpath()
        return path
    }
}

/// The "You" library: a framed play button under a second sheet's edge.
private struct YouTubeLibraryIcon: View {
    let color: Color

    var body: some View {
        ZStack(alignment: .top) {
            Capsule()
                .fill(color)
                .frame(width: 15, height: 1.8)
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .strokeBorder(color, lineWidth: 1.8)
                .frame(width: 21, height: 16)
                .offset(y: 4)
            YouTubeTriangle()
                .fill(color)
                .frame(width: 6, height: 7)
                .offset(x: 0.5, y: 8.5)
        }
        .frame(width: 21, height: 20, alignment: .top)
    }
}
