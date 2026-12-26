//
//  ClassicStudioTimelineDock.swift
//  Screendrop
//
//  The timeline of the classic Studio layout, with its toolbar above it. The
//  lanes, ruler and playhead come from `RecordingStudioTimelineDock.swift`.
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ClassicStudioTimelineDock: View {
    @Bindable var model: RecordingStudioModel

    /// Horizontal scale of the lanes, as a multiplier over "the whole
    /// recording fits the viewport". Zoom 1 is the timeline's original
    /// fixed-width layout; anything above it scrolls.
    @State private var zoom: Double = 1
    @State private var viewportWidth: CGFloat = 1
    @State private var scrollX: CGFloat = 0
    @State private var scrollPosition = ScrollPosition(edge: .leading)
    @State private var isResetClipsConfirmationPresented = false
    /// The pointer's position over the lanes. An object rather than plain
    /// state, so a moving pointer redraws the playhead and not the dock.
    @State private var skim = StudioSkimState()
    /// The playhead is being dragged along the ruler, the clips or an
    /// empty track, which opens its head into the time readout.
    @State private var isScrubbing = false
    /// The + has opened into the things that can be added.
    @State private var isAddOpen = false
    /// Files being dragged over the tracks: which tracks they'll land on,
    /// and when.
    @State private var mediaDrop: StudioMediaDrop?
    /// The height the tracks were given by dragging the dock's top edge,
    /// kept across projects and launches; 0 shows every track.
    @AppStorage("StudioTimelineTracksHeight") private var storedTracksHeight: Double = 0
    /// The tracks' height when a resize drag began.
    /// The tracks' height as the drag began. Falls back by itself when the
    /// system cancels the drag.
    @GestureState private var resizeBase: CGFloat?
    /// How far the tracks are scrolled down, which the gutter follows.
    @State private var scrollY: CGFloat = 0
    @State private var verticalScrollPosition = ScrollPosition(edge: .top)
    /// Audio edits catch on the playhead, the video's cuts and the other
    /// audio clips.
    @AppStorage("StudioTimelineSnapping") private var snapsEdits = true
    /// Hovering the timeline shows that moment in the preview.
    @AppStorage("StudioTimelineSkimming") private var skims = true
    /// While an edge is caught on a snap point, that point: a guide runs
    /// through every track there.
    @State private var snapGuideTime: TimeInterval?
    /// Lanes muted before a lane was soloed, to put back afterwards.
    @State private var soloState: (lane: Int, mutes: [UUID: Bool])?
    /// The range being drawn by ⇧-dragging the ruler, from where it began.
    @State private var rangeAnchor: TimeInterval?
    /// True while the ruler is pressed. Lets the scrub end by itself when
    /// the system cancels the drag.
    @GestureState private var isRulerPressed = false
    /// The rows overlapping text and effects are spread over, held still
    /// while anything on the timeline is dragged.
    @State private var rowCache = StudioRowCache()
    /// Recorded clicks placed on the edited timeline, kept until the cut or
    /// the clicks change: placing thousands of them walks every clip, and the
    /// dock redraws on every scroll step.
    @State private var pressCache = StudioPressTimeCache()
    /// Whether the text and effects tracks show every row, or are tucked
    /// into one with overlapping blocks run into stacks. Tucked by default.
    @AppStorage("StudioTimelineTextRowsOpen") private var textRowsOpen = false
    @AppStorage("StudioTimelineEffectRowsOpen") private var effectRowsOpen = false
    @Namespace private var glass

    /// Below this track width the opened + shows bare glyphs, so the edit
    /// tools never run under the transport.
    private static let addLabelsMinimumWidth: CGFloat = 820
    /// Step per zoom button press / keyboard shortcut.
    private static let zoomStep: Double = 1.6
    /// How close to the viewport edge the playhead may drift before the
    /// lanes scroll to keep it in sight.
    private static let followMargin: CGFloat = 48

    private var scale: StudioTimelineScale {
        StudioTimelineScale(
            viewportWidth: viewportWidth,
            duration: model.duration,
            zoom: zoom
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            controlRow
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            // As in the web editor, a hairline closes the tool row off from
            // the tracks edge to edge, and the gutter's own line runs from
            // it to the bottom of the dock.
            Rectangle()
                .fill(Palette.hairline)
                .frame(height: 1)
            HStack(alignment: .top, spacing: 0) {
                trackGutter
                lanes
            }
            .overlay(alignment: .bottom) {
                // A dock dragged shorter than its tracks scrolls them. The
                // last row fades out while there is more below, so a track
                // cut by the window's edge reads as "scroll" and not as
                // a clipped layout.
                if fullTracksHeight - visibleTracksHeight - scrollY > 1 {
                    LinearGradient(
                        colors: [
                            Color(nsColor: .windowBackgroundColor).opacity(0),
                            Color(nsColor: .windowBackgroundColor)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 16)
                    .allowsHitTesting(false)
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color(nsColor: .separatorColor).opacity(0.45))
                .frame(height: 0.5)
        }
        .overlay(alignment: .top) { resizeHandle }
        // The Clip and Playback menus act on this window's editor.
        .focusedSceneValue(\.studioModel, model)
        .background {
            StudioKeyCommands(model: model) { command in
                switch command {
                case .toggleSnapping:
                    snapsEdits.toggle()
                    model.showNotice(snapsEdits ? "Snapping On" : "Snapping Off")
                case .toggleSkimming:
                    skims.toggle()
                    model.showNotice(skims ? "Skimming On" : "Skimming Off")
                    if !skims { model.hoverPreviewTime = nil }
                case .delete: deleteSelection()
                case .zoomIn: applyZoom(factor: Self.zoomStep, anchorTime: buttonZoomAnchor)
                case .zoomOut: applyZoom(factor: 1 / Self.zoomStep, anchorTime: buttonZoomAnchor)
                case .fit: fitTimeline()
                }
            }
        }
    }

    // MARK: Height

    /// Every track, with the room after the last.
    private var fullTracksHeight: CGFloat {
        scrollingLanesHeight
    }

    /// Every track with the gap after it, and the room under the last.
    private var scrollingLanesHeight: CGFloat {
        tracks.reduce(ClassicStudioTimelineMetrics.scrollerGutter) {
            $0 + height(of: $1) + ClassicStudioTimelineMetrics.trackSpacing
        }
    }

    // MARK: Rows

    /// Texts that overlap in time sit on rows of their own, so none hides
    /// another.
    private var textRows: StudioLaneRows {
        rows(\.text, spans: model.textTimelineBlocks.map {
            StudioLaneSpan(id: $0.item.id, editorStart: $0.editorStart, editorEnd: $0.editorEnd)
        })
    }

    /// Images and effects share a track, so they share its rows: images
    /// first, as they draw on the video.
    private var effectRows: StudioLaneRows {
        rows(\.effects, spans: model.imageTimelineBlocks.map {
            StudioLaneSpan(id: $0.item.id, editorStart: $0.editorStart, editorEnd: $0.editorEnd)
        } + model.redactionTimelineBlocks.map {
            StudioLaneSpan(id: $0.item.id, editorStart: $0.editorStart, editorEnd: $0.editorEnd)
        })
    }

    /// Packs a track's blocks onto rows. While a block or a clip's edge is
    /// dragged the rows hold still, so the block stays on its row under the
    /// pointer and the dock keeps its height; they settle on release.
    private func rows(
        _ slot: ReferenceWritableKeyPath<StudioRowCache, StudioRowCache.Entry>,
        spans makeSpans: @autoclosure () -> [StudioLaneSpan]
    ) -> StudioLaneRows {
        let cached = rowCache[keyPath: slot]
        // The spans are only built when they'll be used: this runs many
        // times a body, and a drag re-runs the body on every tick.
        if model.isDraggingTimelineBlock || model.isTrimmingClip { return cached.rows }
        let spans = makeSpans()
        // Measured on the fitted timeline, where a short block is widest
        // for its length, so zooming never reshuffles the rows.
        let fitted = StudioTimelineScale(viewportWidth: viewportWidth, duration: model.duration, zoom: 1)
        let minimumLength = fitted.pointsPerSecond > 0
            ? Double(StudioBlockMetrics.minimumWidth / fitted.pointsPerSecond)
            : 0
        let key = StudioRowCache.Key(spans: spans, minimumLength: minimumLength, duration: model.duration)
        if cached.key == key { return cached.rows }
        let rows = StudioLaneRows.packing(spans, minimumLength: minimumLength, duration: model.duration)
        rowCache[keyPath: slot] = StudioRowCache.Entry(key: key, rows: rows)
        return rows
    }

    private func rowCount(of track: StudioTrack) -> Int {
        switch track {
        case .text: textRowsOpen ? textRows.count : 1
        case .overlay: effectRowsOpen ? effectRows.count : 1
        default: 1
        }
    }

    /// Text and effects tracks with blocks overlapping, which can be
    /// tucked into a row and opened again.
    private func canTuck(_ track: StudioTrack) -> Bool {
        switch track {
        case .text: textRows.count > 1
        case .overlay: effectRows.count > 1
        default: false
        }
    }

    private func isOpen(_ track: StudioTrack) -> Bool {
        switch track {
        case .text: textRowsOpen
        case .overlay: effectRowsOpen
        default: true
        }
    }

    private func setOpen(_ isOpen: Bool, _ track: StudioTrack) {
        switch track {
        case .text: textRowsOpen = isOpen
        case .overlay: effectRowsOpen = isOpen
        default: break
        }
    }

    /// Picking a block that's tucked into a stack - on the video, or one
    /// just added - opens its track, so the block it picked can be seen.
    private func revealSelection(_ id: UUID?, on track: StudioTrack) {
        guard let id, !isOpen(track) else { return }
        let rows = track == .text ? textRows : effectRows
        if rows.stack(containing: id) != nil { setOpen(true, track) }
    }

    /// A track's height: its rows, a hairline apart.
    private func height(of track: StudioTrack) -> CGFloat {
        let rows = CGFloat(rowCount(of: track))
        return rows * track.classicHeight + (rows - 1) * ClassicStudioTimelineMetrics.rowSpacing
    }

    /// The height the tracks get: what the dock was dragged to, never more
    /// than every track needs and never less than the clips.
    private var visibleTracksHeight: CGFloat {
        let full = fullTracksHeight
        guard storedTracksHeight > 0 else { return full }
        return min(full, max(ClassicStudioTimelineMetrics.minimumTracksHeight, CGFloat(storedTracksHeight)))
    }

    /// The dock's top edge trades height between the preview and the
    /// tracks, following the pointer exactly. A double-click opens it back
    /// up to every track.
    private var resizeHandle: some View {
        Color.clear
            .frame(height: 7)
            .contentShape(Rectangle())
            .pointerStyle(.frameResize(position: .top))
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .updating($resizeBase) { _, base, _ in
                        if base == nil { base = visibleTracksHeight }
                    }
                    .onChanged { value in
                        let base = resizeBase ?? visibleTracksHeight
                        let full = fullTracksHeight
                        let height = min(full, max(ClassicStudioTimelineMetrics.minimumTracksHeight, base - value.translation.height))
                        // Dragged all the way open means "every track", so a
                        // track that appears later still shows.
                        storedTracksHeight = height >= full - 0.5 ? 0 : Double(height)
                        keepClipsInView(height: height)
                    }
            )
            .onTapGesture(count: 2) {
                withAnimation(.foldIfAllowed) { storedTracksHeight = 0 }
            }
            .help("Drag to resize the timeline. Double-click to show every track.")
            .offset(y: -3)
    }

    /// Shrinking the tracks scrolls them so the clips stay on screen.
    private func keepClipsInView(height: CGFloat) {
        var top: CGFloat = 0
        for track in tracks {
            if track == .clips { break }
            top += self.height(of: track) + ClassicStudioTimelineMetrics.trackSpacing
        }
        let bottom = top + StudioTrack.clips.classicHeight
        if scrollY > top {
            scrollY = top
            verticalScrollPosition.scrollTo(y: top)
        } else if scrollY + height < bottom {
            scrollY = bottom - height
            verticalScrollPosition.scrollTo(y: bottom - height)
        }
    }

    // MARK: Control row

    private var controlRow: some View {
        ZStack {
            HStack(spacing: 0) {
                editCluster
                Spacer(minLength: 0)
                zoomCluster
            }

            transport
        }
        .frame(height: 38)
        .motion(.morph, value: clusterKey)
    }

    /// Changes when a contextual tool appears or leaves, so the clusters
    /// morph once per change rather than on every model update.
    private var clusterKey: [Bool] {
        [canDeleteSelection, isAddOpen, model.canUndo, model.canRedo, zoom > 1.0001]
    }

    private var editCluster: some View {
        GlassEffectContainer(spacing: GlassMetrics.containerSpacing) {
            HStack(spacing: GlassMetrics.gap) {
                ClassicStudioBladeButton(model: model)
                    .glassEffectID("split", in: glass)

                addTools

                if canDeleteSelection {
                    GlassIconButton(systemImage: "trash", help: "Delete Selection (⌫)") {
                        deleteSelection()
                    }
                    .glassEffectID("delete", in: glass)
                }

                GlassIconButton(systemImage: "arrow.uturn.backward", help: "Undo (⌘Z)") {
                    model.undo()
                }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(!model.canUndo)
                .glassEffectID("undo", in: glass)
                .padding(.leading, 6)

                GlassIconButton(systemImage: "arrow.uturn.forward", help: "Redo (⇧⌘Z)") {
                    model.redo()
                }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!model.canRedo)
                .glassEffectID("redo", in: glass)
            }
        }
        .confirmationDialog(
            "Reset all clip edits?",
            isPresented: $isResetClipsConfirmationPresented
        ) {
            Button("Reset Clips", role: .destructive) {
                model.resetClips()
            }
        } message: {
            Text("Every split, trim, deletion and speed change goes back to the original recording. You can undo this.")
        }
    }

    /// One + that opens into the things that can be added over the video,
    /// melting out of it the way Delete grows out of Split, and folding
    /// back once one is picked. Labels show when the row has room for them.
    @ViewBuilder
    private var addTools: some View {
        GlassIconButton(
            systemImage: isAddOpen ? "xmark" : "plus",
            help: isAddOpen ? "Close" : "Add Text, Pixelate or Media"
        ) {
            withAnimation(.morphIfAllowed) { isAddOpen.toggle() }
        }
        .disabled(!model.isLoaded)
        .motion(.morphQuick, value: isAddOpen)
        .glassEffectID("add", in: glass)

        if isAddOpen {
            addTool("Text", systemImage: "textformat", help: "Add Text at Playhead") {
                model.addText(atEditorTime: model.currentTime)
            }
            .glassEffectID("text", in: glass)

            addTool("Pixelate", systemImage: "squareshape.split.3x3", help: "Pixelate Part of the Picture") {
                model.addRedaction(atEditorTime: model.currentTime)
            }
            .glassEffectID("pixelate", in: glass)

            addTool(
                "Media",
                systemImage: "photo.badge.plus",
                help: model.mediaDirectoryURL == nil
                    ? "Save this recording as a project to add images and audio"
                    : "Add Images, GIFs or Audio at Playhead"
            ) {
                pickMedia()
            }
            .disabled(!model.canImportMedia)
            .glassEffectID("media", in: glass)
        }
    }

    @ViewBuilder
    private func addTool(
        _ title: String,
        systemImage: String,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        let run = {
            model.pause()
            withAnimation(.morphIfAllowed) {
                isAddOpen = false
                action()
            }
        }
        if viewportWidth >= Self.addLabelsMinimumWidth {
            GlassCapsuleButton(title: title, systemImage: systemImage, action: run)
                .help(help)
        } else {
            GlassIconButton(systemImage: systemImage, help: help, action: run)
        }
    }

    /// Current time, the three playback buttons, and the cut's length. The
    /// play button is the one large shape; its glyph swaps with a symbol
    /// replace so the glass itself never jumps.
    private var transport: some View {
        HStack(spacing: 12) {
            ClassicStudioTimecodeField(model: model)
                .frame(width: 58, alignment: .trailing)

            GlassEffectContainer(spacing: GlassMetrics.containerSpacing) {
                HStack(spacing: GlassMetrics.gap) {
                    GlassIconButton(systemImage: "backward.end.fill", help: "Back to Start") {
                        model.pause()
                        model.seek(to: 0)
                    }

                    GlassIconButton(
                        systemImage: model.isPlaying ? "pause.fill" : "play.fill",
                        help: model.isPlaying ? "Pause (Space)" : "Play (Space)",
                        size: 38,
                        symbolSize: 15
                    ) {
                        model.togglePlayback()
                    }
                    .keyboardShortcut(.space, modifiers: [])
                    .motion(.morphQuick, value: model.isPlaying)

                    GlassIconButton(systemImage: "forward.end.fill", help: "Skip to End") {
                        model.pause()
                        model.seek(to: model.duration)
                    }
                }
            }
            .disabled(!model.isLoaded)

            HStack(spacing: 6) {
                Text(studioPreciseTimecode(model.duration))
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                // J/K/L speed, while it isn't plain forward play.
                if model.isPlaying, model.shuttleRate != 1 {
                    Text(RecordingStudioModel.shuttleTitle(model.shuttleRate))
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 58, alignment: .leading)
        }
    }

    private var zoomCluster: some View {
        GlassEffectContainer(spacing: GlassMetrics.containerSpacing) {
            HStack(spacing: GlassMetrics.gap) {
                if zoom > 1.0001 {
                    GlassCapsuleButton(
                        title: String(format: "%.1f×", zoom),
                        systemImage: "arrow.left.and.right"
                    ) {
                        fitTimeline()
                    }
                    .keyboardShortcut("0", modifiers: .command)
                    .help("Fit Timeline (⌘0)")
                    .glassEffectID("fit", in: glass)
                }

                GlassIconButton(
                    systemImage: "eye",
                    help: skims ? "Skimming On (⇧S)" : "Skimming Off (⇧S)",
                    isOn: skims
                ) {
                    skims.toggle()
                    if !skims { model.hoverPreviewTime = nil }
                }
                .glassEffectID("skim", in: glass)

                GlassIconButton(
                    systemImage: "arrow.right.and.line.vertical.and.arrow.left",
                    help: snapsEdits ? "Snapping On (N). Hold ⌘ while dragging to turn it around." : "Snapping Off (N)",
                    isOn: snapsEdits
                ) {
                    snapsEdits.toggle()
                }
                .glassEffectID("snap", in: glass)
                .padding(.trailing, 6)

                GlassIconButton(systemImage: "minus.magnifyingglass", help: "Zoom Out (⌘-)") {
                    applyZoom(factor: 1 / Self.zoomStep, anchorTime: buttonZoomAnchor)
                }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(zoom <= 1.0001)
                .glassEffectID("zoomOut", in: glass)

                GlassIconButton(systemImage: "plus.magnifyingglass", help: "Zoom In (⌘=)") {
                    applyZoom(factor: Self.zoomStep, anchorTime: buttonZoomAnchor)
                }
                .keyboardShortcut("=", modifiers: .command)
                .disabled(zoom >= scale.maxZoom - 0.0001)
                .glassEffectID("zoomIn", in: glass)
            }
        }
    }

    // MARK: Tracks

    /// The tracks top to bottom: what goes over the picture above the clips,
    /// what changes the camera below them, sound last. Layouts arrange the
    /// camera, so a recording without one has no layout track.
    private var tracks: [StudioTrack] {
        var tracks: [StudioTrack] = [.text, .overlay, .clips]
        // The narration's words run right under the clips they're in.
        if model.hasTranscriptWords { tracks.append(.words) }
        tracks.append(.zooms)
        if model.hasCameraVideo { tracks.append(.layouts) }
        // One lane per layer of sound, and always at least one.
        for lane in 0..<model.audioLaneCount { tracks.append(.audio(lane)) }
        return tracks
    }

    /// One glyph per track beside its row, over a hairline that keeps the
    /// column apart from the tracks.
    private var trackGutter: some View {
        VStack(spacing: 0) {
            Color.clear
                .frame(height: ClassicStudioTimelineMetrics.headerHeight + ClassicStudioTimelineMetrics.trackSpacing)
            // The glyphs ride the tracks' vertical scroll, so each stays
            // beside its row in a short timeline.
            VStack(spacing: ClassicStudioTimelineMetrics.trackSpacing) {
                ForEach(tracks) { track in
                    if case .audio(let lane) = track {
                        audioLaneGlyph(lane: lane, track: track)
                    } else if canTuck(track) {
                        tuckGlyph(for: track)
                            .frame(height: height(of: track), alignment: .top)
                    } else {
                        // A track spread over rows keeps its glyph beside
                        // the first.
                        Image(systemName: track.classicSystemImage)
                            .font(.system(size: 11.5, weight: .regular))
                            .foregroundStyle(Palette.secondaryLabel)
                            .frame(maxWidth: .infinity)
                            .frame(height: track.classicHeight)
                            .contentShape(Rectangle())
                            .help(track.classicTitle)
                            .accessibilityLabel(track.classicTitle)
                            .frame(height: height(of: track), alignment: .top)
                    }
                }
            }
            .offset(y: -scrollY)
            .frame(height: visibleTracksHeight, alignment: .top)
            .clipped()
        }
        .frame(width: ClassicStudioTimelineMetrics.gutterWidth)
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(Palette.hairline)
                .frame(width: 1)
        }
    }

    /// A track with overlapping blocks opens and tucks from its glyph. A
    /// small chevron beside it says which way a click goes; the glyph
    /// itself stays where every other track's is.
    private func tuckGlyph(for track: StudioTrack) -> some View {
        let isOpen = isOpen(track)
        let rows = rowCountWhenOpen(track)
        return Button {
            if isOpen, let id = selectedID(on: track),
               (track == .text ? textRows : effectRows).stack(containing: id) != nil {
                // Tucking hides the selected block in a stack; let go of it
                // rather than edit something out of sight.
                model.clearTimelineSelection()
            }
            setOpen(!isOpen, track)
        } label: {
            Image(systemName: track.classicSystemImage)
                .font(.system(size: 11.5, weight: .regular))
                .foregroundStyle(Palette.secondaryLabel)
                .frame(maxWidth: .infinity)
                .frame(height: track.classicHeight)
                .overlay(alignment: .trailing) {
                    Image(systemName: isOpen ? "chevron.up" : "chevron.down")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundStyle(Palette.tertiaryLabel)
                        .padding(.trailing, 4)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isOpen ? "\(track.classicTitle). Click to tuck overlapping blocks into one row." : "\(track.classicTitle). Click to show all \(rows) rows.")
        .accessibilityLabel(isOpen ? "Tuck \(track.classicTitle)" : "Show all \(track.classicTitle)")
    }

    private func selectedID(on track: StudioTrack) -> UUID? {
        switch track {
        case .text: model.selectedTextID
        case .overlay: model.selectedImageID ?? model.selectedRedactionID
        default: nil
        }
    }

    private func rowCountWhenOpen(_ track: StudioTrack) -> Int {
        switch track {
        case .text: textRows.count
        case .overlay: effectRows.count
        default: 1
        }
    }

    /// An audio lane's glyph mutes the lane; ⌥-click plays it alone, and
    /// ⌥-click again puts the other lanes back as they were.
    private func audioLaneGlyph(lane: Int, track: StudioTrack) -> some View {
        let isMuted = model.isAudioLaneMuted(lane)
        let isSoloed = soloState?.lane == lane
        return Button {
            if NSEvent.modifierFlags.contains(.option) {
                if let solo = soloState {
                    model.restoreAudioMutes(solo.mutes)
                    soloState = nil
                    if solo.lane == lane { return }
                }
                soloState = (lane, model.soloAudioLane(lane))
            } else {
                soloState = nil
                model.setAudioLaneMuted(!isMuted, lane: lane)
            }
        } label: {
            Image(systemName: isSoloed ? "headphones" : isMuted ? "speaker.slash" : track.classicSystemImage)
                .font(.system(size: 11.5, weight: .regular))
                .foregroundStyle(isSoloed ? Palette.highlight : Palette.secondaryLabel)
                .frame(maxWidth: .infinity)
                .frame(height: track.classicHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!model.audioClips.contains { $0.lane == lane })
        .help("\(track.classicTitle). Click to mute the lane, ⌥-click to hear it alone.")
        .accessibilityLabel(track.classicTitle)
    }

    private var lanes: some View {
        GeometryReader { proxy in
            // The proxy width leads the stored one by a frame, so lay the
            // lanes out from it and keep the state copy for the controls.
            let scale = StudioTimelineScale(
                viewportWidth: max(proxy.size.width, 1),
                duration: model.duration,
                zoom: zoom
            )

            VStack(spacing: ClassicStudioTimelineMetrics.trackSpacing) {
                // Clicking or dragging along the ruler, or the strip above
                // it, moves the playhead there.
                VStack(spacing: 0) {
                    Color.clear
                        .frame(height: ClassicStudioTimelineMetrics.playheadLaneHeight)

                    StudioTimelineRuler(
                        duration: model.duration,
                        pointsPerSecond: scale.pointsPerSecond,
                        // The ruler counts from the timeline's start, which
                        // sits an edge inset into the lanes.
                        scrollX: scrollX - scale.startX,
                        range: model.rangeSelection,
                        markers: model.markerEditorTimes.map(\.time)
                    )
                    .frame(height: ClassicStudioTimelineMetrics.rulerHeight)
                }
                .contentShape(Rectangle())
                .gesture(rulerGesture(scale: scale, scrollX: scrollX))
                .onChange(of: isRulerPressed) { _, isPressed in
                    // A cancelled drag never reaches `onEnded`, which would
                    // leave the playhead's readout open and the next
                    // press continuing a range.
                    if !isPressed {
                        rangeAnchor = nil
                        isScrubbing = false
                    }
                }

                // The ruler stays put while the tracks scroll under it when
                // the dock is shorter than they are.
                ScrollView(.vertical) {
                    scrollingLanes(scale: scale)
                }
                .scrollPosition($verticalScrollPosition)
                .scrollBounceBehavior(.basedOnSize)
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    geometry.contentOffset.y
                } action: { _, offset in
                    if abs(offset - scrollY) > 0.01 {
                        scrollY = offset
                    }
                }
                .frame(height: visibleTracksHeight)
            }
            // Hovering anywhere over the timeline - ruler, clips or zoom
            // lane - skims the preview to that moment.
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    skim.x = location.x
                    let hovered = track(atY: location.y)?.id
                    if skim.trackID != hovered { skim.trackID = hovered }
                    let time = scale.time(forX: location.x + scrollX)
                    model.timelineHoverTime = time
                    // The preview stays on the playhead with skimming off,
                    // and while a block or clip edge is dragged.
                    if skims, !model.isDraggingTimelineBlock, !model.isTrimmingClip {
                        model.hoverPreviewTime = time
                    }
                case .ended:
                    skim.x = nil
                    skim.trackID = nil
                    model.timelineHoverTime = nil
                    model.hoverPreviewTime = nil
                }
            }
            .overlay {
                StudioPlayheadLayer(
                    model: model,
                    skim: skim,
                    scale: scale,
                    scrollX: scrollX,
                    skims: skims,
                    isScrubbing: isScrubbing,
                    onMove: followPlayhead(to:)
                )
            }
            .overlay(alignment: .topLeading) {
                if let snapGuideTime {
                    // Where an edge has caught: one line through every track.
                    Rectangle()
                        .fill(Color(nsColor: .systemYellow))
                        .frame(width: 1)
                        .offset(x: scale.x(for: snapGuideTime) - scrollX - 0.5)
                        .allowsHitTesting(false)
                        .transaction { $0.animation = nil }
                }
            }
            .background {
                // Pinch and ⌘-scroll zoom anywhere over the tracks.
                StudioZoomGestureCatcher { factor, x in
                    applyZoom(factor: factor, anchorTime: scale.time(forX: x + scrollX))
                }
            }
            .onChange(of: proxy.size.width, initial: true) { _, width in
                viewportWidth = max(width, 1)
                clampZoom()
            }
            // Images and audio dropped from Finder land where they're let
            // go; while they're dragged over, the track each kind will land
            // on lights up with a mark at the drop point.
            .onDrop(of: [.fileURL], delegate: StudioMediaDropDelegate(
                canDrop: model.canImportMedia,
                time: { scale.time(forX: $0.x + scrollX) },
                onPreview: { preview in
                    if preview != mediaDrop { mediaDrop = preview }
                },
                onDrop: { urls, time in
                    model.importMedia(urls, atEditorTime: time)
                }
            ))
        }
        .frame(height: ClassicStudioTimelineMetrics.headerHeight + ClassicStudioTimelineMetrics.trackSpacing + visibleTracksHeight)
        .alert(
            "Some files weren't added",
            isPresented: Binding(
                get: { model.mediaImportError != nil },
                set: { if !$0 { model.mediaImportError = nil } }
            )
        ) {
            Button("OK", role: .cancel) { model.mediaImportError = nil }
        } message: {
            Text(model.mediaImportError ?? "")
        }
        .onChange(of: model.duration) { _, _ in clampZoom() }
        .onChange(of: model.selectedTextID) { _, id in revealSelection(id, on: .text) }
        .onChange(of: model.selectedRedactionID) { _, id in revealSelection(id, on: .overlay) }
        .onChange(of: model.selectedImageID) { _, id in revealSelection(id, on: .overlay) }
        // A block dragged or trimmed onto another, while tucked, would
        // vanish into a stack still selected; open the track instead.
        .onChange(of: textRows) { _, _ in revealSelection(model.selectedTextID, on: .text) }
        .onChange(of: effectRows) { _, _ in
            revealSelection(model.selectedImageID ?? model.selectedRedactionID, on: .overlay)
        }
        .onChange(of: model.audioLaneCount) { old, new in
            // A lane added below a dock set shorter than the tracks comes
            // into view.
            guard new > old, storedTracksHeight > 0, !model.isMovingAudioClip else { return }
            verticalScrollPosition.scrollTo(edge: .bottom)
        }
    }

    /// The ruler scrubs; ⇧-drag marks a range instead (as I and O do), and
    /// a plain click lets go of the range.
    private func rulerGesture(scale: StudioTimelineScale, scrollX offset: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($isRulerPressed) { _, isPressed, _ in isPressed = true }
            .onChanged { value in
                let time = scale.time(forX: value.location.x + offset)
                if rangeAnchor == nil, !isScrubbing, NSEvent.modifierFlags.contains(.shift) {
                    model.pause()
                    rangeAnchor = scale.time(forX: value.startLocation.x + offset)
                }
                if let anchor = rangeAnchor {
                    model.rangeSelection = min(anchor, time)...max(anchor, time)
                    return
                }
                if !isScrubbing {
                    isScrubbing = true
                    model.pause()
                    model.clearRange()
                }
                model.seek(to: time)
            }
            .onEnded { _ in
                if let range = model.rangeSelection, rangeAnchor != nil,
                   range.upperBound - range.lowerBound < RecordingClipSegment.minimumDuration {
                    model.clearRange()
                }
                rangeAnchor = nil
                isScrubbing = false
            }
    }

    /// The tracks that carry real edit targets live in a horizontal scroll
    /// view sized to the zoomed timeline. The ruler, playhead and track
    /// grounds stay viewport-sized and redraw against `scrollX` instead - a
    /// shape or Canvas tens of thousands of points wide would be a single
    /// oversized layer, while an AppKit view only ever draws its visible rect.
    private func scrollingLanes(scale: StudioTimelineScale) -> some View {
        ZStack(alignment: .topLeading) {
            VStack(spacing: ClassicStudioTimelineMetrics.trackSpacing) {
                ForEach(tracks) { track in
                    let isDropTarget = mediaDrop?.tracks.contains(track) == true
                    // One ground per row, a hairline apart, so the rows of
                    // a track read as one group.
                    VStack(spacing: ClassicStudioTimelineMetrics.rowSpacing) {
                        ForEach(0..<rowCount(of: track), id: \.self) { row in
                            ClassicStudioTrackGround(
                                hint: row > 0 ? nil : isDropTarget ? dropHint(for: track) : hint(for: track),
                                dropX: isDropTarget ? mediaDrop.map { scale.x(for: $0.time) - scrollX } : nil,
                                trackID: track.id,
                                skim: skim
                            )
                            .frame(height: track.classicHeight)
                        }
                    }
                    .frame(height: height(of: track))
                }
                Color.clear
                    .frame(height: ClassicStudioTimelineMetrics.scrollerGutter)
            }

            ScrollView(.horizontal) {
                VStack(spacing: ClassicStudioTimelineMetrics.trackSpacing) {
                    ForEach(tracks) { track in
                        laneContent(for: track, scale: scale)
                            .frame(width: scale.contentWidth, height: height(of: track), alignment: .top)
                    }

                    Color.clear
                        .frame(height: ClassicStudioTimelineMetrics.scrollerGutter)
                }
            }
            .scrollPosition($scrollPosition)
            // Blocks and clips land where an edit puts them, even when the
            // edit came from an animated inspector or tool-row action.
            .transaction { $0.animation = nil }
            .scrollIndicators(scale.isScrollable ? .visible : .never)
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentOffset.x
            } action: { _, offset in
                if abs(offset - scrollX) > 0.01 {
                    scrollX = offset
                }
            }
        }
        .frame(height: scrollingLanesHeight)
    }

    @ViewBuilder
    private func laneContent(for track: StudioTrack, scale: StudioTimelineScale) -> some View {
        switch track {
        case .clips:
            // The strip maps time across its own width, so inset it to the
            // timeline's start and end like every other lane.
            clipLane
                .padding(.horizontal, StudioTimelineScale.edgeInset)
        case .zooms:
            ClassicStudioZoomLane(
                model: model,
                scale: scale,
                visibleRange: scale.visibleRange(scrollX: scrollX),
                pressTimes: editorPressTimes
            )
        case .layouts:
            StudioLayoutLane(
                model: model,
                scale: scale,
                visibleRange: scale.visibleRange(scrollX: scrollX)
            )
        case .words:
            ClassicStudioWordLane(
                model: model,
                scale: scale,
                visibleRange: scale.visibleRange(scrollX: scrollX)
            )
        case .text:
            let rows = textRows
            let isTucked = !textRowsOpen && rows.count > 1
            VStack(spacing: ClassicStudioTimelineMetrics.rowSpacing) {
                ForEach(0..<(isTucked ? 1 : rows.count), id: \.self) { row in
                    StudioTextLane(
                        model: model,
                        scale: scale,
                        visibleRange: scale.visibleRange(scrollX: scrollX),
                        rows: rows,
                        row: row,
                        isTucked: isTucked,
                        onExpand: { textRowsOpen = true },
                        onScrubbing: { isScrubbing = $0 }
                    )
                }
            }
        case .overlay:
            let rows = effectRows
            let isTucked = !effectRowsOpen && rows.count > 1
            VStack(spacing: ClassicStudioTimelineMetrics.rowSpacing) {
                ForEach(0..<(isTucked ? 1 : rows.count), id: \.self) { row in
                    StudioRedactionLane(
                        model: model,
                        scale: scale,
                        visibleRange: scale.visibleRange(scrollX: scrollX),
                        rows: rows,
                        row: row,
                        isTucked: isTucked,
                        onExpand: { effectRowsOpen = true },
                        onScrubbing: { isScrubbing = $0 }
                    )
                }
            }
        case .audio(let lane):
            StudioAudioLane(
                model: model,
                lane: lane,
                snaps: snapsEdits,
                scale: scale,
                visibleRange: scale.visibleRange(scrollX: scrollX),
                onScrubbing: { isScrubbing = $0 },
                onSnapGuide: { if snapGuideTime != $0 { snapGuideTime = $0 } }
            )
        }
    }

    /// What a track says while files that will land on it are dragged over.
    private func dropHint(for track: StudioTrack) -> String? {
        switch track {
        case .overlay: "Drop to add over the video"
        case .audio: "Drop to add under the video"
        default: nil
        }
    }

    /// The track under a point in the lanes' own space (the ruler on top,
    /// then the tracks, scrolled by `scrollY`).
    private func track(atY y: CGFloat) -> StudioTrack? {
        var top = ClassicStudioTimelineMetrics.headerHeight + ClassicStudioTimelineMetrics.trackSpacing - scrollY
        guard y >= ClassicStudioTimelineMetrics.headerHeight else { return nil }
        for track in tracks {
            let trackHeight = height(of: track)
            if y >= top, y < top + trackHeight { return track }
            top += trackHeight + ClassicStudioTimelineMetrics.trackSpacing
        }
        return nil
    }

    /// An empty track explains itself at its leading edge, while the
    /// pointer is over it: every hint at once was three sentences competing
    /// with the clips for attention.
    private func hint(for track: StudioTrack) -> String? {
        switch track {
        case .zooms:
            model.zoomEnabled && model.zoomTimelineBlocks.isEmpty ? "Drag across to add a zoom" : nil
        case .layouts:
            model.cameraLayoutCues.isEmpty ? "Drag across to change the camera layout" : nil
        case .text:
            model.textOverlays.isEmpty ? "Drag across to add text" : nil
        case .overlay:
            model.redactions.isEmpty && model.imageOverlays.isEmpty
                ? "Add images and GIFs, or pixelate part of the picture, with +"
                : nil
        case .audio:
            model.audioClips.isEmpty ? "Drop music or sound here, or add it with +" : nil
        case .clips, .words:
            nil
        }
    }

    private var clipLane: some View {
        RecordingClipTimelineView(
            selectedClipID: $model.selectedClipID,
            playheadTime: $model.currentTime,
            timeline: model.clipTimeline,
            sourceDuration: model.sourceDuration,
            thumbnails: model.timelineThumbnails,
            onSelect: { model.selectClip(id: $0) },
            onSeek: { time in
                model.pause()
                model.seek(to: time)
            },
            onHover: { time in
                // The lanes' own hover tracking owns skimming and clears it
                // on leaving the timeline; this only backs it up while the
                // pointer is over the AppKit strip.
                guard let time else { return }
                model.timelineHoverTime = time
                if skims, !model.isDraggingTimelineBlock, !model.isTrimmingClip {
                    model.hoverPreviewTime = time
                }
            },
            soundRevision: model.clipSoundRevision,
            soundPeak: model.hasAudio ? { model.clipSoundPeak(fromSource: $0, to: $1) } : nil,
            onSplit: { model.splitClip(at: $0) },
            onDelete: { deleteSelection() },
            onToggleMute: { model.toggleClipMuted(id: $0) },
            onReorder: { model.moveClip(id: $0, to: $1) },
            snapPoints: clipSnapPoints,
            snaps: snapsEdits,
            onSnapGuide: { if snapGuideTime != $0 { snapGuideTime = $0 } },
            onTrimPreview: { time in
                model.isTrimmingClip = time != nil
                model.previewSourceTime(time)
            },
            onDetachAudio: { model.detachAudio(fromClipID: $0) },
            canDetachAudio: { model.canDetachAudio(fromClipID: $0) },
            onTrim: { model.trimClip($0) },
            onZoom: { factor, anchorTime in
                applyZoom(factor: factor, anchorTime: anchorTime)
            },
            onStep: { seconds in
                model.pause()
                model.seek(to: model.currentTime + seconds)
            },
            onSetSpeed: { clipID, speed in
                model.setClipSpeed(speed, forClipID: clipID)
            },
            title: model.projectDisplayName,
            onScrubbing: { isScrubbing = $0 },
            // Rarely needed, so it waits in the clips' own menu rather
            // than taking a place in the tool row.
            onResetAll: model.hasClipEdits ? { isResetClipsConfirmationPresented = true } : nil
        )
    }

    /// What a trimmed video edge catches on, besides the playhead (which
    /// the strip adds itself, so the dock need not follow it): the audio
    /// clips, markers and recorded clicks.
    private var clipSnapPoints: [TimeInterval] {
        var points: [TimeInterval] = []
        for clip in model.audioClips {
            points.append(clip.start)
            points.append(clip.end)
        }
        points.append(contentsOf: model.markerEditorTimes.map(\.time))
        points.append(contentsOf: editorPressTimes)
        return points
    }

    /// `model.visibleRecordedPressTimes`, worked out again only when the cut
    /// or the recorded clicks change.
    private var editorPressTimes: [TimeInterval] {
        let timeline = model.clipTimeline
        let presses = model.recordedPressTimes
        let key = StudioPressTimeCache.Key(
            timeline: timeline,
            count: presses.count,
            first: presses.first,
            last: presses.last
        )
        if pressCache.key == key { return pressCache.times }
        let clips = RecordingClipLookup(timeline)
        let times = presses.compactMap { clips.editorTime(forSourceTime: $0) }
        pressCache.key = key
        pressCache.times = times
        return times
    }

    // MARK: Zoom & scroll

    /// Rescales around `anchorTime`, keeping that moment under the same
    /// screen position so pinching or ⌘-scrolling doesn't shove the edit
    /// you were aiming at out of the viewport.
    private func applyZoom(factor: Double, anchorTime: TimeInterval?) {
        let current = scale
        guard current.duration > 0, factor.isFinite, factor > 0 else { return }
        let anchor = anchorTime ?? current.time(forX: scrollX + viewportWidth / 2)
        let anchorViewportX = current.x(for: anchor) - scrollX
        let next = min(max(zoom * factor, 1), current.maxZoom)
        guard abs(next - zoom) > 0.0001 else { return }

        // A pinch arrives as dozens of small steps; let the storyboard scale
        // with the lane and resample once the gesture settles.
        model.timelineThumbnails.deferSampling()
        zoom = next
        var zoomed = current
        zoomed.zoom = next
        scroll(to: zoomed.x(for: anchor) - anchorViewportX, in: zoomed)
    }

    private func fitTimeline() {
        guard zoom > 1 else { return }
        zoom = 1
        scrollX = 0
        scrollPosition.scrollTo(edge: .leading)
    }

    /// Keeps the zoom inside range after the viewport or the edited duration
    /// changes - a cut or a wider window can leave the old scale past the cap.
    private func clampZoom() {
        let clamped = min(max(zoom, 1), scale.maxZoom)
        if abs(clamped - zoom) > 0.0001 {
            zoom = clamped
        }
    }

    private func followPlayhead(to time: TimeInterval) {
        let current = scale
        guard current.isScrollable else { return }
        let x = current.x(for: time)
        guard x < scrollX + Self.followMargin
            || x > scrollX + viewportWidth - Self.followMargin else { return }
        // While playing, land the playhead a third in so there is room to
        // watch what is coming; a seek just centers it.
        let inset = model.isPlaying ? viewportWidth / 3 : viewportWidth / 2
        scroll(to: x - inset, in: current)
    }

    private func scroll(to x: CGFloat, in scale: StudioTimelineScale) {
        let clamped = min(max(x, 0), max(0, scale.contentWidth - scale.viewportWidth))
        scrollX = clamped
        scrollPosition.scrollTo(x: clamped)
    }

    /// Zoom buttons keep the playhead pinned when it is on screen, so the
    /// scale grows around the edit point rather than the viewport middle.
    private var buttonZoomAnchor: TimeInterval {
        let x = scale.x(for: model.currentTime)
        if x >= scrollX, x <= scrollX + viewportWidth {
            return model.currentTime
        }
        return scale.time(forX: scrollX + viewportWidth / 2)
    }

    /// Images, GIFs and audio to place at the playhead.
    private func pickMedia() {
        model.pause()
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.image, .audio]
        panel.prompt = "Add"
        panel.message = "Images and GIFs go over the video; audio plays under it."
        let time = model.currentTime
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        model.importMedia(panel.urls, atEditorTime: time)
    }

    private var canDeleteSelection: Bool {
        model.selectedCueID != nil || model.selectedLayoutCueID != nil
            || model.selectedTextID != nil || model.selectedRedactionID != nil
            || model.selectedImageID != nil || model.selectedAudioClipID != nil
            || model.canDeleteSelectedClip
    }

    private func deleteSelection() {
        // A marked range goes first when nothing on a track is picked.
        if model.rangeSelection != nil, !canDeleteSelection {
            model.deleteRange()
            return
        }
        if let textID = model.selectedTextID {
            model.removeText(id: textID)
        } else if let imageID = model.selectedImageID {
            model.removeImage(id: imageID)
        } else if let audioClipID = model.selectedAudioClipID {
            model.removeAudioClip(id: audioClipID)
        } else if let redactionID = model.selectedRedactionID {
            model.removeRedaction(id: redactionID)
        } else if let cueID = model.selectedCueID {
            model.removeZoomCue(id: cueID)
        } else if let cueID = model.selectedLayoutCueID {
            model.removeLayoutCue(id: cueID)
        } else if model.selectedClipID != nil {
            model.deleteSelectedClip()
        }
    }
}

