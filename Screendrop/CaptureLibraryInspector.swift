import AppKit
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
                    title: "No Selection",
                    message: "Select a screenshot or recording to see its details."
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
                DetailRow("App") {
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
                    .help(source.windowTitle.map { "\($0)\nShow all captures from \(source.appName)" }
                        ?? "Show all captures from \(source.appName)")
                }
            }
            if let category, category != .other {
                DetailRow("Category") {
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
            DetailRow("Kind", value: item.kindTitle)
            if let status = status(item) {
                DetailRow("Status") {
                    HStack(spacing: 5) {
                        if item.hasDraft { StatusDot(color: Palette.warning) }
                        Text(status)
                    }
                }
            }
            DetailRow("Dimensions", value: item.dimensions)
            if item.isVideo { DetailRow("Duration", value: item.durationText) }
            DetailRow("Size", value: sizeText)
            DetailRow("Created", value: item.createdAt.formatted(date: .abbreviated, time: .shortened))
            // Only when it differs from Created at the shown precision.
            if item.modifiedAt.timeIntervalSince(item.createdAt) >= 60 {
                DetailRow("Modified", value: item.modifiedAt.formatted(date: .abbreviated, time: .shortened))
            }
        }
        .padding(.horizontal, InspectorMetrics.horizontalPadding)
        .padding(.top, Space.xl)
        .padding(.bottom, Space.s)
    }

    private func status(_ item: CaptureLibraryItem) -> String? {
        let parts = [
            item.hasDraft ? "Unsaved Edits" : item.hasEdits ? "Edited" : nil,
            item.cloudURL != nil ? "Shared" : nil,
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
                    InspectorIconButton(systemName: "doc.on.doc", help: "Copy Text") {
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
            InspectorSection("Similar") {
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

    /// Where each card of the pile sits, front first.
    private static let stackPoses: [(angle: Double, x: CGFloat, y: CGFloat)] = [
        (-5, -4, 10),
        (-13, -20, -2),
        (9, 22, -8),
    ]

    private func stackCard(_ item: CaptureLibraryItem) -> some View {
        let border: CGFloat = 3
        let radius = Radius.nested(inner: Radius.thumbnail, padding: border)
        return CaptureLibraryThumbnail(item: item, fills: true)
            .frame(width: 150, height: 108)
            .clipShape(.rect(cornerRadius: Radius.thumbnail, style: .continuous))
            .padding(border)
            .background(.white, in: .rect(cornerRadius: radius, style: .continuous))
            .hairline(radius: radius, opacity: 0.08)
            // A contact edge and a short, faint drop: enough to lift each
            // print off the one below without a grey halo around the pile.
            .shadow(color: .black.opacity(0.08), radius: 1, y: 0.5)
            .shadow(color: .black.opacity(0.07), radius: 5, y: 2)
    }

    private var multipleSelection: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: Space.l) {
                // A loose pile of prints: same-size cards, cropped to
                // their top, with a white edge, turned a little each way.
                // A newly selected capture drops onto the top of the pile.
                ZStack {
                    ForEach(Array(items.prefix(3).enumerated().reversed()), id: \.element.id) { index, item in
                        let pose = Self.stackPoses[index]
                        stackCard(item)
                            .rotationEffect(.degrees(pose.angle))
                            .offset(x: pose.x, y: pose.y)
                            .zIndex(Double(-index))
                            .transition(.asymmetric(
                                insertion: .opacity
                                    .combined(with: .scale(scale: 1.12))
                                    .combined(with: .offset(y: -14)),
                                removal: .opacity.combined(with: .scale(scale: 0.9))
                            ))
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 176)
                .padding(.top, Space.l)
                .motion(.pop, value: items.prefix(3).map(\.id))

                Text("\(items.count) Captures")
                    .font(.dsTitle)
                    .foregroundStyle(Palette.label)
                    .contentTransition(.numericText())
                    .motion(.morphQuick, value: items.count)
            }
            .padding(.horizontal, InspectorMetrics.horizontalPadding)

            DetailList {
                DetailRow("Screenshots", value: "\(items.filter { !$0.isVideo }.count)")
                DetailRow("Recordings", value: "\(items.filter(\.isVideo).count)")
                DetailRow("Size", value: sizeText)
            }
            .padding(.horizontal, InspectorMetrics.horizontalPadding)
            .padding(.top, Space.xl)
        }
    }

    private var sizeText: String {
        byteCount.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "Calculating…"
    }

    // MARK: Footer

    private var actionFooter: some View {
        let single = items.count == 1 ? items.first : nil
        return GlassEffectContainer(spacing: GlassMetrics.containerSpacing) {
            HStack(spacing: GlassMetrics.gap) {
                GlassActionCapsule(
                    title: single?.isVideo == true ? "Edit" : "Annotate",
                    systemImage: single?.isVideo == true ? "film" : "pencil.tip.crop.circle",
                    isProminent: true
                ) {
                    model.perform(.edit)
                }
                .disabled(single == nil)
                .glassEffectID("edit", in: glass)

                GlassConfirmButton(
                    systemImage: "doc.on.doc",
                    help: "Copy (⌘C)",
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
                help: "Copy Cloud Link",
                size: GlassMetrics.actionHeight
            ) {
                model.copyLink(item)
            }
        } else {
            GlassIconButton(
                systemImage: "icloud.and.arrow.up",
                help: "Share to Cloud",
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
