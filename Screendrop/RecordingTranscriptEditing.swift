//
//  RecordingTranscriptEditing.swift
//  Screendrop
//
//  Planning for transcript-driven video edits: turns word selections,
//  filler words, and narration silences into source-time cut ranges for
//  RecordingClipTimeline.removingSourceRanges. Pure functions over the
//  word list so the studio model stays the single place that mutates the
//  timeline.
//

import Foundation

nonisolated enum TranscriptEditPlanner {
    /// Hesitation sounds safe to cut without changing meaning. Deliberately
    /// conservative: discourse words like "like" or "so" stay.
    private static let fillerSpellings: Set<String> = [
        "um", "umm", "ummm", "uh", "uhh", "uhhh", "uhm", "uhmm",
        "er", "erm", "hmm", "hm", "hmmm", "mhm", "mmm",
    ]

    /// A word cut bites up to this far into the silence around it, so the
    /// splice lands in the pause instead of clipping a neighboring word.
    private static let maximumWordPadding: TimeInterval = 0.12

    /// Narration pauses longer than this are considered dead air.
    static let silenceThreshold: TimeInterval = 1.1
    /// Breathing room kept on each side of a silence cut.
    private static let silencePadding: TimeInterval = 0.35
    /// Silence cuts shorter than this aren't worth a splice.
    private static let minimumSilenceCut: TimeInterval = 0.3

    static func isFiller(_ word: RecordingTranscriptWord) -> Bool {
        let normalized = word.displayText
            .lowercased()
            .filter(\.isLetter)
        return fillerSpellings.contains(normalized)
    }

    static func fillerIndices(in words: [RecordingTranscriptWord]) -> [Int] {
        words.indices.filter { isFiller(words[$0]) }
    }

    /// Source range that removes the words at `range`, biting into the
    /// surrounding silence but never into a neighboring word.
    static func cutRange(
        forWordsAt range: ClosedRange<Int>,
        in words: [RecordingTranscriptWord],
        sourceDuration: TimeInterval
    ) -> ClosedRange<TimeInterval>? {
        guard range.lowerBound >= 0, range.upperBound < words.count else { return nil }
        let first = words[range.lowerBound]
        let last = words[range.upperBound]

        let previousEnd = range.lowerBound > 0 ? words[range.lowerBound - 1].end : 0
        let nextStart = range.upperBound < words.count - 1
            ? words[range.upperBound + 1].start
            : sourceDuration

        let gapBefore = max(0, first.start - previousEnd)
        let gapAfter = max(0, nextStart - last.end)
        let start = max(0, first.start - min(maximumWordPadding, gapBefore / 2))
        let end = min(sourceDuration, last.end + min(maximumWordPadding, gapAfter / 2))
        guard end > start else { return nil }
        return start...end
    }

    /// Words further apart than this belong to different phrases.
    static let phraseGap: TimeInterval = 0.45

    /// The phrase a word belongs to: its neighbours up to the nearest
    /// breath or punctuation on either side.
    static func phrase(containing index: Int, in words: [RecordingTranscriptWord]) -> ClosedRange<Int>? {
        guard words.indices.contains(index) else { return nil }
        func breaks(after i: Int) -> Bool {
            if words[i + 1].start - words[i].end > phraseGap { return true }
            guard let last = words[i].displayText.last else { return false }
            return ".,?!;:".contains(last)
        }
        var lower = index
        while lower > 0, !breaks(after: lower - 1) { lower -= 1 }
        var upper = index
        while upper < words.count - 1, !breaks(after: upper) { upper += 1 }
        return lower...upper
    }

    /// One cut range per filler word; overlaps collapse when merged.
    static func fillerCutRanges(
        in words: [RecordingTranscriptWord],
        sourceDuration: TimeInterval
    ) -> [ClosedRange<TimeInterval>] {
        fillerIndices(in: words).compactMap {
            cutRange(forWordsAt: $0...$0, in: words, sourceDuration: sourceDuration)
        }
    }

    /// Cuts for every narration pause longer than the threshold, including
    /// dead air before the first word and after the last. Each cut keeps a
    /// natural beat of silence on both sides of the splice.
    static func silenceCutRanges(
        in words: [RecordingTranscriptWord],
        sourceDuration: TimeInterval
    ) -> [ClosedRange<TimeInterval>] {
        guard !words.isEmpty, sourceDuration > 0 else { return [] }

        var gaps: [(start: TimeInterval, end: TimeInterval)] = []
        var spokenEnd: TimeInterval = 0
        for word in words.sorted(by: { $0.start < $1.start }) {
            if word.start > spokenEnd {
                gaps.append((spokenEnd, word.start))
            }
            spokenEnd = max(spokenEnd, word.end)
        }
        if sourceDuration > spokenEnd {
            gaps.append((spokenEnd, sourceDuration))
        }

        return gaps.compactMap { gap in
            guard gap.end - gap.start > silenceThreshold else { return nil }
            let start = gap.start + silencePadding
            let end = gap.end - silencePadding
            guard end - start >= minimumSilenceCut else { return nil }
            return start...end
        }
    }
}