private enum ClassicStudioTimelineMetrics {
    /// Between one track and the next, as in the web editor.
    static let trackSpacing: CGFloat = 4
    static let gutterWidth: CGFloat = 40
    static let playheadLaneHeight: CGFloat = 18
    static let rulerHeight: CGFloat = 20
    /// The playhead's lane and the ruler, above the first track.
    static let headerHeight = playheadLaneHeight + rulerHeight
    /// Room under the last track - with the gap after it, about what the
    /// web editor leaves - which the gutter's line runs through and the
    /// horizontal scroller uses while scrolling.
    static let scrollerGutter: CGFloat = 6
    /// The shortest the tracks get when the dock is dragged down: the clips
    /// and the space around them.
    static let minimumTracksHeight: CGFloat = 64
    /// Between the rows of one track: a hairline, so they read as one
    /// track and not as tracks of their own.
    static let rowSpacing: CGFloat = 1
}

/// What the classic timeline draws differently from the new one.
private extension StudioTrack {
    var classicHeight: CGFloat {
        switch self {
        case .words: 24
        case .zooms: 30
        default: height
        }
    }

    var classicSystemImage: String { self == .zooms ? "viewfinder" : systemImage }

    var classicTitle: String { self == .zooms ? "Zooms" : title }
}

/// The transport's current time. A click turns it into a field: type a
/// time (`12`, `1:05`, `1:05.5`) and Return goes there; Escape leaves it.
private struct ClassicStudioTimecodeField: View {
    @Bindable var model: RecordingStudioModel
    @State private var isEditing = false
    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        if isEditing {
            TextField("", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .multilineTextAlignment(.trailing)
                .focused($isFocused)
                .onSubmit {
                    if let time = Self.seconds(from: text) {
                        model.pause()
                        model.seek(to: time)
                    }
                    isEditing = false
                }
                .onExitCommand { isEditing = false }
                .onChange(of: isFocused) { _, focused in
                    if !focused { isEditing = false }
                }
                .onAppear { isFocused = true }
        } else {
            Text(studioPreciseTimecode(model.displayTime))
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(.primary.opacity(0.9))
                .contentShape(Rectangle())
                .onTapGesture {
                    model.pause()
                    text = studioPreciseTimecode(model.currentTime)
                    isEditing = true
                }
                .help("Click to type a time to go to")
        }
    }

