import Foundation
import Testing
@testable import Screendrop

/// Cutting by the words that were said.
struct TranscriptTests {
    private typealias Planner = TranscriptEditPlanner

    @Test func fillersAreFoundAndOthersLeft() {
        let words = Fixture.words("Um, so I uh like this erm. Umbrella")
        #expect(Planner.fillerIndices(in: words) == [0, 3, 6])
    }

    @Test func aCutBitesIntoSilenceNeverIntoANeighbour() throws {
        let words = Fixture.words("one two three")
        let middle = try #require(Planner.cutRange(forWordsAt: 1...1, in: words, sourceDuration: 3))
        #expect(abs(middle.lowerBound - 0.9) < 1e-9 && abs(middle.upperBound - 1.4) < 1e-9)
        let apart = [RecordingTranscriptWord(text: "a", start: 0, end: 1), .init(text: "b", start: 3, end: 4), .init(text: "c", start: 6, end: 7)]
        let wide = try #require(Planner.cutRange(forWordsAt: 1...1, in: apart, sourceDuration: 7))
        #expect(abs(wide.lowerBound - 2.88) < 1e-9 && abs(wide.upperBound - 4.12) < 1e-9, "no more than a breath either side")
        let tight = [RecordingTranscriptWord(text: "a", start: 0, end: 1), .init(text: "b", start: 1, end: 2), .init(text: "c", start: 2, end: 3)]
        #expect(Planner.cutRange(forWordsAt: 1...1, in: tight, sourceDuration: 3) == 1...2)
        #expect(Planner.cutRange(forWordsAt: 0...3, in: tight, sourceDuration: 3) == nil)
    }

    @Test func longPausesKeepABreath() {
        let words = [RecordingTranscriptWord(text: "a", start: 2, end: 2.5), .init(text: "b", start: 3, end: 3.5), .init(text: "c", start: 6, end: 6.5)]
        let cuts = Planner.silenceCutRanges(in: words, sourceDuration: 7)
        #expect(cuts.count == 2, "the half second between a and b, and the end, are natural")
        #expect(cuts[0].lowerBound > 0.3 && cuts[0].upperBound < 1.7)
        #expect(cuts[1].lowerBound > 3.8 && cuts[1].upperBound < 5.7)
        #expect(Planner.silenceCutRanges(in: [], sourceDuration: 7).isEmpty)
    }

    @Test func phrasesEndAtPunctuationAndBreaths() {
        var words = Fixture.words("Hello there. This is fine")
        #expect(Planner.phrase(containing: 0, in: words) == 0...1)
        #expect(Planner.phrase(containing: 3, in: words) == 2...4)
        words[4].start += 2
        words[4].end += 2
        #expect(Planner.phrase(containing: 3, in: words) == 2...3)
        #expect(Planner.phrase(containing: 9, in: words) == nil)
    }

    @Test(arguments: [
        ("we we can go", [0...0]),
        ("I know that that works", []),
        ("we will use the we will use the database", [0...3]),
        ("let us use the uh let us use the thing", [0...4]),
        ("one of the best of the lot", []),
    ] as [(String, [ClosedRange<Int>])])
    func retakes(text: String, expected: [ClosedRange<Int>]) {
        #expect(Planner.retakeRanges(in: Fixture.words(text)) == expected)
    }

    @Test func suggestionsComeInOrder() {
        let kinds = Planner.suggestions(in: Fixture.words("um we we go"), sourceDuration: 6).map(\.kind)
        #expect(kinds == [.filler, .retake, .pause])
    }

    @Test func search() {
        let words = Fixture.words("Cloudflare, runs the Cloud flare Workers runtime")
        #expect(TranscriptSearch.matches(of: "cloud", in: words) == [0...0, 3...3])
        #expect(TranscriptSearch.matches(of: "flare work", in: words) == [4...5], "a phrase matches while it is typed")
        #expect(TranscriptSearch.wholeWordMatches(of: "cloud", in: words) == [3...3])
        #expect(TranscriptSearch.wholeWordMatches(of: "Cloud Flare", in: words) == [3...4])
        #expect(TranscriptSearch.matches(of: " , ", in: words).isEmpty)
    }

    @Test func thePrompterFollowsTheSpeaker() {
        let matcher = TeleprompterScriptMatcher(script: "Hello, and welcome — to the show!")
        func read(_ text: String) -> Int { matcher.spokenDisplayWordCount(spoken: TeleprompterScriptText.normalizedWords(text)) }
        #expect(read("") == 0)
        #expect(read("hello and") == 2)
        #expect(read("hello welcome") == 3, "a word that wasn't heard is skipped")
        #expect(read("hello and welcome to the show") == 7, "a dash isn't a word to wait for")
    }
}
