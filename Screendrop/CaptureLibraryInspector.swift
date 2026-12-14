import AppKit
import QuartzCore
import SwiftUI

/// The Library's inspector: a large preview of the selection, its details,
/// and a footer of actions built like the editors' footers - one prominent
/// capsule for the main action, glass buttons for the rest.
struct CaptureLibraryInspector: View {
    let model: CaptureLibraryModel
    @State private var byteCount: Int64?
    @State private var pendingCloudDelete: CaptureLibraryItem?
    @State private var pendingCloudUpload: CaptureLibraryItem?
    @State private var similar: [CaptureLibraryItem] = []
    @State private var showsAllText = false
    @Namespace private var glass
    private var items: [CaptureLibraryItem] { model.selectedItems }
    private var index: CaptureLibraryIndex { .shared }

    var body: some View {
        Group {
            if items.isEmpty {
                EmptyStateView(
                    systemImage: "photo.on.rectangle.angled",
                    title: String(localized: "No Selection"),
                    message: String(localized: "Select a screenshot or recording to see its details.")
                )
                .transition(.popIn)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if items.count == 1, let item = items.first {
                            VStack(alignment: .leading, spacing: 0) {
                                header(item)
                                details(item)
                                recognizedText(item)
                                similarCaptures(item)
                            }
                            .transition(.popIn)
                        } else {
                            multipleSelection
                                .transition(.popIn)
                        }
                    }
                    .padding(.top, InspectorMetrics.horizontalPadding)
                    .padding(.bottom, Space.l)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .environment(\.inspectorUsesListHeaders, true)
                }
                .scrollEdgeEffectSoftIfAvailable()
                .transition(.popIn)
            }
        }
        .motion(.pop, value: items.count == 1)
        // A bar rather than an inset, so the scroll view's soft edge fades
        // the list out under the buttons instead of showing it through them.
        .safeAreaBarIfAvailable(edge: .bottom) {
            if !items.isEmpty {
                actionFooter
                    .transition(.rise)
            }
        }
        .motion(.morph, value: items.isEmpty)
        .onChange(of: items.map(\.id)) { _, _ in
            pendingCloudUpload = nil
            showsAllText = false
        }
        .task(id: similarityKey) {
            guard items.count == 1, let item = items.first else { similar = []; return }
            let ids = await index.similar(to: item.id, among: model.items.map(\.id), limit: 9)
            guard !Task.isCancelled else { return }
            similar = ids.compactMap(model.item(id:))
        }
        .task(id: items.map(\.thumbnailKey)) {
            byteCount = nil
            let urls = items.map(\.ownedURL)
            let scan = Task.detached(priority: .utility) {
                urls.reduce(Int64(0)) { total, url in
                    Task.isCancelled ? total : total + CaptureLibraryScanner.sizeOnDisk(of: url)
                }
            }
            let size = await withTaskCancellationHandler { await scan.value } onCancel: { scan.cancel() }
            guard !Task.isCancelled else { return }
            byteCount = size
        }
        .alert("Delete from cloud?", isPresented: Binding(
            get: { pendingCloudDelete != nil }, set: { if !$0 { pendingCloudDelete = nil } }
        ), presenting: pendingCloudDelete) { item in
            Button("Delete", role: .destructive) {
                model.deleteCloudCopy(item)
                pendingCloudDelete = nil
            }
            Button("Cancel", role: .cancel) { pendingCloudDelete = nil }
        } message: { _ in
            Text("This permanently removes the cloud copy and breaks its share link. Your local capture stays in the Library.")
        }
    }

    // MARK: Header

    private func header(_ item: CaptureLibraryItem) -> some View {
        VStack(alignment: .leading, spacing: Space.l) {
            preview(item)
            titleBlock(item)
        }
        .padding(.horizontal, InspectorMetrics.horizontalPadding)
    }

    /// The capture at its own shape, centred, so a tall capture reads as
    /// tall instead of being letterboxed in a wide card.
    private func preview(_ item: CaptureLibraryItem) -> some View {
        let aspect = item.pixelWidth > 0 && item.pixelHeight > 0
            ? min(max(CGFloat(item.pixelWidth) / CGFloat(item.pixelHeight), 0.5), 2.4)
            : 1.45
        return Button { model.perform(.preview) } label: {
            CaptureLibraryThumbnail(item: item)
                .aspectRatio(aspect, contentMode: .fit)
                .clipShape(.rect(cornerRadius: Radius.thumbnail, style: .continuous))
                .hairline(radius: Radius.thumbnail)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: item.isVideo ? "play.fill" : "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Palette.label)
                        .frame(width: 28, height: 28)
                        .glassEffect(.regular.interactive(), in: .circle)
                        .padding(Space.m)
                }
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, maxHeight: 220)
        .padding(.vertical, Space.xs)
        .disabled(model.isBusy)
        .accessibilityLabel("Quick Look \(item.name)")
        .help("Quick Look (Space)")
    }

    /// The capture's name, or the model's title while the name is still the
    /// default file name, then its keywords as quiet search chips.
    private func titleBlock(_ item: CaptureLibraryItem) -> some View {
        let analysis = index.analyses[item.id]
        let hasDefaultName = item.name == item.fileURL.lastPathComponent || item.name.hasPrefix("Screendrop_")
        let headline = (hasDefaultName ? analysis?.title : nil) ?? item.name
        let secondary = headline == item.name ? analysis?.title : item.name
        let keywords = analysis?.keywords ?? []
        return VStack(alignment: .leading, spacing: Space.xs) {
            Text(headline)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Palette.label)
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(headline == item.name ? "" : "Described on this Mac by Apple Intelligence")
            if let secondary {
                Text(secondary)
                    .font(.dsCaption)
                    .foregroundStyle(Palette.tertiaryLabel)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            if !keywords.isEmpty {
                LibraryFlowLayout(spacing: Space.xs) {
                    ForEach(keywords, id: \.self) { keyword in
                        Button { model.searchText = keyword } label: {
                            Tag(text: keyword)
                        }
                        .buttonStyle(.plain)
                        .help("Search for “\(keyword)”")
                    }
                }
                .padding(.top, Space.s)
            }
        }
    }

    private func show(_ scope: CaptureLibraryScope) {
        model.searchText = ""
        model.scope = scope
    }

    /// Everything about the capture as one ruled list: label on the left,
    /// value on the right. Rows that lead somewhere end in a chevron.
    private func details(_ item: CaptureLibraryItem) -> some View {
        let category = index.analyses[item.id]?.category
        return DetailList {
            if let source = item.source {
                DetailRow(String(localized: "App")) {
                    Button { show(.app(source.appKey)) } label: {
                        HStack(spacing: 5) {
                            Image(nsImage: LibraryAppIcons.icon(for: source.bundleIdentifier))
                                .resizable()
                                .frame(width: 14, height: 14)
                            Text(source.appName).lineLimit(1)
                            chevron
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(source.windowTitle.map { String(localized: "\($0)\nShow all captures from \(source.appName)") }
                        ?? String(localized: "Show all captures from \(source.appName)"))
                }
            }
            if let category, category != .other {
                DetailRow(String(localized: "Category")) {
                    Button { show(.category(category)) } label: {
                        HStack(spacing: 5) {
                            Text(category.title)
                            chevron
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Show all \(category.title)")
                }
            }
            DetailRow(String(localized: "Kind"), value: item.kindTitle)
            if let status = status(item) {
                DetailRow(String(localized: "Status")) {
                    HStack(spacing: 5) {
                        if item.hasDraft { StatusDot(color: Palette.warning) }
                        Text(status)
                    }
                }
            }
            DetailRow(String(localized: "Dimensions"), value: item.dimensions)
            if item.isVideo { DetailRow(String(localized: "Duration"), value: item.durationText) }
            DetailRow(String(localized: "Size"), value: sizeText)
            DetailRow(String(localized: "Created"), value: item.createdAt.formatted(date: .abbreviated, time: .shortened))
            // Only when it differs from Created at the shown precision.
            if item.modifiedAt.timeIntervalSince(item.createdAt) >= 60 {
                DetailRow(String(localized: "Modified"), value: item.modifiedAt.formatted(date: .abbreviated, time: .shortened))
            }
        }
        .padding(.horizontal, InspectorMetrics.horizontalPadding)
        .padding(.top, Space.xl)
        .padding(.bottom, Space.s)
    }

    private func status(_ item: CaptureLibraryItem) -> String? {
        let parts = [
            item.hasDraft ? String(localized: "Unsaved Edits") : item.hasEdits ? String(localized: "Edited") : nil,
            item.cloudURL != nil ? String(localized: "Shared") : nil,
        ].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(Palette.tertiaryLabel)
    }

    /// The text Vision read in the capture, as paragraphs. While searching,
    /// paragraphs with a match come first and the matched words are marked.
    @ViewBuilder
    private func recognizedText(_ item: CaptureLibraryItem) -> some View {
        if let analysis = index.analyses[item.id], analysis.version == CaptureAnalysis.currentVersion {
            let paragraphs = orderedParagraphs(analysis)
            if !paragraphs.isEmpty {
                let preview = 4
                InspectorSection("Text") {
                    InspectorIconButton(systemName: "doc.on.doc", help: String(localized: "Copy Text")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(analysis.text, forType: .string)
                    }
                } content: {
                    VStack(alignment: .leading, spacing: Space.m) {
                        ForEach(Array(paragraphs.prefix(showsAllText ? paragraphs.count : preview).enumerated()), id: \.offset) { _, paragraph in
                            Text(highlighted(paragraph))
                                // Only code keeps its line breaks.
                                .font(paragraph.contains("\n") ? .system(size: 11, design: .monospaced) : .dsCallout)
                                .foregroundStyle(Palette.secondaryLabel)
                                .lineSpacing(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if paragraphs.count > preview {
                            Button(showsAllText ? "Show Less" : "Show All Text") {
                                withAnimation(.foldIfAllowed) { showsAllText.toggle() }
                            }
                            .buttonStyle(.plain)
                            .font(.dsCaption.weight(.medium))
                            .foregroundStyle(Palette.accent)
                        }
                    }
                    .textSelection(.enabled)
                }
            }
        } else if index.pendingCount > 0 {
            InspectorSection("Text") {
                HStack(spacing: Space.s) {
                    ProgressView().controlSize(.mini)
                    Text("Reading text…")
                        .font(.dsCaption)
                        .foregroundStyle(Palette.secondaryLabel)
                }
            }
        }
    }

    private func orderedParagraphs(_ analysis: CaptureAnalysis) -> [String] {
        var paragraphs = CaptureReadableText.paragraphs(from: analysis.lines)
        if paragraphs.isEmpty, let transcript = analysis.transcript { paragraphs = [transcript] }
        let tokens = model.searchTokens
        guard !tokens.isEmpty else { return paragraphs }
        let matching = paragraphs.filter { paragraph in
            let folded = CaptureLibrarySearch.fold(paragraph)
            return tokens.contains { folded.contains($0) }
        }
        return matching + paragraphs.filter { !matching.contains($0) }
    }

    private func highlighted(_ paragraph: String) -> AttributedString {
        var text = AttributedString(paragraph)
        for token in model.searchTokens {
            var searchStart = text.startIndex
            while searchStart < text.endIndex,
                  let range = text[searchStart...].range(of: token, options: [.caseInsensitive, .diacriticInsensitive]) {
                text[range].backgroundColor = Palette.highlight.opacity(0.22)
                text[range].foregroundColor = Palette.label
                searchStart = range.upperBound
            }
        }
        return text
    }

    /// Captures that look alike, by Vision feature print. Choosing one
    /// selects it in the browser, widening the view if it's filtered out.
    @ViewBuilder
    private func similarCaptures(_ item: CaptureLibraryItem) -> some View {
        if !similar.isEmpty {
            InspectorSection(String(localized: "Similar")) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Space.m), count: 3), spacing: Space.m) {
                    ForEach(similar) { match in
                        Button { model.reveal(match.id) } label: {
                            CaptureLibraryThumbnail(item: match)
                                .aspectRatio(1.3, contentMode: .fit)
                                .clipShape(.rect(cornerRadius: Radius.tile, style: .continuous))
                                .hairline(radius: Radius.tile, opacity: 0.08)
                        }
                        .buttonStyle(.plain)
                        .help(match.name)
                        .accessibilityLabel("Select \(match.name)")
                    }
                }
            }
        }
    }

    private var similarityKey: String {
        guard items.count == 1, let item = items.first else { return "" }
        return "\(item.id)|\(index.analyses[item.id]?.hasFeaturePrint == true)|\(model.items.count)"
    }

    private var multipleSelection: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: Space.l) {
                SelectionPile(items: items)
                    .padding(.top, Space.l)

                Text("\(items.count) Captures")
                    .font(.dsTitle)
                    .foregroundStyle(Palette.label)
                    .contentTransition(.numericText())
                    .motion(.morphQuick, value: items.count)
            }
            .padding(.horizontal, InspectorMetrics.horizontalPadding)

            DetailList {
                DetailRow(String(localized: "Screenshots"), value: String(items.filter { !$0.isVideo }.count))
                DetailRow(String(localized: "Recordings"), value: String(items.filter(\.isVideo).count))
                DetailRow(String(localized: "Size"), value: sizeText)
            }
            .padding(.horizontal, InspectorMetrics.horizontalPadding)
            .padding(.top, Space.xl)
        }
    }

    private var sizeText: String {
        byteCount.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? String(localized: "Calculating…")
    }

    // MARK: Footer

    private var actionFooter: some View {
        let single = items.count == 1 ? items.first : nil
        return GlassEffectContainer(spacing: GlassMetrics.containerSpacing) {
            HStack(spacing: GlassMetrics.gap) {
                GlassActionCapsule(
                    title: single?.isVideo == true ? String(localized: "Edit") : String(localized: "Annotate"),
                    systemImage: single?.isVideo == true ? "film" : "pencil.tip.crop.circle",
                    isProminent: true
                ) {
                    model.perform(.edit)
                }
                .disabled(single == nil)
                .glassEffectID("edit", in: glass)

                GlassConfirmButton(
                    systemImage: "doc.on.doc",
                    help: String(localized: "Copy (⌘C)"),
                    size: GlassMetrics.actionHeight
                ) {
                    model.perform(.copy)
                }
                .glassEffectID("copy", in: glass)

                if CloudUploader.shared.isConfigured || items.contains(where: { $0.cloudURL != nil }) {
                    cloudButton(single)
                        .glassEffectID("cloud", in: glass)
                }

                moreMenu(single)
                    .glassEffectID("more", in: glass)
            }
        }
        .padding(.horizontal, InspectorMetrics.horizontalPadding)
        .padding(.top, 10)
        .padding(.bottom, 16)
        .disabled(model.isBusy)
    }

    @ViewBuilder
    private func cloudButton(_ item: CaptureLibraryItem?) -> some View {
        if let item, item.cloudURL != nil {
            GlassConfirmButton(
                systemImage: "link",
                help: String(localized: "Copy Cloud Link"),
                size: GlassMetrics.actionHeight
            ) {
                model.copyLink(item)
            }
        } else {
            GlassIconButton(
                systemImage: "icloud.and.arrow.up",
                help: String(localized: "Share to Cloud"),
                size: GlassMetrics.actionHeight
            ) {
                pendingCloudUpload = item
            }
            .disabled(item == nil)
            .popover(item: $pendingCloudUpload, arrowEdge: .top) { item in
                CloudUploadOptionsPopover(suggestedTitle: item.name) { options in
                    model.upload(item, options: options)
                }
            }
        }
    }

    private func moreMenu(_ item: CaptureLibraryItem?) -> some View {
        Menu {
            Button("Export…", systemImage: "square.and.arrow.up") { model.perform(.export) }
            if item != nil {
                Button("Rename…", systemImage: "pencil") { model.perform(.rename) }
            }
            Button("Reveal in Finder", systemImage: "folder") { model.perform(.reveal) }
            if let item, let link = item.cloudURL {
                Divider()
                if let url = URL(string: link) {
                    Link(destination: url) { Label("Open Shared Capture", systemImage: "arrow.up.right") }
                }
                Button("Delete from Cloud…", systemImage: "icloud.slash", role: .destructive) {
                    pendingCloudDelete = item
                }
            }
            Divider()
            Button("Move to Trash…", systemImage: "trash", role: .destructive) { model.perform(.trash) }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: GlassMetrics.symbolSize, weight: .semibold))
                .foregroundStyle(Palette.label)
                .frame(width: GlassMetrics.actionHeight, height: GlassMetrics.actionHeight)
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .glassEffect(.regular.interactive(), in: .circle)
        .help("More Actions")
        .accessibilityLabel("More capture actions")
    }
}

