//
//  StudioScriptPane.swift
//  Screendrop
//
//  The narration as a document beside the preview: read it, fix what the
//  transcriber misheard, and cut the video by cutting its words. One text
//  serves the captions and the edit, so a correction shows in the captions
//  and a cut word stays on the page, struck through, to be put back.
//
//  Clicking a word jumps there; shift-click selects a passage; Delete cuts
//  it; double-click (or Return) corrects a word. Fillers, long pauses and
//  sentences started over are suggested in place and can be reviewed one
//  by one. ⌘F searches, with Replace All for words it keeps mishearing.
//

import AppKit
import SwiftUI

/// The pane's open state, shared by the window that shows it and the
/// Captions card that opens it.
enum StudioScriptPaneMetrics {
    static let openKey = "StudioScriptPaneOpen"
    static let width: CGFloat = 340
    /// Around the pane, where it stands off the window's edge and the row.
    static let margin: CGFloat = 12
}

struct StudioScriptPane: View {
    @Bindable var model: RecordingStudioModel
    let onClose: () -> Void

    @State private var selection: ClosedRange<Int>?
    @State private var editingIndex: Int?
    @State private var query = ""
    @State private var replacement = ""
    @State private var showsReplace = false
    @State private var currentMatch = 0
    @State private var isReviewing = false
    /// The kind of suggestion the review lists; nil lists every kind.
    @State private var reviewFilter: TranscriptSuggestion.Kind?
    @State private var isVocabularyPresented = false
    @State private var replaceResult: String?
    /// Asks the script to bring a word into view; set by search and review.
    @State private var scrollTarget: Int?
    @FocusState private var focus: Focus?
    @AppStorage(ScreendropPreferences.studioAutoTranscribeKey) private var autoTranscribe = true

    private enum Focus: Hashable {
        case search
        case replace
        case script
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background {
            // ⌘F lands in the search field while the pane is open.
            Button("Find") { focus = .search }
                .keyboardShortcut("f", modifiers: .command)
                .hidden()
        }
        .onChange(of: model.transcriptWords.count) {
            // Words were merged or replaced: indices moved under these.
            selection = nil
            editingIndex = nil
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 6) {
            if showsReview {
                InspectorIconButton(systemName: "chevron.left", help: "Back to the Script (Esc)", action: closeReview)
                    .padding(.leading, -6)
                    .transition(.blurPop)
            }
            Text(showsReview ? "Suggested Cuts" : "Script")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.label)
                .contentTransition(.opacity)
            if model.transcriptionState.isTranscribing {
                ProgressView()
                    .controlSize(.mini)
                    .transition(.blurPop)
            }
            Spacer(minLength: 8)
            if (model.hasSubtitles || model.canTranscribe) && !showsReview {
                optionsMenu
            }
            InspectorClearButton(help: "Close Script", action: onClose)
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .frame(height: 44)
        .motion(.morphQuick, value: showsReview)
    }

    private var showsReview: Bool {
        isReviewing && model.hasTranscriptWords && !model.transcriptSuggestions.isEmpty
    }

    private func openReview(_ kind: TranscriptSuggestion.Kind?) {
        reviewFilter = kind
        withAnimation(.morphIfAllowed) { isReviewing = true }
    }

    private func closeReview() {
        withAnimation(.morphIfAllowed) { isReviewing = false }
        focus = .script
    }

