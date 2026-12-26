//
//  StudioFilmOverlays.swift
//  Screendrop
//
//  What sits over the film: the stretch swept out for a cut with its Cut
//  button, and the seams earlier cuts left, each of which brings its footage
//  back. Both live in the viewport and follow the timeline's scroll, and
//  neither reads the playhead, so playing never redraws them.
//

import SwiftUI

/// The marked stretch: a yellow frame like any other selection, over the
/// film and the words, and one button that takes it out.
struct StudioRangeOverlay: View {
    let model: RecordingStudioModel
    let scale: StudioTimelineScale
    let scrollX: CGFloat
    /// The rows the frame covers.
    let top: CGFloat
    let height: CGFloat

    private static let buttonHeight: CGFloat = 30

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Clips being trimmed or audio dragged would leave it over the
        // wrong footage for the length of the drag.
        let range = model.isTrimmingClip ? nil : model.rangeSelection
        ZStack(alignment: .topLeading) {
            Color.clear.allowsHitTesting(false)
            if let range {
                let lower = scale.x(for: range.lowerBound) - scrollX
                let upper = scale.x(for: range.upperBound) - scrollX
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color(nsColor: .systemYellow).opacity(0.2))
                    .overlay {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color(nsColor: .systemYellow), lineWidth: 2)
                    }
                    .frame(width: max(4, upper - lower), height: height)
                    .offset(x: lower, y: top)
                    .allowsHitTesting(false)

                GlassCapsuleButton(
                    title: "Cut \(Self.lengthText(range.upperBound - range.lowerBound))",
                    systemImage: "scissors",
                    height: Self.buttonHeight,
                    isProminent: true
                ) {
                    model.deleteRange()
                }
                .help("Take this stretch out of the video (⌫). The seam it leaves brings it back.")
                .fixedSize()
                .position(
                    x: Self.buttonX(lower: lower, upper: upper, width: scale.viewportWidth),
                    y: top - Self.buttonHeight / 2 - 6
                )
                .transition(reduceMotion ? .opacity : .rise)
            }
        }
        .animation(reduceMotion ? .fade : .morphQuick, value: range == nil)
    }

    /// Over the middle of what can be seen of the stretch, and never off
    /// the edge of the timeline.
    static func buttonX(lower: CGFloat, upper: CGFloat, width: CGFloat) -> CGFloat {
        let seen = (max(lower, 0) + min(upper, width)) / 2
        let margin: CGFloat = 52
        return min(max(seen, margin), max(margin, width - margin))
    }

    static func lengthText(_ seconds: TimeInterval) -> String {
        seconds < 60 ? String(format: "%.1fs", max(seconds, 0)) : studioTimecode(seconds)
    }
}

/// The seams along the film's lower edge.
struct StudioSeamLayer: View {
    let model: RecordingStudioModel
    let scale: StudioTimelineScale
    let scrollX: CGFloat
    /// The line the nubs sit on.
    let y: CGFloat

    var body: some View {
        let seams = model.isTrimmingClip || model.isDraggingTimelineBlock ? [] : shownSeams
        ZStack(alignment: .topLeading) {
            Color.clear.allowsHitTesting(false)
            ForEach(seams) { seam in
                StudioSeamNub(length: seam.length) { model.restoreSeam(seam) }
                    .position(x: scale.x(for: seam.editorTime) - scrollX, y: y)
            }
        }
    }

    /// On screen, and far enough apart to be told from one another: a talk
    /// with a hundred cuts shows the longest of each cluster until the
    /// timeline is zoomed in.
    private var shownSeams: [RecordingCutSeam] {
        var kept: [RecordingCutSeam] = []
        var lastX = -CGFloat.infinity
        for seam in model.cutSeams.sorted(by: { $0.editorTime < $1.editorTime }) {
            let x = scale.x(for: seam.editorTime) - scrollX
            guard x >= -20, x <= scale.viewportWidth + 20 else { continue }
            if x - lastX < 16, let last = kept.last {
                if seam.length > last.length { kept[kept.count - 1] = seam } else { continue }
            } else {
                kept.append(seam)
            }
            lastX = x
        }
        return kept
    }
}