/// Lays children out in rows, wrapping to the next row when one is full.
struct LibraryFlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, rows.count - 1))
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: .unspecified)
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private func rows(width: CGFloat, subviews: Subviews) -> [(indices: [Int], width: CGFloat, height: CGFloat)] {
        var rows: [(indices: [Int], width: CGFloat, height: CGFloat)] = []
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if let last = rows.last, last.width + spacing + size.width <= width {
                rows[rows.count - 1].indices.append(index)
                rows[rows.count - 1].width += spacing + size.width
                rows[rows.count - 1].height = max(last.height, size.height)
            } else {
                rows.append(([index], size.width, size.height))
            }
        }
        return rows
    }
}


/// A ruled list of label/value rows, hairlines above and below each row,
/// like a Finder info pane.
private struct DetailList<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            content
        }
        .overlay(alignment: .top) { Palette.hairline.frame(height: 0.5) }
    }
}

private struct DetailRow<Value: View>: View {
    let title: String
    @ViewBuilder var value: Value

    init(_ title: String, @ViewBuilder value: () -> Value) {
        self.title = title
        self.value = value()
    }

    var body: some View {
        HStack(spacing: Space.l) {
            Text(title)
                .foregroundStyle(Palette.secondaryLabel)
                .fixedSize()
            Spacer(minLength: 0)
            value
                .foregroundStyle(Palette.label)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .font(.dsCallout)
        .frame(minHeight: 30)
        .overlay(alignment: .bottom) { Palette.hairline.frame(height: 0.5) }
    }
}

extension DetailRow where Value == AnyView {
    init(_ title: String, value: String) {
        self.init(title) {
            AnyView(
                Text(value)
                    .textSelection(.enabled)
                    .contentTransition(.numericText())
            )
        }
    }
}

/// A multi-selection as a loose pile of prints. Hovering it lifts the pile
/// into a row of standing cards receding to the top right. The card under
/// the pointer rises half its height out of the row and its neighbours are
/// drawn in towards it; moving along the row flips through it, scrolling
/// when it holds more cards than fit. Purely for delight: it selects nothing.
private struct SelectionPile: View {
    let items: [CaptureLibraryItem]
    @State private var isOpen = false
    /// The card under the pointer, in deck positions.
    @State private var focus: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let deckLimit = 12
    /// Cards shown at once in the deck; the rest scroll in.
    private static let window = 4
    /// Where each card of the closed pile sits, front first.
    private static let poses: [(angle: Double, x: CGFloat, y: CGFloat)] = [
        (-5, -4, 10),
        (-13, -20, -2),
        (9, 22, -8),
    ]