    private var optionsMenu: some View {
        Menu {
            if model.canTranscribe {
                Button("Transcribe Again") {
                    withAnimation(.morphIfAllowed) { model.transcribe() }
                }
                .disabled(model.transcriptionState.isTranscribing)
            }
            Button("Custom Words…") { isVocabularyPresented = true }
            Toggle("Transcribe New Recordings Automatically", isOn: $autoTranscribe)
            if model.hasSubtitles {
                Divider()
                Button("Remove Transcript", role: .destructive) {
                    withAnimation(.morphIfAllowed) { model.removeTranscription() }
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 11, weight: .bold))
                .frame(width: 24, height: 24)
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .foregroundStyle(.secondary)
        .help("Transcription options")
        .popover(isPresented: $isVocabularyPresented, arrowEdge: .bottom) {
            StudioVocabularyEditor(model: model) { isVocabularyPresented = false }
        }
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        switch model.transcriptionState {
        case .transcribing where !model.hasTranscriptWords:
            placeholder {
                ProgressView().controlSize(.small)
                Text("Transcribing narration on this Mac…")
                    .font(.inspectorLabel)
                    .foregroundStyle(.secondary)
            }
        case .failed(let failure) where !model.hasTranscriptWords:
            placeholder {
                Image(systemName: failure.systemImage)
                    .font(.system(size: 22, weight: .regular))
                    .foregroundStyle(.tertiary)
                VStack(spacing: 4) {
                    Text(failure.title)
                        .font(.system(size: 13, weight: .medium))
                    InspectorHint(failure.detail)
                        .multilineTextAlignment(.center)
                }
                if failure.canRetry, model.canTranscribe {
                    InspectorActionButton("Try Again", systemImage: "arrow.clockwise") {
                        model.transcribe()
                    }
                    .frame(width: 160)
                }
            }
        default:
            if model.hasTranscriptWords {
                editor
            } else if model.hasSubtitles {
                placeholder {
                    InspectorHint("This transcript predates editing by text. Transcribe again to edit the video from its script.")
                        .multilineTextAlignment(.center)
                    if model.canTranscribe {
                        InspectorActionButton("Transcribe Again", systemImage: "waveform") {
                            model.transcribe()
                        }
                        .frame(width: 180)
                    }
                }
            } else if model.canTranscribe {
                placeholder {
                    Image(systemName: "text.quote")
                        .font(.system(size: 22, weight: .regular))
                        .foregroundStyle(.tertiary)
                    InspectorHint("Turn your narration into an editable script, transcribed on this Mac.")
                        .multilineTextAlignment(.center)
                    InspectorActionButton("Transcribe Narration", systemImage: "waveform") {
                        withAnimation(.morphIfAllowed) { model.transcribe() }
                    }
                    .frame(width: 200)
                    InspectorToggleRow("Transcribe new recordings automatically", isOn: $autoTranscribe)
                        .frame(width: 280)
                }
            } else {
                placeholder {
                    InspectorHint("This recording has no narration to transcribe.")
                }
            }
        }
    }

    private func placeholder<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 12) {
            content()
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Editor

    private var editor: some View {
        let words = model.transcriptWords
        let matches = query.isEmpty ? [] : TranscriptSearch.matches(of: query, in: words)
        let suggestions = model.transcriptSuggestions
        return VStack(spacing: 0) {
            if isReviewing, !suggestions.isEmpty {
                StudioSuggestionReview(
                    model: model,
                    suggestions: suggestions,
                    filter: $reviewFilter,
                    onShow: show,
                    onDone: closeReview
                )
                .transition(.opacity)
            } else {
                searchBar(matchCount: matches.count, matches: matches)
                    .padding(.horizontal, InspectorCardMetrics.margin)
                    .padding(.bottom, 8)

                if !suggestions.isEmpty {
                    StudioSuggestionSummary(
                        model: model,
                        suggestions: suggestions,
                        onReview: openReview
                    )
                    .padding(.bottom, 8)
                    .transition(.blurPop)
                }
                StudioScriptText(
                    model: model,
                    suggestions: suggestions,
                    matches: matches,
                    currentMatch: matches.isEmpty ? nil : matches[min(currentMatch, matches.count - 1)],
                    selection: $selection,
                    editingIndex: $editingIndex,
                    scrollTarget: $scrollTarget,
                    onFocus: { focus = .script }
                )
                .focusable()
                .focusEffectDisabled()
                .focused($focus, equals: .script)
                .onDeleteCommand(perform: cutSelection)
                .onExitCommand {
                    editingIndex = nil
                    selection = nil
                }
                .onKeyPress(.return) {
                    guard editingIndex == nil, let selection, selection.count == 1 else { return .ignored }
                    editingIndex = selection.lowerBound
                    return .handled
                }

                if let selection {
                    selectionBar(selection)
                        .transition(.rise)
                }
            }
        }
        .motion(.morph, value: isReviewing)
        .motion(.morphQuick, value: selection == nil)
        .onChange(of: suggestions.isEmpty) { _, isEmpty in
            if isEmpty { isReviewing = false }
        }
    }

    /// Brings a suggestion's words into view on the page behind the review.
    private func show(_ suggestion: TranscriptSuggestion) {
        if let range = suggestion.words {
            scrollTarget = range.lowerBound
        } else if let after = suggestion.afterWord {
            scrollTarget = max(0, after)
        }
    }

    // MARK: Search

    private func searchBar(matchCount: Int, matches: [ClosedRange<Int>]) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField("Search", text: $query)
                    .textFieldStyle(.plain)
                    .font(.inspectorValue)
                    .focused($focus, equals: .search)
                    .onSubmit { step(1, in: matches) }
                    .onChange(of: query) {
                        currentMatch = 0
                        replaceResult = nil
                        if let first = TranscriptSearch.matches(of: query, in: model.transcriptWords).first {
                            scrollTarget = first.lowerBound
                        }
                    }
                    .onExitCommand {
                        query = ""
                        focus = .script
                    }

                if !query.isEmpty {
                    Text(matchCount == 0 ? "None" : "\(min(currentMatch, matchCount - 1) + 1)/\(matchCount)")
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                    Button { step(-1, in: matches) } label: {
                        Image(systemName: "chevron.up")
                    }
                    .buttonStyle(.plain)
                    .disabled(matchCount == 0)
                    .help("Previous match (⇧↩)")
                    .keyboardShortcut(.return, modifiers: .shift)
                    Button { step(1, in: matches) } label: {
                        Image(systemName: "chevron.down")
                    }
                    .buttonStyle(.plain)
                    .disabled(matchCount == 0)
                    .help("Next match (↩)")
                }

                Button {
                    withAnimation(.morphQuickIfAllowed) { showsReplace.toggle() }
                    if showsReplace { focus = .replace }
                } label: {
                    Image(systemName: "arrow.2.squarepath")
                        .foregroundStyle(showsReplace ? Palette.highlight : Color.secondary)
                }
                .buttonStyle(.plain)
                .help(showsReplace ? "Hide Replace" : "Replace a word everywhere")
            }
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 10)
            .inspectorField()

            if showsReplace {
                HStack(spacing: 6) {
                    TextField("Replace with", text: $replacement)
                        .textFieldStyle(.plain)
                        .font(.inspectorValue)
                        .focused($focus, equals: .replace)
                        .onSubmit(replaceAll)
                        .padding(.horizontal, 10)
                        .frame(maxWidth: .infinity)
                        .inspectorField()
                    InspectorActionButton("Replace All", systemImage: "arrow.2.squarepath", action: replaceAll)
                        .frame(width: 124)
                        .disabled(query.trimmingCharacters(in: .whitespaces).isEmpty
                            || replacement.trimmingCharacters(in: .whitespaces).isEmpty)
                        .help("Replace every whole-word match. The new spelling is added to your custom words, so the next transcription gets it right.")
                }
                .transition(.blurPop)
                if let replaceResult {
                    Text(replaceResult)
                        .font(.inspectorLabel)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 2)
                        .transition(.opacity)
                }
            }
        }
    }

    private func step(_ direction: Int, in matches: [ClosedRange<Int>]) {
        guard !matches.isEmpty else { return }
        let index = (min(currentMatch, matches.count - 1) + direction + matches.count) % matches.count
        currentMatch = index
        let match = matches[index]
        scrollTarget = match.lowerBound
        model.seekToTranscriptWord(at: match.lowerBound)
    }

    private func replaceAll() {
        let count = model.replaceInTranscript(query, with: replacement)
        if count > 0 {
            ScreendropPreferences.addTranscriptionVocabulary([replacement])
        }
        replaceResult = count == 0
            ? "No whole-word matches to replace."
            : "Replaced \(count) \(count == 1 ? "match" : "matches")."
    }

    // MARK: Selection

    private func selectionBar(_ selection: ClosedRange<Int>) -> some View {
        let words = model.transcriptWords
        let valid = selection.clamped(to: 0...max(0, words.count - 1))
        let cutCount = valid.count { !model.transcriptWordSurvives($0) }
        let liveCount = valid.count - cutCount
        return HStack(spacing: 6) {
            if liveCount > 0 {
                InspectorActionButton(
                    liveCount == 1 ? "Cut Word" : "Cut \(liveCount) Words",
                    systemImage: "scissors",
                    role: .destructive,
                    action: cutSelection
                )
                .help("Cut these words from the video (Delete)")
            }
            if cutCount > 0 {
                InspectorActionButton(
                    cutCount == 1 ? "Restore Word" : "Restore \(cutCount)",
                    systemImage: "arrow.uturn.backward"
                ) {
                    withAnimation(.morphIfAllowed) { model.restoreTranscriptWords(in: valid) }
                    self.selection = nil
                }
                .help("Put these words back into the video")
            }
            if valid.count == 1, liveCount == 1 {
                InspectorIconButton(systemName: "pencil", help: "Correct this word (Return)") {
                    editingIndex = valid.lowerBound
                }
            }
            InspectorClearButton(help: "Clear selection (Esc)") {
                self.selection = nil
            }
        }
        .padding(8)
        .background(InspectorControlPalette.cardFill)
        .overlay(alignment: .top) {
            Rectangle().fill(Palette.hairline).frame(height: 1)
        }
    }

    private func cutSelection() {
        guard let selection, editingIndex == nil else { return }
        withAnimation(.morphIfAllowed) { model.cutTranscriptWords(in: selection) }
        self.selection = nil
    }
}