// MARK: - Suggestions

/// A cut the transcript suggests, reviewed in the Script pane before it
/// lands: a filler word, a long pause, or the first try of a sentence that
/// was started over.
nonisolated struct TranscriptSuggestion: Identifiable, Hashable, Sendable {
    enum Kind: String, Hashable, Sendable {
        case filler
        case pause
        case retake

        var title: String {
            switch self {
            case .filler: "Filler"
            case .pause: "Pause"
            case .retake: "Retake"
            }
        }
    }

    var kind: Kind
    /// The words the cut removes; nil for a pause.
    var words: ClosedRange<Int>?
    /// For a pause, the word it follows; -1 when it comes before the first.
    var afterWord: Int?
    /// What the cut removes, on the source clock.
    var cut: ClosedRange<TimeInterval>

    /// Keyed by kind and time, never by word index, so a skipped
    /// suggestion stays skipped when an edit elsewhere renumbers the words.
    var id: String {
        "\(kind.rawValue):\(Int((cut.lowerBound * 1000).rounded())):\(Int((cut.upperBound * 1000).rounded()))"
    }
}

nonisolated extension TranscriptEditPlanner {
    /// Every suggestion in transcript order, whether or not its footage is
    /// still in the edit; the model filters out what's already gone.
    static func suggestions(
        in words: [RecordingTranscriptWord],
        sourceDuration: TimeInterval
    ) -> [TranscriptSuggestion] {
        guard !words.isEmpty, sourceDuration > 0 else { return [] }
        var result: [TranscriptSuggestion] = []

        for index in fillerIndices(in: words) {
            guard let cut = cutRange(forWordsAt: index...index, in: words, sourceDuration: sourceDuration) else { continue }
            result.append(TranscriptSuggestion(kind: .filler, words: index...index, cut: cut))
        }

        for range in retakeRanges(in: words) {
            guard let cut = cutRange(forWordsAt: range, in: words, sourceDuration: sourceDuration) else { continue }
            result.append(TranscriptSuggestion(kind: .retake, words: range, cut: cut))
        }

        for cut in silenceCutRanges(in: words, sourceDuration: sourceDuration) {
            // The last word to start before the pause does.
            let after = (words.lastIndex { $0.start < cut.lowerBound }) ?? -1
            result.append(TranscriptSuggestion(kind: .pause, afterWord: after, cut: cut))
        }

        return result.sorted { $0.cut.lowerBound < $1.cut.lowerBound }
    }

    /// Longest run of words a restart is looked for in.
    private static let longestRetake = 8
    /// Words allowed between an abandoned try and its restart.
    private static let retakeGapWords = 5
    /// A restart further than this from the first try is a new thought.
    private static let retakeWindow: TimeInterval = 12
    /// Words that are fine said twice in a row ("I know that that works").
    private static let allowedDoubles: Set<String> = ["that", "had", "is", "do", "very", "really", "no", "bye"]

    /// Sentences started over: the same run of words said again shortly
    /// after, with the first try (and anything between) suggested for the
    /// cut. Kept conservative so it reads as help, not noise:
    ///   - a run said again right away counts from one word ("we we can"),
    ///     except words that are often doubled on purpose;
    ///   - with words between the tries ("we'll use the – we will use the
    ///     D1 database"), it takes three words or more, since short
    ///     phrases like "of the" recur naturally.
    static func retakeRanges(in words: [RecordingTranscriptWord]) -> [ClosedRange<Int>] {
        let keys = words.map { searchKey($0.displayText) }
        var ranges: [ClosedRange<Int>] = []
        var index = 0
        while index < keys.count {
            var found: ClosedRange<Int>?
            search: for length in stride(from: longestRetake, through: 1, by: -1) {
                guard index + length <= keys.count else { continue }
                let run = keys[index..<(index + length)]
                guard !run.contains(where: \.isEmpty) else { continue }
                if length == 1, allowedDoubles.contains(run.first ?? "") { continue }

                let maximumGap = length >= 3 ? retakeGapWords : 0
                let firstRestart = index + length
                let lastRestart = min(index + length + maximumGap, keys.count - length)
                guard firstRestart <= lastRestart else { continue }
                for restart in firstRestart...lastRestart {
                    guard words[restart].start - words[index].start <= retakeWindow else { break }
                    if keys[restart..<(restart + length)].elementsEqual(run) {
                        found = index...(restart - 1)
                        break search
                    }
                }
            }
            if let found {
                ranges.append(found)
                index = found.upperBound + 1
            } else {
                index += 1
            }
        }
        return ranges
    }
}