/// A small mark where footage was cut. Pointed at, it says how much; a
/// click brings it back.
private struct StudioSeamNub: View {
    let length: TimeInterval
    let restore: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: restore) {
            HStack(spacing: 4) {
                if isHovering {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 9, weight: .bold))
                    Text(StudioRangeOverlay.lengthText(length))
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                } else {
                    HStack(spacing: 2) {
                        ForEach(0..<2, id: \.self) { _ in
                            Capsule().frame(width: 1.5, height: 5)
                        }
                    }
                }
            }
            .foregroundStyle(Color(nsColor: .windowBackgroundColor))
            .fixedSize()
            .padding(.horizontal, isHovering ? 9 : 5)
            .frame(height: isHovering ? 20 : 11)
            .background { Capsule().fill(Color.ink.opacity(0.88)) }
            .overlay { Capsule().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 1) }
            // Easy to hit at rest without covering the trim edges above it.
            .frame(minWidth: 20, minHeight: 20)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { isHovering = $0 }
        .motion(.morphQuick, value: isHovering)
        .zIndex(isHovering ? 1 : 0)
        .help("\(StudioRangeOverlay.lengthText(length)) was cut here. Click to bring it back.")
        .accessibilityLabel("Bring back \(StudioRangeOverlay.lengthText(length)) cut here")
    }
}

// MARK: - Words

/// The narration's words under the film, each where it plays, with the long
/// pauses between them marked. A click picks the phrase, or the pause, as
/// the stretch to cut; a drag picks from word to word. One Canvas, since a
/// long talk is thousands of words, far too many for a view each. A phrase
/// too tight for each word to stand where it's said is written as one line,
/// cut short where the next begins, until the timeline is zoomed in.
struct StudioWordLane: View {
    @Bindable var model: RecordingStudioModel
    let scale: StudioTimelineScale
    let visibleRange: ClosedRange<TimeInterval>

    static let height: CGFloat = 26

    @State private var hoverTime: TimeInterval?