// MARK: - Script text

/// The transcript as paragraphs, split where the narration pauses. Only
/// this view reads the word under the playhead, and each paragraph gets the
/// highlight only when it's in it, so playback redraws one or two
/// paragraphs, never the page.
private struct StudioScriptText: View {
    @Bindable var model: RecordingStudioModel
    let suggestions: [TranscriptSuggestion]
    let matches: [ClosedRange<Int>]
    let currentMatch: ClosedRange<Int>?
    @Binding var selection: ClosedRange<Int>?
    @Binding var editingIndex: Int?
    @Binding var scrollTarget: Int?
    let onFocus: () -> Void

    var body: some View {
        let words = model.transcriptWords
        let paragraphs = Self.paragraphs(for: words)
        let surviving = Set(model.transcriptWordSpans.map(\.index))
        let marks = Self.marks(count: words.count, suggestions: suggestions, matches: matches, current: currentMatch)
        let pauses = Dictionary(
            suggestions.filter { $0.kind == .pause }.map { ($0.afterWord ?? -1, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let active = model.activeTranscriptWordIndex

        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(paragraphs, id: \.lowerBound) { paragraph in
                        let firstLive = paragraph.first { surviving.contains($0) }
                        ScriptParagraph(
                            range: paragraph,
                            texts: paragraph.map { words[$0].displayText },
                            isCut: paragraph.map { !surviving.contains($0) },
                            marks: Array(marks[paragraph]),
                            pauses: paragraph.compactMap { index -> ScriptParagraph.Pause? in
                                guard let pause = pauses[index] else { return nil }
                                return ScriptParagraph.Pause(afterWord: index, seconds: pause.cut.upperBound - pause.cut.lowerBound + 0.7)
                            },
                            leadingPause: paragraph.lowerBound == 0 ? pauses[-1].map {
                                ScriptParagraph.Pause(afterWord: -1, seconds: $0.cut.upperBound - $0.cut.lowerBound + 0.7)
                            } : nil,
                            timestamp: firstLive.flatMap { model.editorTime(forSourceTime: words[$0].start) }.map(studioClock),
                            active: active.flatMap { paragraph.contains($0) ? $0 : nil },
                            selection: selection.flatMap { $0.overlaps(paragraph) ? $0.clamped(to: paragraph) : nil },
                            editingIndex: editingIndex.flatMap { paragraph.contains($0) ? $0 : nil },
                            actions: actions(words: words, pauses: pauses)
                        )
                        .equatable()
                        .id(paragraph.lowerBound)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .scrollContentBackground(.hidden)
            .onChange(of: active) { _, active in
                // Follow playback, but never pull the page away from a
                // passage being selected or corrected.
                guard let active, model.isPlaying, selection == nil, editingIndex == nil,
                      let paragraph = paragraphs.first(where: { $0.contains(active) }) else { return }
                withAnimation(.fade) { proxy.scrollTo(paragraph.lowerBound, anchor: .center) }
            }
            .onChange(of: scrollTarget) { _, target in
                guard let target, let paragraph = paragraphs.first(where: { $0.contains(target) }) else { return }
                withAnimation(.fade) { proxy.scrollTo(paragraph.lowerBound, anchor: .center) }
                scrollTarget = nil
            }
        }
    }

    private func actions(
        words: [RecordingTranscriptWord],
        pauses: [Int: TranscriptSuggestion]
    ) -> ScriptParagraph.Actions {
        ScriptParagraph.Actions(
            tap: { index in
                onFocus()
                let event = NSApp.currentEvent
                if event?.clickCount == 2, model.transcriptWordSurvives(index) {
                    selection = index...index
                    editingIndex = index
                    return
                }
                editingIndex = nil
                if event?.modifierFlags.contains(.shift) == true, let selection {
                    self.selection = min(selection.lowerBound, index)...max(selection.upperBound, index)
                } else {
                    selection = index...index
                    model.seekToTranscriptWord(at: index)
                }
            },
            commit: { index, text in
                model.correctTranscriptWord(at: index, to: text)
                editingIndex = nil
                onFocus()
            },
            cancelEdit: {
                editingIndex = nil
                onFocus()
            },
            cutPause: { afterWord in
                guard let pause = pauses[afterWord] else { return }
                withAnimation(.morphIfAllowed) { model.acceptSuggestions([pause]) }
            },
            seekParagraph: { index in
                model.seekToTranscriptWord(at: index)
            },
            hover: { index in
                // Hovering skims the paused preview, like the timeline.
                guard !model.isPlaying else { return }
                guard let index, words.indices.contains(index),
                      let time = model.editorTime(forSourceTime: words[index].start) else {
                    model.hoverPreviewTime = nil
                    return
                }
                model.hoverPreviewTime = time
            }
        )
    }

    /// Paragraph breaks fall where the narration pauses: a long breath
    /// anywhere, a shorter one after a sentence ends, and any sentence end
    /// once a paragraph has grown long.
    static func paragraphs(for words: [RecordingTranscriptWord]) -> [ClosedRange<Int>] {
        guard !words.isEmpty else { return [] }
        var result: [ClosedRange<Int>] = []
        var start = 0
        for index in 1..<words.count {
            let previous = words[index - 1]
            let gap = words[index].start - previous.end
            let endsSentence = previous.displayText.last.map { ".?!".contains($0) } ?? false
            let length = index - start
            if gap >= 1.2 || (endsSentence && gap >= 0.5) || (endsSentence && length >= 60) {
                result.append(start...(index - 1))
                start = index
            }
        }
        result.append(start...(words.count - 1))
        return result
    }

    private static func marks(
        count: Int,
        suggestions: [TranscriptSuggestion],
        matches: [ClosedRange<Int>],
        current: ClosedRange<Int>?
    ) -> [ScriptParagraph.Mark] {
        var marks = Array(repeating: ScriptParagraph.Mark.none, count: count)
        for suggestion in suggestions {
            guard let range = suggestion.words else { continue }
            for index in range where marks.indices.contains(index) { marks[index] = .suggested }
        }
        for match in matches {
            let mark: ScriptParagraph.Mark = match == current ? .currentMatch : .match
            for index in match where marks.indices.contains(index) { marks[index] = mark }
        }
        return marks
    }
}

/// One paragraph: its time in the margin, its words flowing beside it.
/// Equatable over what it draws, so a parent redraw on a playhead tick
/// skips every paragraph whose words didn't change state.
private struct ScriptParagraph: View, Equatable {
    enum Mark: Equatable {
        case none
        case suggested
        case match
        case currentMatch
    }

    struct Pause: Equatable {
        var afterWord: Int
        var seconds: TimeInterval
    }

    struct Actions {
        var tap: (Int) -> Void
        var commit: (Int, String) -> Void
        var cancelEdit: () -> Void
        var cutPause: (Int) -> Void
        var seekParagraph: (Int) -> Void
        var hover: (Int?) -> Void
    }

    let range: ClosedRange<Int>
    let texts: [String]
    let isCut: [Bool]
    let marks: [Mark]
    let pauses: [Pause]
    let leadingPause: Pause?
    let timestamp: String?
    let active: Int?
    let selection: ClosedRange<Int>?
    let editingIndex: Int?
    let actions: Actions

    static func == (a: ScriptParagraph, b: ScriptParagraph) -> Bool {
        a.range == b.range && a.texts == b.texts && a.isCut == b.isCut && a.marks == b.marks
            && a.pauses == b.pauses && a.leadingPause == b.leadingPause && a.timestamp == b.timestamp
            && a.active == b.active && a.selection == b.selection && a.editingIndex == b.editingIndex
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Button {
                actions.seekParagraph(firstLiveIndex ?? range.lowerBound)
            } label: {
                Text(timestamp ?? "–:––")
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(active != nil ? Palette.highlight : Palette.tertiaryLabel)
                    .frame(width: 34, alignment: .leading)
            }
            .buttonStyle(.plain)
            .disabled(timestamp == nil)
            .help(timestamp == nil ? "This paragraph was cut from the video" : "Jump here")

            TranscriptFlowLayout(spacingY: 5) {
                if let leadingPause {
                    pauseChip(leadingPause)
                }
                ForEach(Array(range.enumerated()), id: \.element) { offset, index in
                    if editingIndex == index {
                        ScriptWordEditor(
                            text: texts[offset],
                            onCommit: { actions.commit(index, $0) },
                            onCancel: actions.cancelEdit
                        )
                    } else {
                        ScriptWord(
                            text: texts[offset],
                            isCut: isCut[offset],
                            mark: marks[offset],
                            isActive: active == index,
                            isSelected: selection?.contains(index) ?? false
                        )
                        .onTapGesture { actions.tap(index) }
                        .onHover { actions.hover($0 ? index : nil) }
                    }
                    if let pause = pauses.first(where: { $0.afterWord == index }) {
                        pauseChip(pause)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var firstLiveIndex: Int? {
        zip(range, isCut).first { !$0.1 }?.0
    }

    private func pauseChip(_ pause: Pause) -> some View {
        ScriptPauseChip(seconds: pause.seconds) {
            actions.cutPause(pause.afterWord)
        }
    }
}

/// A word on the page. Its weight never changes with state: a width change
/// would reflow the paragraph on every playback tick.
private struct ScriptWord: View {
    let text: String
    let isCut: Bool
    let mark: ScriptParagraph.Mark
    let isActive: Bool
    let isSelected: Bool

    var body: some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(isCut ? Palette.tertiaryLabel : Palette.label)
            .strikethrough(isCut, color: Palette.tertiaryLabel)
            // A suggested cut is marked, not coloured in: a dotted rule in
            // the colour of cutting, quiet enough to read past.
            .underline(mark == .suggested && !isCut, pattern: .dot, color: Palette.record.opacity(0.6))
            .padding(.horizontal, 2)
            .padding(.vertical, 1)
            .background(
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(background)
            )
            .contentShape(Rectangle())
            .help(help)
    }

    private var background: Color {
        if isSelected { return Palette.highlight.opacity(isCut ? 0.14 : 0.26) }
        switch mark {
        case .currentMatch: return Color.yellow.opacity(0.7)
        case .match: return Color.yellow.opacity(0.3)
        default: break
        }
        if isActive, !isCut { return Palette.highlight.opacity(0.18) }
        return .clear
    }

    private var help: String {
        if isCut { return "Cut from the video. Select it and choose Restore to put it back." }
        if mark == .suggested { return "Suggested cut. Review it from the suggestions above." }
        return ""
    }
}

/// A word being corrected, in place, as wide as what's typed.
private struct ScriptWordEditor: View {
    @State var text: String
    let onCommit: (String) -> Void
    let onCancel: () -> Void

    @FocusState private var isFocused: Bool

    init(text: String, onCommit: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        _text = State(initialValue: text)
        self.onCommit = onCommit
        self.onCancel = onCancel
    }

    var body: some View {
        TextField("", text: $text)
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .focused($isFocused)
            .frame(width: Self.width(of: text))
            .padding(.horizontal, 3)
            .padding(.vertical, 1)
            .background(
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(InspectorControlPalette.cardFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .strokeBorder(Palette.highlight, lineWidth: 1)
            )
            .onSubmit { onCommit(text) }
            .onExitCommand(perform: onCancel)
            .onAppear { isFocused = true }
            .onChange(of: isFocused) { _, focused in
                // Clicking away keeps what was typed, like any text field.
                if !focused { onCommit(text) }
            }
    }

    private static func width(of text: String) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 13)
        let measured = (text as NSString).size(withAttributes: [.font: font]).width
        return max(36, ceil(measured) + 12)
    }
}

/// A long pause the script suggests cutting, sitting where it falls.
private struct ScriptPauseChip: View {
    let seconds: TimeInterval
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: isHovering ? "scissors" : "pause.fill")
                    .font(.system(size: 7.5, weight: .bold))
                Text(String(format: "%.1fs", seconds))
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
            }
            .foregroundStyle(isHovering ? Palette.record.opacity(0.88) : Palette.secondaryLabel)
            .padding(.horizontal, 6)
            .frame(height: 17)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(isHovering ? Palette.record.opacity(0.1) : Palette.fill)
            )
            .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .padding(.horizontal, 2)
        .help("A \(String(format: "%.1f", seconds))-second pause. Click to cut it down.")
    }
}

// MARK: - Suggestions

/// Plural nouns and timings shared by the summary and the review.
private enum StudioSuggestionText {
    static let kinds: [TranscriptSuggestion.Kind] = [.filler, .pause, .retake]

