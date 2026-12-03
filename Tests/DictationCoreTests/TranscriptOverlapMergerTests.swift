import XCTest

@testable import DictationCore

final class TranscriptOverlapMergerTests: XCTestCase {
    private func tokens(_ words: [(String, Double)]) -> [TranscriptOverlapMerger.Token] {
        words.map { .init(piece: "▁" + $0.0, start: $0.1, end: $0.1 + 0.1) }
    }

    func testWordStraddlingTheTwelveAndAHalfSecondSeamAppearsOnce() {
        var merger = TranscriptOverlapMerger()
        XCTAssertTrue(merger.append(text: "before the seam", tokens: tokens([
            ("before", 11.7), ("the", 12.3), ("seam", 12.48)
        ]), windowStart: 0))
        XCTAssertTrue(merger.append(text: "seam comes after", tokens: tokens([
            ("seam", 12.5), ("comes", 14.6), ("after", 15)
        ]), windowStart: 12.5))
        XCTAssertEqual(merger.text, "before the seam comes after")
    }

    func testSplicesFullWindowsAndShortFinalWindowAtProductionBoundaries() {
        var merger = TranscriptOverlapMerger()
        XCTAssertTrue(merger.append(text: "one very very", tokens: tokens([("one", 1), ("very", 13.1), ("very", 13.5)]), windowStart: 0))
        XCTAssertTrue(merger.append(text: "very cold morning", tokens: tokens([("very", 13.52), ("cold", 18), ("morning", 26.8)]), windowStart: 12.5))
        XCTAssertTrue(merger.append(text: "morning indeed.", tokens: tokens([("morning", 26.82), ("indeed.", 27.1)]), windowStart: 25))
        XCTAssertEqual(merger.text, "one very very cold morning indeed.")
    }

    func testPauseBetweenTimedPassagesKeepsLastWordOfPreviousWindow() {
        var merger = TranscriptOverlapMerger()
        XCTAssertTrue(merger.append(text: "before lunch", tokens: tokens([("before", 12.8), ("lunch", 14.1)]), windowStart: 0))
        XCTAssertTrue(merger.append(text: "after lunch", tokens: tokens([("after", 15.3), ("lunch", 15.7)]), windowStart: 12.5))
        XCTAssertEqual(merger.text, "before lunch after lunch")
    }

    func testUnmatchedWordsSplitByTimeInTwoSecondOverlap() {
        var merger = TranscriptOverlapMerger()
        XCTAssertTrue(merger.append(text: "we leave Monday", tokens: tokens([("we", 1), ("leave", 13), ("Monday", 14.3)]), windowStart: 0))
        XCTAssertTrue(merger.append(text: "depart Tuesday morning", tokens: tokens([("depart", 12.8), ("Tuesday", 14), ("morning", 19)]), windowStart: 12.5))
        XCTAssertEqual(merger.text, "we leave Tuesday morning")
    }

    func testDisagreementAtEndOfOverlapPreservesWordsBeforeFollowingSpeech() {
        var merger = TranscriptOverlapMerger()
        XCTAssertTrue(merger.append(text: "the red bus", tokens: tokens([("the", 2), ("red", 13.95), ("bus", 14.15)]), windowStart: 0))
        XCTAssertTrue(merger.append(text: "coach stopped", tokens: tokens([("coach", 14.22), ("stopped", 15.1)]), windowStart: 12.5))
        XCTAssertEqual(merger.text, "the red bus stopped")
    }

    func testKeepsRepeatedWordsAcrossAnchor() {
        var merger = TranscriptOverlapMerger()
        XCTAssertTrue(merger.append(text: "it is very very good", tokens: tokens([("it", 0), ("is", 1), ("very", 2), ("very", 2.4), ("good", 3)]), windowStart: 0))
        XCTAssertTrue(merger.append(text: "very very good indeed", tokens: tokens([("very", 2.05), ("very", 2.45), ("good", 3.05), ("indeed", 4)]), windowStart: 1.8))
        XCTAssertEqual(merger.text, "it is very very good indeed")
    }

    func testAlignsTheLaterOccurrenceWhenTheNextWindowOmitsTheFirst() {
        var merger = TranscriptOverlapMerger()
        XCTAssertTrue(merger.append(text: "this is very very nice", tokens: tokens([("this", 0), ("is", 0.5), ("very", 1), ("very", 1.4), ("nice", 2)]), windowStart: 0))
        XCTAssertTrue(merger.append(text: "very wonderful", tokens: tokens([("very", 1.4), ("wonderful", 2.1)]), windowStart: 0.8))
        XCTAssertEqual(merger.text, "this is very very wonderful")
    }

    func testReplacesDisagreementAroundAnchorAndPreservesPunctuation() {
        var merger = TranscriptOverlapMerger()
        XCTAssertTrue(merger.append(text: "one wrong word here", tokens: tokens([("one", 0), ("wrong", 1), ("word", 2), ("here", 3)]), windowStart: 0))
        XCTAssertTrue(merger.append(text: "right word here now.", tokens: tokens([("right", 1), ("word", 2.1), ("here", 3.1), ("now.", 4)]), windowStart: 0.5))
        XCTAssertEqual(merger.text, "one wrong word here now.")
    }

    func testRejectsMissingEmptyAndNonmonotonicTimingsWithoutChangingText() {
        var merger = TranscriptOverlapMerger()
        XCTAssertTrue(merger.append(text: "one two", tokens: tokens([("one", 0), ("two", 13.6)]), windowStart: 0))
        XCTAssertFalse(merger.append(text: "two three", tokens: nil, windowStart: 12.5))
        XCTAssertFalse(merger.append(text: "two three", tokens: [], windowStart: 12.5))
        XCTAssertFalse(merger.append(text: "two three", tokens: tokens([("two", 13.6)]), windowStart: 12.5))
        XCTAssertFalse(merger.append(text: "two three", tokens: tokens([("two", 14.2), ("three", 13.6)]), windowStart: 12.5))
        XCTAssertEqual(merger.text, "one two")
        XCTAssertTrue(merger.append(text: "", tokens: [], windowStart: 12.5))
        XCTAssertEqual(merger.text, "one two")
    }

    func testUnknownMarkerCreatesWordBoundaryInPieces() {
        var merger = TranscriptOverlapMerger()
        let pieces: [TranscriptOverlapMerger.Token] = [.init(piece: "▁light<unk>this", start: 1, end: 1.2)]
        XCTAssertTrue(merger.append(text: "light this", tokens: pieces, windowStart: 0))
        XCTAssertEqual(merger.text, "light this")
    }
}