    private var deck: [CaptureLibraryItem] { Array(items.prefix(Self.deckLimit)) }
    /// Keeps the focused card in the middle of the window when the deck
    /// is longer than it.
    private var scroll: CGFloat {
        min(max(focus - CGFloat(Self.window - 1) / 2, 0), CGFloat(max(0, deck.count - Self.window)))
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                ForEach(Array(deck.enumerated().reversed()), id: \.element.id) { index, item in
                    card(item, index: index)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                guard !reduceMotion else { return }
                switch phase {
                case .active(let location):
                    // Bottom left is the front, top right the back; the
                    // middle half of the diagonal covers the whole deck.
                    let along = (location.x / max(geometry.size.width, 1) + 1 - location.y / max(geometry.size.height, 1)) / 2
                    // The diagonal is cut into one equal zone per card and
                    // the focus snaps to whole cards, so a card is either
                    // raised or not: never half-raised as the pointer
                    // crosses towards it.
                    let position = min(max((along - 0.25) / 0.5, 0), 1) * CGFloat(deck.count)
                    let target = min(position.rounded(.down), CGFloat(max(deck.count - 1, 0)))
                    if !isOpen {
                        withAnimation(Self.open) { isOpen = true; focus = target }
                    } else if abs(target - focus) > 0.001 {
                        withAnimation(Self.magnet) { focus = target }
                    }
                case .ended:
                    withAnimation(Self.open) { isOpen = false; focus = 0 }
                }
            }
        }
        .frame(height: 236)
        .motion(.pop, value: items.prefix(3).map(\.id))
    }