    static func noun(_ kind: TranscriptSuggestion.Kind, count: Int) -> String {
        switch kind {
        case .filler: count == 1 ? "Filler" : "Fillers"
        case .pause: count == 1 ? "Pause" : "Pauses"
        case .retake: count == 1 ? "Retake" : "Retakes"
        }
    }

    /// Where a suggestion starts in the edited video.
    static func editorSpan(of suggestion: TranscriptSuggestion, in model: RecordingStudioModel) -> Range<TimeInterval>? {
        model.clipTimeline.editorSpan(overlapping: suggestion.cut.lowerBound, sourceEnd: suggestion.cut.upperBound)
    }

    /// How much shorter the video gets if every one of these is cut.
    static func savedSeconds(_ suggestions: [TranscriptSuggestion], in model: RecordingStudioModel) -> TimeInterval {
        suggestions.reduce(0) { total, suggestion in
            guard let span = editorSpan(of: suggestion, in: model) else { return total }
            return total + (span.upperBound - span.lowerBound)
        }
    }

    static func duration(_ seconds: TimeInterval) -> String {
        seconds < 59.95 ? String(format: "%.1fs", seconds) : studioClock(seconds)
    }
}

/// What the transcript suggests cutting, at a glance: how many of each
/// kind and the time they'd save. Each count opens the review on that kind.
private struct StudioSuggestionSummary: View {
    let model: RecordingStudioModel
    let suggestions: [TranscriptSuggestion]
    let onReview: (TranscriptSuggestion.Kind?) -> Void