    var body: some View {
        let visible = model.transcriptWordSpans
            .filter { $0.editorEnd >= visibleRange.lowerBound && $0.editorStart <= visibleRange.upperBound }
            .sorted { $0.editorStart < $1.editorStart }
        let pauses = model.transcriptPauseSpans.filter {
            $0.upperBound >= visibleRange.lowerBound && $0.lowerBound <= visibleRange.upperBound
        }
        let hoveredPause = hoverTime.flatMap { time in pauses.first { $0.contains(time) } }
        let left = scale.x(for: visibleRange.lowerBound)
        let width = max(1, scale.x(for: visibleRange.upperBound) - left)

        Canvas { context, size in
            let midY = size.height / 2
            for pause in pauses {
                let x = scale.x(for: pause.lowerBound) - left
                let rect = CGRect(
                    x: x + 1, y: 4, width: max(6, scale.x(for: pause.upperBound) - left - x - 2), height: size.height - 8
                )
                let shape = Path(roundedRect: rect, cornerRadius: 5, style: .continuous)
                context.fill(shape, with: .color(.primary.opacity(pause == hoveredPause ? 0.14 : 0.05)))
                context.stroke(
                    shape,
                    with: .color(.primary.opacity(0.22)),
                    style: StrokeStyle(lineWidth: 1, dash: [3, 3])
                )
                let label = context.resolve(
                    Text(StudioRangeOverlay.lengthText(pause.upperBound - pause.lowerBound))
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(Palette.secondaryLabel)
                )
                if label.measure(in: size).width + 8 <= rect.width {
                    context.draw(label, at: CGPoint(x: rect.midX, y: midY))
                }
            }

            for span in visible {
                let x = scale.x(for: span.editorStart) - left
                let endX = scale.x(for: span.editorEnd) - left
                context.fill(
                    Path(roundedRect: CGRect(x: x, y: size.height - 4, width: max(2, endX - x - 1), height: 2), cornerRadius: 1),
                    with: .color(.primary.opacity(0.22))
                )
            }

            let phrases = Self.phrases(in: visible)
            var pauseIndex = 0
            for (index, phrase) in phrases.enumerated() {
                let starts = phrase.map { scale.x(for: $0.editorStart) - left }
                let phraseEnd = phrase.last?.editorEnd ?? 0
                // Up to the next phrase, or the marked pause before it.
                var limit = index + 1 < phrases.count
                    ? scale.x(for: phrases[index + 1][0].editorStart) - left
                    : size.width
                // Phrases and pauses both run forward, so the search does too.
                while pauseIndex < pauses.count, pauses[pauseIndex].lowerBound < phraseEnd - 0.05 { pauseIndex += 1 }
                if pauseIndex < pauses.count {
                    limit = min(limit, scale.x(for: pauses[pauseIndex].lowerBound) - left)
                }
                limit -= 5
                // Zoomed out, most phrases have no room for any of their
                // text; laying out thousands to find that out is what costs.
                let room = limit - starts[0]
                if room < 22, CGFloat(phrase.reduce(0) { $0 + $1.text.count }) * 2 > room { continue }

                let labels = phrase.map { context.resolve(Self.label($0.text)) }
                let fits = labels.indices.allSatisfy { i in
                    let end = starts[i] + labels[i].measure(in: CGSize(width: 320, height: size.height)).width
                    return end <= (i + 1 < starts.count ? starts[i + 1] - 2 : limit)
                }
                if fits {
                    for (label, x) in zip(labels, starts) {
                        context.draw(label, at: CGPoint(x: x, y: midY - 1), anchor: .leading)
                    }
                } else if limit - starts[0] >= 22 {
                    let line = context.resolve(Self.label(phrase.map(\.text).joined(separator: " ")))
                    let height = line.measure(in: CGSize(width: CGFloat.infinity, height: size.height)).height
                    context.draw(
                        line,
                        in: CGRect(x: starts[0], y: midY - 1 - height / 2, width: limit - starts[0], height: height)
                    )
                }
            }
        }
        .frame(width: width, height: Self.height)
        .offset(x: left)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let location):
                // Only a pause reacts, so only crossing one redraws.
                let time = scale.time(forX: location.x)
                let pause = pauses.first { $0.contains(time) }
                if pause?.lowerBound != hoveredPause?.lowerBound || (pause == nil) != (hoverTime == nil) {
                    hoverTime = pause == nil ? nil : time
                }
            case .ended:
                hoverTime = nil
            }
        }
        .gesture(gesture(visible: visible, pauses: pauses))
        .help("What was said. Click a phrase or a pause to pick it for a cut, or drag across words.")
        .accessibilityLabel("Transcript")
    }

    private static func label(_ text: String) -> Text {
        Text(text).font(.system(size: 11)).foregroundStyle(Palette.label)
    }

    /// Runs of words said without a stop, split again where a sentence ends.
    private static func phrases(in words: [TranscriptWordSpan]) -> [[TranscriptWordSpan]] {
        var phrases: [[TranscriptWordSpan]] = []
        for word in words {
            if let last = phrases.last?.last,
               word.editorStart - last.editorEnd <= TranscriptEditPlanner.phraseGap,
               !(last.text.last.map { ".?!".contains($0) } ?? false) {
                phrases[phrases.count - 1].append(word)
            } else {
                phrases.append([word])
            }
        }
        return phrases
    }

    private func gesture(visible: [TranscriptWordSpan], pauses: [ClosedRange<TimeInterval>]) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard abs(value.translation.width) >= 4,
                      let from = word(atX: value.startLocation.x, in: visible),
                      let to = word(atX: value.location.x, in: visible),
                      let range = model.editorRange(
                          forWordsAt: min(from.index, to.index)...max(from.index, to.index)
                      ) else { return }
                model.pause()
                if model.rangeSelection != range { model.selectRange(range) }
            }
            .onEnded { value in
                guard abs(value.translation.width) < 4 else { return }
                model.pause()
                let time = scale.time(forX: value.location.x)
                if let pause = pauses.first(where: { $0.contains(time) }) {
                    model.seek(to: pause.lowerBound)
                    model.selectRange(pause)
                    return
                }
                guard let word = word(atX: value.location.x, in: visible) else { return }
                model.seek(to: word.editorStart)
                if let phrase = TranscriptEditPlanner.phrase(containing: word.index, in: model.transcriptWords),
                   let range = model.editorRange(forWordsAt: phrase) {
                    model.selectRange(range)
                }
            }
    }

    /// The word at a point, else the nearest one to it.
    private func word(atX x: CGFloat, in visible: [TranscriptWordSpan]) -> TranscriptWordSpan? {
        let time = scale.time(forX: x)
        return visible.first { $0.editorStart <= time && time <= $0.editorEnd }
            ?? visible.min { abs($0.editorStart - time) < abs($1.editorStart - time) }
    }
}