    /// The pile lifting into the deck, and settling back.
    private static let open = Animation.spring(duration: 0.55, bounce: 0.26)
    /// Cards rising and drawing together under the pointer: quick, with a
    /// little give, so the row feels magnetic rather than mechanical.
    private static let magnet = Animation.spring(duration: 0.38, bounce: 0.22)

    private func card(_ item: CaptureLibraryItem, index: Int) -> some View {
        let rel = CGFloat(index) - scroll
        // Fades as a card scrolls out past the front or the back.
        let deckOpacity = min(max(1 + rel, 0), 1) * min(max(CGFloat(Self.window) - rel, 0), 1)
        let centre = CGFloat(min(deck.count, Self.window) - 1) / 2
        let pose = Self.poses[min(index, Self.poses.count - 1)]
        // The focused card rises half its height; its neighbours rise a
        // little and lean in towards it, falling off with distance.
        let distance = CGFloat(index) - focus
        // Only a card with another in front of it rises: the front card
        // is already in full view, so lifting it would show nothing new.
        // Its neighbours rise a touch with it, and stay put while the
        // focus is on the front card.
        let covered = min(max(rel, 0), 1)
        let focusCovered = min(max(focus - scroll, 0), 1)
        let lift = isOpen ? 63 * covered * focusCovered * exp(-distance * distance / 0.35) : 0
        let pull = isOpen ? -distance * 0.45 * exp(-distance * distance / 1.5) : 0
        return Print(item: item, isStanding: isOpen)
            .modifier(DeckEffect(
                openness: isOpen ? 1 : 0,
                depth: rel - centre + pull,
                lift: lift,
                pileAngle: pose.angle,
                pileOffset: CGSize(width: pose.x, height: pose.y)
            ))
            .opacity(isOpen ? deckOpacity : index < Self.poses.count ? 1 : 0)
            .zIndex(Double(isOpen ? -rel : CGFloat(-index)))
            .transition(.asymmetric(
                insertion: .opacity
                    .combined(with: .scale(scale: 1.12))
                    .combined(with: .offset(y: -14)),
                removal: .opacity.combined(with: .scale(scale: 0.9))
            ))
            .allowsHitTesting(false)
    }
}