    @State private var isHeaderHovering = false

    var body: some View {
        let saved = StudioSuggestionText.savedSeconds(suggestions, in: model)
        VStack(alignment: .leading, spacing: 0) {
            Button { onReview(nil) } label: {
                HStack(spacing: 6) {
                    Text("Suggested Cuts")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Palette.label)
                    if saved >= 0.1 {
                        Text("saves \(StudioSuggestionText.duration(saved))")
                            .font(.inspectorLabel.monospacedDigit())
                            .foregroundStyle(Palette.secondaryLabel)
                    }
                    Spacer(minLength: 8)
                    HStack(spacing: 3) {
                        Text("Review All")
                            .font(.inspectorValue)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 8.5, weight: .bold))
                    }
                    .foregroundStyle(isHeaderHovering ? Palette.label : Palette.secondaryLabel)
                }
                .padding(.leading, 12)
                .padding(.trailing, 12)
                .frame(height: InspectorCardMetrics.headerHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isHeaderHovering = $0 }
            .help("Go through each suggestion: hear it, then cut it or keep it")

            HStack(spacing: 6) {
                ForEach(StudioSuggestionText.kinds, id: \.self) { kind in
                    let count = suggestions.count { $0.kind == kind }
                    if count > 0 {
                        StudioSuggestionCount(kind: kind, count: count) { onReview(kind) }
                    }
                }
            }
            .padding(.horizontal, InspectorCardMetrics.inset)
            .padding(.bottom, InspectorCardMetrics.inset)
        }
        .inspectorCard()
    }
}

