import DictationCore
import FluidAudio
import XCTest

@testable import DictationEngine

final class VocabularyBoosterTimingTests: XCTestCase {
    private func tokens(_ pieces: [(String, Double)]) -> [TokenTiming] {
        pieces.enumerated().map { index, piece in
            TokenTiming(token: piece.0, tokenId: index, startTime: piece.1, endTime: piece.1 + 0.3, confidence: 0.9)
        }
    }

    private func mergerTokens(_ timings: [TokenTiming]) -> [TranscriptOverlapMerger.Token] {
        timings.map { .init(piece: $0.token, start: $0.startTime, end: $0.endTime) }
    }

    private func span(_ words: Range<Int>, replacementWordCount: Int = 1) -> VocabularyBooster.ReplacedSpan {
        .init(words: words, replacementWordCount: replacementWordCount)
    }

    func testReplacedSpanKeepsTheRecognizersTimesAndOtherTokensAreUnchanged() throws {
        let original = tokens([(" Use", 0.2), (" su", 1.0), ("per", 1.2), (" base", 1.5), (",", 1.8), (" to", 6.0), ("day.", 6.2)])
        let timings = try XCTUnwrap(VocabularyBooster.rescoredTimings(
            originalTimings: original, rescoredText: "Use Supabase, today.", replacedSpans: [span(1..<3)]))
        XCTAssertEqual(timings.map(\.token), [" Use", " Supabase,", " to", "day."])
        XCTAssertEqual(timings.map(\.startTime), [0.2, 1.0, 6.0, 6.2])
        XCTAssertEqual(timings.map(\.endTime), [original[0].endTime, original[4].endTime, original[5].endTime, original[6].endTime])
    }

    func testLaterSpansAllowForEarlierChangesInWordCount() throws {
        let original = tokens([(" super", 0.5), (" base", 1.0), (" and", 2.0), (" Zorblax", 3.0), (" now", 4.0)])
        let timings = try XCTUnwrap(VocabularyBooster.rescoredTimings(
            originalTimings: original, rescoredText: "Supabase and Zor Blax now",
            replacedSpans: [span(3..<4, replacementWordCount: 2), span(0..<2)]))
        XCTAssertEqual(timings.map(\.token), [" Supabase", " and", " Zor Blax", " now"])
        XCTAssertEqual(timings.map(\.startTime), [0.5, 2.0, 3.0, 4.0])
    }

    func testReplacedPhraseCrossesALoneWordBoundaryToken() throws {
        // The model can write the boundary ahead of a number as a token of its own.
        let original = tokens([(" Zorblax", 0.5), (" System", 1.0), (" ", 1.4), ("3", 1.5), (".", 1.6), ("0,", 1.7), (" now", 2.5)])
        let timings = try XCTUnwrap(VocabularyBooster.rescoredTimings(
            originalTimings: original, rescoredText: "Zorblox System 3.0, now",
            replacedSpans: [span(0..<3, replacementWordCount: 3)]))
        XCTAssertEqual(timings.map(\.token), [" Zorblox System 3.0,", " now"])
        XCTAssertEqual(timings.map(\.startTime), [0.5, 2.5])
        XCTAssertEqual(timings[0].endTime, original[5].endTime)
    }

    func testSpansThatDoNotAccountForTheTextAreRejected() {
        let original = tokens([(" super", 0.5), (" base", 1.0), (" today", 2.0)])
        XCTAssertNil(VocabularyBooster.rescoredTimings(
            originalTimings: original, rescoredText: "Supabase today", replacedSpans: [span(0..<1)]))
        XCTAssertNil(VocabularyBooster.rescoredTimings(
            originalTimings: original, rescoredText: "Supabase today", replacedSpans: [span(0..<9)]))
        XCTAssertNil(VocabularyBooster.rescoredTimings(
            originalTimings: original, rescoredText: "Supabase today", replacedSpans: []))
    }

    /// Spreading the rescored words evenly across the window moved the overlap words more than a second late, and the
    /// merged transcript read "billing data data over".
    func testReplacementAfterAPauseDoesNotRepeatTheOverlapWords() throws {
        var merger = TranscriptOverlapMerger()
        let first = tokens([(" We", 11.0), (" moved", 11.5), (" the", 12.1), (" billing", 12.6), (" data", 13.1), (" over", 13.7), (" in", 14.1)])
        XCTAssertTrue(merger.append(text: "We moved the billing data over in", tokens: mergerTokens(first), windowStart: 0))
        // The next window starts at 12.5 s with a cut-off word, and "super base" comes after a pause.
        let second = tokens([(" ling", 12.6), (" data", 13.1), (" over", 13.7), (" into", 14.1), (" super", 20.0), (" base", 20.5), (" today.", 21.0)])
        let text = "ling data over into Supabase today."
        let timings = try XCTUnwrap(VocabularyBooster.rescoredTimings(
            originalTimings: second, rescoredText: text, replacedSpans: [span(4..<6)]))
        XCTAssertTrue(merger.append(text: text, tokens: mergerTokens(timings), windowStart: 12.5))
        XCTAssertEqual(merger.text, "We moved the billing data over into Supabase today.")
    }
}