    /// Seconds from `ss`, `m:ss` or `h:mm:ss`, each part allowing a
    /// fraction on the last.
    static func seconds(from text: String) -> TimeInterval? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":")
        guard !parts.isEmpty, parts.count <= 3 else { return nil }
        var total: TimeInterval = 0
        for part in parts {
            guard let value = Double(part), value >= 0 else { return nil }
            total = total * 60 + value
        }
        return total
    }
}

/// The scissors. Whether there is anything to cut depends on exactly where
/// the playhead is, so it is its own view: the playhead moving redraws one
/// button rather than the tool row.
private struct ClassicStudioBladeButton: View {
    let model: RecordingStudioModel

    var body: some View {
        // Read once: this body runs on every playhead tick.
        let time = model.currentTime
        // What the scissors will cut: the selected audio clip when the
        // playhead is inside it, otherwise the video.
        let audioClip = model.selectedAudioClip.flatMap { $0.start < time && time < $0.end ? $0 : nil }
        let canBlade: Bool = if !model.isLoaded {
            false
        } else if let audioClip {
            StudioAudioConform.split(audioClip, at: time) != nil
        } else {
            model.clipTimeline.split(at: time) != nil
        }
        GlassIconButton(
            systemImage: "scissors",
            help: (audioClip != nil ? "Split Audio at Playhead (⌘B)" : "Split Clip at Playhead (⌘B)")
                + ". ⇧⌘B splits the video and every audio clip."
        ) {
            model.blade(at: model.currentTime)
        }
        .disabled(!canBlade)
    }
}