/// One kind's count, opening the review on just that kind.
private struct StudioSuggestionCount: View {
    let kind: TranscriptSuggestion.Kind
    let count: Int
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text("\(count)")
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Palette.label)
                Text(StudioSuggestionText.noun(kind, count: count))
                    .font(.inspectorLabel)
                    .foregroundStyle(Palette.secondaryLabel)
            }
            .frame(maxWidth: .infinity)
            .inspectorField(height: 30)
            .overlay {
                if isHovering {
                    RoundedRectangle(cornerRadius: InspectorMetrics.fieldRadius, style: .continuous)
                        .fill(InspectorControlPalette.hoverFill)
                }
            }
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help("Review the \(StudioSuggestionText.noun(kind, count: count).lowercased())")
    }
}

// MARK: - Suggestion review

/// The suggestions as a list to work down. The focused one opens to show
/// Play, Keep and Cut; acting on it moves to the next, so a whole pass is
/// a run of single clicks, or ↓ and Delete from the keyboard.
private struct StudioSuggestionReview: View {
    @Bindable var model: RecordingStudioModel
    let suggestions: [TranscriptSuggestion]
    @Binding var filter: TranscriptSuggestion.Kind?
    let onShow: (TranscriptSuggestion) -> Void
    let onDone: () -> Void

    @State private var focusedID: String?
    @FocusState private var isFocused: Bool

    init(
        model: RecordingStudioModel,
        suggestions: [TranscriptSuggestion],
        filter: Binding<TranscriptSuggestion.Kind?>,
        onShow: @escaping (TranscriptSuggestion) -> Void,
        onDone: @escaping () -> Void
    ) {
        self.model = model
        self.suggestions = suggestions
        self._filter = filter
        self.onShow = onShow
        self.onDone = onDone
        // Focused from the first frame, so the first row is open as the
        // review appears rather than opening a frame later.
        _focusedID = State(initialValue: Self.shown(suggestions, kind: filter.wrappedValue).first?.id)
    }

    private var shown: [TranscriptSuggestion] {
        Self.shown(suggestions, kind: filter)
    }

    private static func shown(_ suggestions: [TranscriptSuggestion], kind: TranscriptSuggestion.Kind?) -> [TranscriptSuggestion] {
        guard let kind else { return suggestions }
        return suggestions.filter { $0.kind == kind }
    }

    var body: some View {
        let shown = shown
        VStack(spacing: 0) {
            filterBar
                .padding(.horizontal, InspectorCardMetrics.margin)
                .padding(.bottom, 8)

            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVStack(spacing: 2) {
                        ForEach(shown) { suggestion in
                            StudioSuggestionRow(
                                model: model,
                                suggestion: suggestion,
                                isFocused: focusedID == suggestion.id,
                                onSelect: { select(suggestion) },
                                onPlay: {
                                    select(suggestion)
                                    model.previewSuggestion(suggestion)
                                },
                                onKeep: { resolve(suggestion, in: shown, cut: false) },
                                onCut: { resolve(suggestion, in: shown, cut: true) }
                            )
                            .id(suggestion.id)
                        }
                    }
                    .padding(4)
                    .inspectorCard()
                    .padding(.bottom, 12)
                }
                .scrollContentBackground(.hidden)
                // Another kind is another list: it fades in whole, rather
                // than each row sliding from where some other row stood.
                .id(filter)
                .transition(.opacity.animation(.fade))
                .onChange(of: focusedID) { _, id in
                    guard let id else { return }
                    withAnimation(.fade) { proxy.scrollTo(id) }
                }
            }

