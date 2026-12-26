//
//  SocialPreview.swift
//  Screendrop
//
//  What a screenshot or video looks like once it is posted: the pieces the
//  pages share. Each site is one view (SocialPreviewX, SocialPreviewLinkedIn,
//  SocialPreviewYouTube) drawn at the size a browser shows it, one CSS pixel
//  to a point, and another of its phone app (…Phone), on the phone in
//  SocialPreviewPhone.swift. SocialPreviewWindow.swift steps between them.
//
//  Only the site's own controls and the person's post are drawn for real.
//  The videos around it are made up (SocialPreviewNeighbour, pictures in
//  SocialPreviewImages/), and other text is a plain placeholder.
//

import AppKit
import SwiftUI

// MARK: - What is posted

/// The rendered screenshot, or the video's frame under the playhead.
struct SocialPreviewMedia {
    enum Kind: Equatable {
        case image
        case video(duration: TimeInterval)
    }

    let image: CGImage
    let kind: Kind
    let title: String

    var aspect: CGFloat { CGFloat(image.width) / CGFloat(max(image.height, 1)) }

    var duration: TimeInterval? {
        if case .video(let duration) = kind { duration } else { nil }
    }

    /// The video's length as the sites write it: 0:39, 12:05, 1:02:09.
    /// X pads the minutes: 00:25.
    func durationText(padsMinutes: Bool = false) -> String? {
        guard let duration, duration.isFinite else { return nil }
        let seconds = max(0, Int(duration.rounded()))
        let (h, m, s) = (seconds / 3600, seconds / 60 % 60, seconds % 60)
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: padsMinutes ? "%02d:%02d" : "%d:%02d", m, s)
    }
}

// MARK: - Who posts it

/// A stand-in for whoever posts: the app's author, as in Settings → About.
struct SocialPreviewAccount {
    let name: String
    let handle: String
    let picture: NSImage?

    static let author = SocialPreviewAccount(
        name: "Fayaz Ahmed", handle: "fayazara", picture: NSImage(named: "AuthorPhoto")
    )
}

// MARK: - The sites

enum SocialPreviewSite: Int, CaseIterable, Identifiable {
    case x, linkedIn, youTube

    var id: Int { rawValue }

    var name: String {
        switch self {
        case .x: "X"
        case .linkedIn: "LinkedIn"
        case .youTube: "YouTube"
        }
    }

    /// How the site frames a picture of this shape in its feed.
    func framing(for media: SocialPreviewMedia) -> SocialPreviewFraming {
        let aspect = media.aspect
        switch self {
        case .x:
            // Narrower than 3:4 is cropped to it.
            return SocialPreviewFraming(aspect: max(aspect, 3 / 4), fills: true)
        case .linkedIn:
            // Nothing stands taller than 4:5. Pictures are cropped to that,
            // videos get bars.
            return SocialPreviewFraming(aspect: max(aspect, 4 / 5), fills: media.kind == .image)
        case .youTube:
            return SocialPreviewFraming(aspect: 16 / 9, fills: false)
        }
    }
}

/// Where the post is looked at.
enum SocialPreviewDevice: Int {
    case desktop, phone
}

struct SocialPreviewFraming: Equatable {
    /// The width over the height of the box the site gives the picture.
    let aspect: CGFloat
    /// Cropped to fill the box, rather than fitted with black bars.
    let fills: Bool

    /// What happens to the picture, in a few words.
    func note(for media: SocialPreviewMedia) -> String {
        if abs(media.aspect / aspect - 1) < 0.01 { return "Shown whole" }
        if !fills { return "Shown with black bars" }
        return media.aspect < aspect ? "Cropped at the top and bottom" : "Cropped at the sides"
    }
}

// MARK: - Shared pieces

/// The picture in the box the site gives it. The caller sets the width; the
/// height follows, and the caller rounds the corners and adds badges.
struct SocialPreviewPicture: View {
    let media: SocialPreviewMedia
    let framing: SocialPreviewFraming

    /// Black only where there are bars: behind a picture that covers the box
    /// it would show as a dark fringe around rounded corners.
    private var hasBars: Bool { !framing.fills && abs(media.aspect / framing.aspect - 1) >= 0.01 }