/// Places one print either in the flat, tilted pile or in the deck: cards
/// standing in a row one behind another, like CDs on a shelf, seen from
/// above and to the right through one shared camera. The row climbs away
/// up and to the right and every card faces left, its right edge nearer.
/// Every card is the same size and centred in the pile's frame, so applying the same camera to
/// each gives them one vanishing point. `openness` and `depth` animate, so
/// the pile lifts into the deck, and the deck scrolls, in one motion.
private struct DeckEffect: GeometryEffect {
    var openness: CGFloat
    /// Steps behind the middle of the deck; negative is in front.
    var depth: CGFloat
    /// Raised out of the row, along the card's own plane.
    var lift: CGFloat
    var pileAngle: Double
    var pileOffset: CGSize

    /// How far behind the one in front each card stands.
    private static let push: CGFloat = 44
    /// The row turned so the cards face left…
    private static let turn: CGFloat = -26 * .pi / 180
    /// …and looked down on, so it climbs as it recedes.
    private static let pitch: CGFloat = -22 * .pi / 180
    /// Far enough that the near edge is only a touch taller than the far
    /// one: a long lens, not a wide one.
    private static let cameraDistance: CGFloat = 1000
    /// The row sits a little low in the frame, leaving headroom for a
    /// raised card.
    private static let drop: CGFloat = 26

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, CGFloat> {
        get { AnimatablePair(AnimatablePair(openness, depth), lift) }
        set { openness = newValue.first.first; depth = newValue.first.second; lift = newValue.second }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        let open = openness
        let shut = 1 - open
        let x = pileOffset.width * shut
        let y = pileOffset.height * shut - lift
        let z = -depth * Self.push * open

        var transform = CATransform3DMakeTranslation(-size.width / 2, -size.height / 2, 0)
        transform = CATransform3DConcat(transform, CATransform3DMakeRotation(CGFloat(pileAngle) * .pi / 180 * shut, 0, 0, 1))
        transform = CATransform3DConcat(transform, CATransform3DMakeTranslation(x, y, z))
        transform = CATransform3DConcat(transform, CATransform3DMakeRotation(Self.turn * open, 0, 1, 0))
        transform = CATransform3DConcat(transform, CATransform3DMakeRotation(Self.pitch * open, 1, 0, 0))
        var camera = CATransform3DIdentity
        camera.m34 = -1 / Self.cameraDistance
        transform = CATransform3DConcat(transform, camera)
        transform = CATransform3DConcat(transform, CATransform3DMakeTranslation(size.width / 2, size.height / 2 + Self.drop * open, 0))
        return ProjectionTransform(transform)
    }
}

/// One capture as a print: a same-size card cropped to its top, with a
/// white edge.
private struct Print: View {
    let item: CaptureLibraryItem
    var isStanding = false

    var body: some View {
        let border: CGFloat = 3
        let radius = Radius.nested(inner: Radius.thumbnail, padding: border)
        CaptureLibraryThumbnail(item: item, fills: true)
            // In the deck a card is nearly square, like a CD case: once the
            // turn narrows it, it still reads as a screenshot, not a strip.
            .frame(width: isStanding ? 136 : 150, height: isStanding ? 120 : 108)
            .clipShape(.rect(cornerRadius: Radius.thumbnail, style: .continuous))
            .padding(border)
            .background(.white, in: .rect(cornerRadius: radius, style: .continuous))
            .hairline(radius: radius, opacity: 0.08)
            // A contact edge and a short, faint drop: enough to lift each
            // print off the one below without a grey halo around the pile.
            .shadow(color: .black.opacity(0.08), radius: 1, y: 0.5)
            .shadow(color: .black.opacity(0.07), radius: 5, y: 2)
    }
}