            footer(shown)
        }
        .motion(.morph, value: shown.map(\.id))
        .motion(.morphQuick, value: focusedID)
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onKeyPress(.upArrow) { move(-1, in: shown) }
        .onKeyPress(.downArrow) { move(1, in: shown) }
        .onDeleteCommand {
            if let current = shown.first(where: { $0.id == focusedID }) {
                resolve(current, in: shown, cut: true)
            }
        }
        .onExitCommand(perform: onDone)
        .onAppear { isFocused = true }
        .onChange(of: suggestions.map(\.kind)) {
            // The last of a kind went: show every kind that's left.
            if let filter, !suggestions.contains(where: { $0.kind == filter }) {
                self.filter = nil
                focusedID = suggestions.first?.id
            }
        }
    }

    private var filterBar: some View {
        let kinds = StudioSuggestionText.kinds.filter { kind in suggestions.contains { $0.kind == kind } }
        let options: [TranscriptSuggestion.Kind?] = [nil] + kinds.map(Optional.some)
        return InspectorSegmented(
            options: options,
            isSelected: { $0 == filter },
            onTap: { kind in
                // One update for the list and its focus, so the new first
                // row arrives open instead of opening after it lands.
                var transaction = Transaction(animation: .fade)
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    filter = kind
                    focusedID = Self.shown(suggestions, kind: kind).first?.id
                }
            }
        ) { option in
            let count = option.map { kind in suggestions.count { $0.kind == kind } } ?? suggestions.count
            HStack(spacing: 4) {
                Text(option.map { StudioSuggestionText.noun($0, count: 2) } ?? "All")
                    .font(.inspectorSegment)
                Text("\(count)")
                    .font(.inspectorNumeric)
                    .foregroundStyle(Palette.tertiaryLabel)
            }
        }
    }

    private func footer(_ shown: [TranscriptSuggestion]) -> some View {
        let saved = StudioSuggestionText.savedSeconds(shown, in: model)
        let title = filter.map { "Cut All \(StudioSuggestionText.noun($0, count: shown.count))" } ?? "Cut All"
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text("\(shown.count) \(shown.count == 1 ? "cut" : "cuts")")
                    .font(.inspectorValue)
                    .foregroundStyle(Palette.label)
                Text("Saves \(StudioSuggestionText.duration(saved))")
                    .font(.inspectorLabel.monospacedDigit())
                    .foregroundStyle(Palette.secondaryLabel)
            }
            Spacer(minLength: 8)
            InspectorActionButton(title, systemImage: "scissors", role: .destructive) {
                withAnimation(.morphIfAllowed) { model.acceptSuggestions(shown) }
            }
            .frame(width: 150)
            .help("Cut every suggestion in this list, in one step you can undo")
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .background(InspectorControlPalette.cardFill)
        .overlay(alignment: .top) {
            Rectangle().fill(Palette.hairline).frame(height: 1)
        }
    }

    private func select(_ suggestion: TranscriptSuggestion) {
        focusedID = suggestion.id
        isFocused = true
        onShow(suggestion)
    }

    private func move(_ step: Int, in shown: [TranscriptSuggestion]) -> KeyPress.Result {
        guard !shown.isEmpty else { return .ignored }
        let current = shown.firstIndex { $0.id == focusedID } ?? (step > 0 ? -1 : shown.count)
        let next = min(max(current + step, 0), shown.count - 1)
        select(shown[next])
        return .handled
    }

    /// Cuts or keeps a suggestion, then focuses the one after it (or the
    /// one before, at the end of the list).
    private func resolve(_ suggestion: TranscriptSuggestion, in shown: [TranscriptSuggestion], cut: Bool) {
        let index = shown.firstIndex { $0.id == suggestion.id }
        let rest = shown.filter { $0.id != suggestion.id }
        let next = index.flatMap { rest.indices.contains($0) ? rest[$0] : rest.last }
        withAnimation(.morphIfAllowed) {
            if cut {
                model.acceptSuggestions([suggestion])
            } else {
                model.dismissSuggestion(suggestion)
            }
        }
        focusedID = next?.id
        if let next { onShow(next) }
        isFocused = true
    }
}

/// One suggestion: where it falls, and the words around it with the cut
/// marked the way a deletion is in a diff.
private struct StudioSuggestionRow: View {
    let model: RecordingStudioModel
    let suggestion: TranscriptSuggestion
    let isFocused: Bool
    let onSelect: () -> Void
    let onPlay: () -> Void
    let onKeep: () -> Void
    let onCut: () -> Void

    @State private var isHovering = false
    @Environment(\.colorScheme) private var colorScheme