    var body: some View {
        (hasBars ? Color.black : Color.clear)
            .aspectRatio(framing.aspect, contentMode: .fit)
            .overlay {
                Image(decorative: media.image, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: hasBars ? .fit : .fill)
            }
            .clipped()
    }
}

/// The person's picture, or their initials.
struct SocialPreviewAvatar: View {
    let account: SocialPreviewAccount
    let size: CGFloat

    private var initials: String {
        account.name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined().uppercased()
    }

    var body: some View {
        ZStack {
            Color(red: 0.42, green: 0.47, blue: 0.54)
            if let picture = account.picture {
                Image(nsImage: picture)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
            } else {
                Text(initials)
                    .font(.system(size: size * 0.4, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }
}

/// A bar standing in for a line of someone else's text.
struct SocialPreviewPlaceholder: View {
    var width: CGFloat?
    var height: CGFloat = 10
    var radius: CGFloat?
    let color: Color

    var body: some View {
        RoundedRectangle(cornerRadius: radius ?? height / 2, style: .continuous)
            .fill(color)
            .frame(width: width, height: height)
    }
}

// MARK: - What it is posted among

/// An invented video for the person's thumbnail to stand out from.
struct SocialPreviewNeighbour: Identifiable {
    let id: Int
    let title: String
    let channel: String
    let views: String
    let age: String
    let duration: String
    /// The channel's round picture is its initial on this colour.
    let tint: Color

    /// 16:9, or nil when the picture is missing.
    @MainActor var picture: NSImage? {
        if let picture = Self.pictures[id] { return picture }
        guard let url = Bundle.main.url(forResource: "social-neighbour-\(id)", withExtension: "jpg"),
              let picture = NSImage(contentsOf: url) else { return nil }
        Self.pictures[id] = picture
        return picture
    }

    @MainActor private static var pictures: [Int: NSImage] = [:]

    /// The pictures are decoded again when a page next needs them.
    @MainActor static func releaseMemory() { pictures = [:] }

    static let all: [SocialPreviewNeighbour] = [
        .init(id: 1, title: "I Built a Cabin With Only Hand Tools", channel: "Slow Timber", views: "1.2m", age: "3 days ago", duration: "24:18", tint: .brown),
        .init(id: 2, title: "This Tiny Keyboard Changed How I Work", channel: "Desk Notes", views: "318k", age: "1 day ago", duration: "9:42", tint: .indigo),
        .init(id: 3, title: "24 Hours of Street Food in One City", channel: "Second Lunch", views: "2.7m", age: "5 days ago", duration: "31:07", tint: .orange),
        .init(id: 4, title: "Why Every Bridge Hums", channel: "Plain Physics", views: "846k", age: "2 weeks ago", duration: "14:55", tint: .teal),
        .init(id: 5, title: "Restoring a Rusted 1970s Motorbike", channel: "Garage Hours", views: "4.1m", age: "1 month ago", duration: "42:30", tint: .red),
        .init(id: 6, title: "The Perfect Loaf, Finally", channel: "Flour & Water Club", views: "592k", age: "6 days ago", duration: "17:21", tint: .pink),
        .init(id: 7, title: "I Learned to Surf in 7 Days", channel: "Try It Anyway", views: "975k", age: "4 days ago", duration: "19:03", tint: .blue),
        .init(id: 8, title: "Inside the World's Quietest Room", channel: "Odd Places", views: "3.3m", age: "3 weeks ago", duration: "11:48", tint: .purple),
    ]
}

/// What every site's page is given. A page is `viewport.width` wide and at
/// least `viewport.height` tall, grows when the post needs it, and never
/// scrolls itself: the window does. It reads `colorScheme` for the site's
/// light or dark look.
protocol SocialPreviewPage: View {
    init(media: SocialPreviewMedia, account: SocialPreviewAccount, viewport: CGSize)
}

/// The site's app on a phone. It fills a `SocialPreviewPhone` with a header,
/// what scrolls, and a footer, and reads `colorScheme` like the pages do.
protocol SocialPreviewPhonePage: View {
    init(media: SocialPreviewMedia, account: SocialPreviewAccount, screenHeight: CGFloat)
}