/// The flat, full-width ground a track sits on. It stays pinned to the
/// viewport while the track's blocks scroll over it, so the row reads as a
/// fixed track no matter how far the timeline is zoomed. An empty track
/// names what it is for at its leading edge.
private struct ClassicStudioTrackGround: View {
    let hint: String?
    /// Where dragged files would land, in viewport points; set only on the
    /// tracks they'll land on.
    var dropX: CGFloat? = nil
    let trackID: String
    let skim: StudioSkimState

    /// A drop hint shows as long as files hang over the track; an empty
    /// track's own hint only while the pointer is on it.
    private var showsHint: Bool {
        hint != nil && (dropX != nil || skim.trackID == trackID)
    }

    var body: some View {
        Rectangle()
            .fill(dropX == nil ? Color.primary.opacity(0.04) : Palette.highlight.opacity(0.12))
            .overlay(alignment: .leading) {
                if showsHint, let hint {
                    Text(hint)
                        .font(.system(size: 11))
                        .foregroundStyle(dropX == nil ? Palette.tertiaryLabel : Palette.highlight)
                        .lineLimit(1)
                        .padding(.leading, 10)
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .topLeading) {
                if let dropX {
                    GeometryReader { proxy in
                        Capsule()
                            .fill(Palette.highlight)
                            .frame(width: 2, height: proxy.size.height)
                            .offset(x: min(max(dropX, 0), proxy.size.width) - 1)
                    }
                }
            }
            .animation(.fade, value: hint)
            .animation(.fade, value: showsHint)
            .animation(.fade, value: dropX == nil)
            .allowsHitTesting(false)
    }
}

/// Zoom cues. Dragging across empty track draws out a zoom in the gap it
/// started in; a click scrubs. Recorded clicks mark the track's floor.
/// The narration's words under the clips, each where it plays, with a thin
/// bar for how long it lasts. Click a word to jump to it; the words
/// themselves are edited in the Script. One Canvas, since a long talk is
/// thousands of words, far too many for a view each; a word whose label
/// would run into the last one shows only its bar until zoomed in.
private struct ClassicStudioWordLane: View {
    @Bindable var model: RecordingStudioModel
    let scale: StudioTimelineScale
    let visibleRange: ClosedRange<TimeInterval>