    private static let timeColumn: CGFloat = 38

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(time.map(studioClock) ?? "–:––")
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(isFocused ? Palette.highlight : Palette.secondaryLabel)
                    Text(suggestion.kind.title)
                        .font(.system(size: 10))
                        .foregroundStyle(Palette.tertiaryLabel)
                }
                .frame(width: Self.timeColumn, alignment: .leading)

                Text(snippet)
                    .font(.system(size: 12.5))
                    .lineSpacing(2)
                    .lineLimit(isFocused ? 5 : 2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if isFocused {
                HStack(spacing: 6) {
                    InspectorActionButton("Play", systemImage: "play.fill", action: onPlay)
                        .help("Hear it in context, from a moment before")
                    InspectorActionButton("Keep", systemImage: "checkmark", action: onKeep)
                        .help("Keep it in the video and move on")
                    InspectorActionButton("Cut", systemImage: "scissors", role: .destructive, action: onCut)
                        .help("Cut it and move on (Delete)")
                }
                .padding(.leading, Self.timeColumn + 10)
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 9)
        .background(
            // Nested in the card: its radius less the card's 4pt padding.
            RoundedRectangle(cornerRadius: InspectorCardMetrics.radius - 4, style: .continuous)
                .fill(isFocused
                    ? InspectorControlPalette.selectionFill(for: colorScheme)
                    : isHovering ? InspectorControlPalette.hoverFill : .clear)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .onHover { isHovering = $0 }
    }

    private var time: TimeInterval? {
        StudioSuggestionText.editorSpan(of: suggestion, in: model)?.lowerBound
    }

    /// A few words either side in the secondary colour, and the cut struck
    /// through on a faint red ground.
    private var snippet: AttributedString {
        let words = model.transcriptWords
        let context = 6
        var result = AttributedString()

        func plain(_ text: String) {
            var piece = AttributedString(text)
            piece.swiftUI.foregroundColor = Palette.secondaryLabel
            result += piece
        }
        func removed(_ text: String) {
            var piece = AttributedString(text)
            piece.swiftUI.foregroundColor = Palette.label
            piece.swiftUI.strikethroughStyle = Text.LineStyle(pattern: .solid, color: Palette.record.opacity(0.75))
            piece.swiftUI.backgroundColor = Palette.record.opacity(colorScheme == .dark ? 0.2 : 0.11)
            result += piece
        }
        func text(_ range: Range<Int>) -> String {
            range.filter { words.indices.contains($0) }.map { words[$0].displayText }.joined(separator: " ")
        }

        let before: Range<Int>
        let after: Range<Int>
        if let range = suggestion.words {
            before = max(0, range.lowerBound - context)..<range.lowerBound
            after = (range.upperBound + 1)..<min(words.count, range.upperBound + 1 + context)
            if before.lowerBound > 0 { plain("… ") }
            if !before.isEmpty { plain(text(before) + " ") }
            removed(text(range.lowerBound..<(range.upperBound + 1)))
        } else {
            let next = (suggestion.afterWord ?? -1) + 1
            before = max(0, next - context)..<next
            after = next..<min(words.count, next + context)
            if before.lowerBound > 0 { plain("… ") }
            if !before.isEmpty { plain(text(before) + " ") }
            let seconds = suggestion.cut.upperBound - suggestion.cut.lowerBound + 0.7
            // Kept on one line: a deletion split across a wrap reads as two.
            removed(String(format: "%.1fs\u{00A0}silence", seconds))
        }
        if !after.isEmpty { plain(" " + text(after)) }
        if after.upperBound < words.count { plain(" …") }
        return result
    }
}

// MARK: - Custom words

/// Words the transcriber should expect, one per line. They're used the
/// next time anything is transcribed.
private struct StudioVocabularyEditor: View {
    @Bindable var model: RecordingStudioModel
    let onClose: () -> Void

    @State private var text = ScreendropPreferences.transcriptionVocabulary.joined(separator: "\n")

    var body: some View {
        InspectorPopover(
            title: "Custom Words",
            confirmTitle: model.canTranscribe && model.hasSubtitles ? "Save & Transcribe Again" : "Save",
            width: 280,
            onCancel: onClose,
            onConfirm: {
                ScreendropPreferences.transcriptionVocabulary = text
                    .split(whereSeparator: \.isNewline)
                    .map(String.init)
                if model.canTranscribe, model.hasSubtitles {
                    model.transcribe()
                }
                onClose()
            }
        ) {
            VStack(alignment: .leading, spacing: InspectorMetrics.rowSpacing) {
                TextEditor(text: $text)
                    .font(.inspectorValue)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .inspectorField(height: 140)
                InspectorHint("Names and jargon the transcriber should expect, one per line, like Cloudflare or Durable Objects.")
            }
        }
    }
}

// MARK: - Flow layout

/// Left-aligned wrapping for the script's words. Spacing between words
/// lives in the words' own padding, so a selection across words reads as
/// one highlight; the layout only separates lines.
struct TranscriptFlowLayout: Layout {
    var spacingX: CGFloat = 0
    var spacingY: CGFloat = 3

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 240
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacingY
                rowHeight = 0
            }
            x += size.width + spacingX
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacingY
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacingX
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// A transcription that ended without a transcript, as a quiet row in the
/// Captions card: what happened in a line, why underneath, no alarm colour.
struct StudioTranscriptionNotice: View {
    let failure: RecordingTranscriptionFailure

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: failure.systemImage)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(InspectorControlPalette.cardFill)
                )
            VStack(alignment: .leading, spacing: 2) {
                Text(failure.title)
                    .font(.system(size: 12, weight: .medium))
                Text(failure.detail)
                    .font(.inspectorLabel)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(6)
        .padding(.trailing, 4)
        // Concentric with the icon tile: 4 + the 6pt inset.
        .inspectorField(height: nil, cornerRadius: 10)
    }
}