// MARK: - Search

nonisolated enum TranscriptSearch {
    /// A word as search sees it: lowercased, without the punctuation around
    /// it, so "Cloudflare," finds "cloudflare".
    static func key(_ text: String) -> String {
        TranscriptEditPlanner.searchKey(text)
    }

    /// Runs of words that match the query, in order. A one-word query
    /// matches inside a word; a longer one matches whole words, except that
    /// its first word may be a word's end and its last a word's start, so a
    /// phrase matches while it is still being typed.
    static func matches(of query: String, in words: [RecordingTranscriptWord]) -> [ClosedRange<Int>] {
        let tokens = query.split(whereSeparator: \.isWhitespace).map { key(String($0)) }.filter { !$0.isEmpty }
        guard !tokens.isEmpty, !words.isEmpty else { return [] }
        let keys = words.map { key($0.displayText) }
        var result: [ClosedRange<Int>] = []
        var index = 0
        while index + tokens.count <= keys.count {
            if matches(tokens, at: index, in: keys) {
                result.append(index...(index + tokens.count - 1))
                index += tokens.count
            } else {
                index += 1
            }
        }
        return result
    }

    /// Runs that match the query word for word, which is what Replace All
    /// changes, so it never rewrites part of a longer word.
    static func wholeWordMatches(of query: String, in words: [RecordingTranscriptWord]) -> [ClosedRange<Int>] {
        let tokens = query.split(whereSeparator: \.isWhitespace).map { key(String($0)) }.filter { !$0.isEmpty }
        guard !tokens.isEmpty, tokens.count <= words.count else { return [] }
        let keys = words.map { key($0.displayText) }
        var result: [ClosedRange<Int>] = []
        var index = 0
        while index + tokens.count <= keys.count {
            if keys[index..<(index + tokens.count)].elementsEqual(tokens) {
                result.append(index...(index + tokens.count - 1))
                index += tokens.count
            } else {
                index += 1
            }
        }
        return result
    }

    private static func matches(_ tokens: [String], at index: Int, in keys: [String]) -> Bool {
        if tokens.count == 1 { return keys[index].contains(tokens[0]) }
        for (offset, token) in tokens.enumerated() {
            let word = keys[index + offset]
            if offset == 0 {
                guard word.hasSuffix(token) else { return false }
            } else if offset == tokens.count - 1 {
                guard word.hasPrefix(token) else { return false }
            } else {
                guard word == token else { return false }
            }
        }
        return true
    }
}

nonisolated extension TranscriptEditPlanner {
    /// Lowercased, with leading and trailing punctuation dropped; apostrophes
    /// inside a word stay ("we're").
    static func searchKey(_ text: String) -> String {
        text.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.symbols).union(.whitespacesAndNewlines))
    }
}

/// A word still in the edit, placed on the edited clock: what the
/// timeline's word lane draws.
nonisolated struct TranscriptWordSpan: Sendable, Equatable {
    var index: Int
    var editorStart: TimeInterval
    var editorEnd: TimeInterval
    var text: String
}