    var body: some View {
        let visible = model.transcriptWordSpans
            .filter { $0.editorEnd >= visibleRange.lowerBound && $0.editorStart <= visibleRange.upperBound }
            .sorted { $0.editorStart < $1.editorStart }
        Canvas { context, size in
            var labelEnd = -CGFloat.infinity
            for span in visible {
                let x = scale.x(for: span.editorStart)
                let endX = scale.x(for: span.editorEnd)
                let bar = CGRect(x: x, y: size.height - 5, width: max(2, endX - x - 1), height: 2)
                context.fill(
                    Path(roundedRect: bar, cornerRadius: 1),
                    with: .color(Palette.highlight.opacity(0.4))
                )
                guard x >= labelEnd + 4 else { continue }
                let label = context.resolve(
                    Text(span.text)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Palette.secondaryLabel)
                )
                let width = label.measure(in: CGSize(width: 320, height: size.height)).width
                context.draw(label, at: CGPoint(x: x, y: (size.height - 5) / 2), anchor: .leading)
                labelEnd = x + width
            }
        }
        .contentShape(Rectangle())
        .gesture(
            SpatialTapGesture().onEnded { value in
                let time = scale.time(forX: value.location.x)
                // The word under the click, else the nearest one to it.
                let span = visible.first { $0.editorStart <= time && time <= $0.editorEnd }
                    ?? visible.min { abs($0.editorStart - time) < abs($1.editorStart - time) }
                guard let span else { return }
                model.pause()
                model.seek(to: span.editorStart)
            }
        )
        .help("The narration, word by word. Click a word to jump there; edit the words in the Script.")
    }
}

private struct ClassicStudioZoomLane: View {
    @Bindable var model: RecordingStudioModel
    let scale: StudioTimelineScale
    let visibleRange: ClosedRange<TimeInterval>
    /// Every recorded click on the edited timeline.
    let pressTimes: [TimeInterval]

    var body: some View {
        let blocks = model.zoomTimelineBlocks
        StudioBlockLane(
            model: model,
            blocks: visibleBlocks(of: blocks),
            selectedID: model.selectedCueID,
            scale: scale,
            height: StudioTrack.zooms.classicHeight,
            overlap: .forbidden(spans: blocks.map {
                StudioLaneSpan(id: $0.id, editorStart: $0.editorStart, editorEnd: $0.editorEnd)
            }),
            empty: .create(tint: Palette.highlight, minimumLength: ZoomCue.minimumDuration) { range in
                model.addZoomCue(overEditorRange: range)
            },
            actions: StudioBlockLaneActions(
                select: { model.selectZoomCue(id: $0.id) },
                begin: { _ in model.beginZoomCueEdit() },
                edit: apply,
                end: { kind in model.endZoomCueEdit(actionName: kind == .move ? "Move Zoom" : "Resize Zoom") }
            ),
            decoration: { pressMarks },
            content: { block, state in content(for: block, state: state) },
            menu: { block in menu(for: block.item) },
            help: { block in
                block.item.isEnabled
                    ? "Drag to move, drag an end to resize, right-click for options"
                    : "Turned off. Right-click to turn it back on."
            }
        )
        .opacity(model.zoomEnabled ? 1 : 0.45)
        .contextMenu {
            Button("Add Zoom at Playhead", systemImage: "plus.viewfinder") {
                model.addZoomCue(at: model.currentTime)
            }
        }
    }

    /// Recorded clicks as small dots along the track's floor, so they mark
    /// where Auto Zoom would act without striping the blocks. Culled to the
    /// visible span: an hour-long take can hold thousands of clicks.
    private var pressMarks: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(visiblePressTimes.enumerated()), id: \.offset) { _, pressTime in
                Circle()
                    .fill(Color.primary.opacity(0.28))
                    .frame(width: 3, height: 3)
                    .offset(
                        x: scale.x(for: pressTime) - 1.5,
                        y: StudioTrack.zooms.classicHeight - StudioBlockMetrics.inset - 3
                    )
            }
        }
    }

    @ViewBuilder
    private func content(for block: StudioLaneBlock<ZoomCue>, state: StudioBlockState) -> some View {
        let cue = block.item
        StudioBlockLabel(
            systemImage: cue.anchorMode == .pinnedAnchor ? "scope" : "viewfinder",
            title: cue.isEnabled
                ? InspectorValueFormat.magnification(fractionDigits: 1).displayString(for: cue.zoom)
                : "Off",
            // Following the pointer is the default, so only a zoom that
            // does something else says so, ahead of its length.
            detail: (cue.isEnabled && cue.anchorMode != .pointerAnchor ? "\(cue.anchorMode.focusTitle) · " : "")
                + studioTimecode(block.editorLength),
            state: state,
            color: cue.isEnabled ? StudioBlockStyle.zoom.onTint : .secondary
        )
        .background {
            if cue.isEnabled {
                StudioBlockSurface(fill: StudioBlockStyle.zoom.fill(isHovering: state.isHovered))
            } else {
                // Hatched, so a turned-off zoom reads as "kept, not used".
                StudioBlockSurface(fill: Color.primary.opacity(0.08))
                    .overlay { StudioBlockHatch(color: .primary.opacity(0.10)) }
            }
        }
    }

    private func apply(_ edit: StudioBlockEdit<ZoomCue>) {
        let base = edit.base
        var cue = base.item
        switch edit.kind {
        case .move:
            let range = studioMovedSourceRange(
                model: model,
                editorStart: base.editorStart + edit.delta,
                editorLength: base.editorLength
            )
            cue.start = range.start
            cue.end = range.end
            model.moveZoomCue(cue)
        case .trimLeading:
            let source = model.sourceTime(atEditorTime: base.editorStart + edit.delta)
            cue.start = min(max(0, source), base.item.end - ZoomCue.minimumDuration)
            model.updateZoomCue(cue)
        case .trimTrailing:
            let source = model.sourceTime(atEditorTime: base.editorEnd + edit.delta)
            cue.end = max(base.item.start + ZoomCue.minimumDuration, min(model.sourceDuration, source))
            model.updateZoomCue(cue)
        }
    }

    @ViewBuilder
    private func menu(for cue: ZoomCue) -> some View {
        Menu("Zoom Level") {
            ForEach(Self.zoomPresets, id: \.self) { preset in
                Toggle(
                    String(format: "%g×", preset),
                    isOn: Binding(
                        get: { abs(cue.zoom - preset) < 0.01 },
                        set: { _ in edit(cue, action: "Change Zoom Level") { $0.zoom = preset } }
                    )
                )
            }
        }

        Menu("Camera Focus") {
            ForEach(ZoomAnchorMode.allCases, id: \.self) { mode in
                Toggle(
                    mode.focusTitle,
                    isOn: Binding(
                        get: { cue.anchorMode == mode },
                        set: { _ in
                            edit(cue, action: "Change Camera Focus") { updated in
                                updated.anchorMode = mode
                                if mode == .pinnedAnchor,
                                   let pointer = model.pointerLocation(at: model.currentTime) {
                                    updated.pinnedPoint = pointer
                                }
                            }
                        }
                    )
                )
            }
        }

        if model.placedZoomCueCount > 1 {
            Button("Apply to All Zooms", systemImage: "square.on.square") {
                model.applyZoomSettingsToAll(from: cue)
            }
            .help("Give every other zoom this zoom's level and camera focus")
        }

        Divider()

        Button(cue.isEnabled ? "Turn Off This Zoom" : "Turn On This Zoom",
               systemImage: cue.isEnabled ? "eye.slash" : "eye") {
            edit(cue, action: cue.isEnabled ? "Turn Off Zoom" : "Turn On Zoom") {
                $0.isEnabled.toggle()
            }
        }

        Button("Remove Zoom", systemImage: "trash", role: .destructive) {
            model.removeZoomCue(id: cue.id)
        }
    }

    /// Magnifications offered from a block's context menu.
    private static let zoomPresets: [Double] = [1.25, 1.5, 2, 2.5, 3]

    /// One undoable change to a zoom from its context menu.
    private func edit(_ cue: ZoomCue, action: String, _ change: (inout ZoomCue) -> Void) {
        var updated = cue
        change(&updated)
        model.beginZoomCueEdit()
        model.updateZoomCue(updated)
        model.endZoomCueEdit(actionName: action)
    }

    private var visiblePressTimes: [TimeInterval] {
        pressTimes.filter { visibleRange.contains($0) }
    }

    private func visibleBlocks(of blocks: [RecordingZoomTimelineBlock]) -> [StudioLaneBlock<ZoomCue>] {
        blocks
            .filter { visibleRange.reaches(start: $0.editorStart, end: $0.editorEnd) }
            .map { StudioLaneBlock(item: $0.cue, editorStart: $0.editorStart, editorEnd: $0.editorEnd) }
    }
}
