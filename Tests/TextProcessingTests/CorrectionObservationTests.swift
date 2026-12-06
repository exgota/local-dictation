import XCTest

@testable import TextProcessing

final class CorrectionObservationTests: XCTestCase {
    private let dictated = "please open codec today"
    private let corrected = "please open codex today"

    private func observation(_ text: String? = nil, limits: CorrectionObservation.Limits = .init()) -> CorrectionObservation {
        CorrectionObservation(insertedText: text ?? dictated, startedAt: 0, limits: limits)!
    }

    private func reading(_ value: String?, caret: Int? = nil, focused: Bool = true) -> FieldReading {
        FieldReading(isFocused: focused, value: value, insertionPoint: caret)
    }

    /// An observation that has located the passage after "Hi. " at 0.25 s.
    private func following(prefix: String = "Hi. ", suffix: String = "") -> CorrectionObservation {
        var observation = observation()
        XCTAssertNil(observation.record(reading(prefix + dictated + suffix), at: 0.25))
        XCTAssertTrue(observation.isFollowingPassage)
        return observation
    }

    private var edit: ObservedEdit { ObservedEdit(before: "Hi. " + dictated, after: "Hi. " + corrected, beginsField: true) }

    // MARK: Endings

    func testCorrectionIsReportedWhenTheWindowCloses() {
        var observation = following()
        observation.keyPressed(isCommit: false, at: 5)
        XCTAssertNil(observation.record(reading("Hi. " + corrected), at: 5.25))
        XCTAssertNil(observation.record(reading("Hi. " + corrected), at: 30))
        let conclusion = observation.record(reading("Hi. " + corrected), at: 60)
        XCTAssertEqual(conclusion, .init(ending: .windowExpired, edit: edit, keptPassage: corrected))
        XCTAssertEqual(observation.conclusion, conclusion)
        XCTAssertFalse(observation.isFollowingPassage)
        // A concluded observation ignores everything after.
        observation.keyPressed(isCommit: true, at: 61)
        XCTAssertEqual(observation.record(reading(""), at: 62), conclusion)
        XCTAssertEqual(observation.concludeForDictation(reading: nil, at: 63), conclusion)
    }

    func testUnchangedPassageReportsNoEdit() {
        var observation = following()
        XCTAssertNil(observation.record(reading("Hi. " + dictated), at: 59.75))
        XCTAssertEqual(observation.record(reading("Hi. " + dictated), at: 60), .init(ending: .windowExpired, edit: nil, keptPassage: dictated))
    }

    func testNewDictationReportsTheCorrectionWithoutWaiting() {
        var observation = following()
        observation.keyPressed(isCommit: false, at: 3)
        XCTAssertNil(observation.record(reading("Hi. " + corrected), at: 3.25))
        XCTAssertEqual(observation.concludeForDictation(reading: reading("Hi. " + corrected), at: 3.5),
                       .init(ending: .dictationStarted, edit: edit, keptPassage: corrected))
    }

    func testNewDictationWithoutAFreshReadingUsesTheLastOne() {
        var observation = following()
        observation.keyPressed(isCommit: false, at: 3)
        XCTAssertNil(observation.record(reading("Hi. " + corrected), at: 3.25))
        XCTAssertEqual(observation.concludeForDictation(reading: nil, at: 3.5), .init(ending: .dictationStarted, edit: edit, keptPassage: corrected))
    }

    func testNewDictationRightAfterAKeyPressReportsNothing() {
        // The reading may not show the last key yet, so the text could be half a word.
        var observation = following()
        observation.keyPressed(isCommit: false, at: 3)
        XCTAssertNil(observation.record(reading("Hi. please open cod today"), at: 3.25))
        observation.keyPressed(isCommit: false, at: 3.45)
        XCTAssertEqual(observation.concludeForDictation(reading: reading("Hi. please open cod today"), at: 3.5),
                       .init(ending: .dictationStarted, edit: nil))
    }

    func testNewDictationBeforeThePassageAppearsReportsNothing() {
        var observation = observation()
        XCTAssertEqual(observation.concludeForDictation(reading: reading("Hi. " + corrected), at: 0.1),
                       .init(ending: .passageNotFound, edit: nil))
    }

    func testNewDictationWithAnUnreadableFieldNeedsASettledCorrection() {
        var unsettled = following()
        unsettled.keyPressed(isCommit: false, at: 3)
        XCTAssertNil(unsettled.record(reading("Hi. " + corrected), at: 3.25))
        XCTAssertEqual(unsettled.concludeForDictation(reading: reading(nil), at: 3.5), .init(ending: .fieldLost, edit: nil))

        var settled = following()
        settled.keyPressed(isCommit: false, at: 3)
        XCTAssertNil(settled.record(reading("Hi. " + corrected), at: 3.25))
        XCTAssertNil(settled.record(reading("Hi. " + corrected), at: 4.5))
        XCTAssertEqual(settled.concludeForDictation(reading: reading(nil), at: 5), .init(ending: .fieldLost, edit: edit, keptPassage: corrected))
    }

    func testReturnThatClearsTheFieldReportsTheCorrection() {
        var observation = following()
        observation.keyPressed(isCommit: false, at: 3)
        XCTAssertNil(observation.record(reading("Hi. " + corrected), at: 3.25))
        observation.keyPressed(isCommit: true, at: 3.5)
        XCTAssertNil(observation.record(reading(""), at: 3.75))
        XCTAssertEqual(observation.record(reading(""), at: 4.75), .init(ending: .committed, edit: edit, keptPassage: corrected))
    }

    func testReturnThatReplacesTheFieldWithAPlaceholderReportsTheCorrection() {
        var observation = following()
        observation.keyPressed(isCommit: false, at: 3)
        XCTAssertNil(observation.record(reading("Hi. " + corrected), at: 3.25))
        observation.keyPressed(isCommit: true, at: 3.5)
        XCTAssertNil(observation.record(reading("Message #general"), at: 3.75))
        XCTAssertEqual(observation.record(reading("Message #general"), at: 5), .init(ending: .committed, edit: edit, keptPassage: corrected))
    }

    func testPassageSentUnchangedIsKept() {
        var observation = following()
        observation.keyPressed(isCommit: true, at: 3)
        XCTAssertNil(observation.record(reading(""), at: 3.25))
        XCTAssertEqual(observation.record(reading(""), at: 4.5), .init(ending: .committed, edit: nil, keptPassage: dictated))
    }

    func testUnchangedPassageIsNotKeptWhenTheUserMayComeBackToIt() {
        // Another dictation, a field that vanished without a Return, and focus elsewhere are not decisions to keep it.
        var dictatedAgain = following()
        XCTAssertEqual(dictatedAgain.concludeForDictation(reading: reading("Hi. " + dictated), at: 5), .init(ending: .dictationStarted, edit: nil))
        var lost = following()
        XCTAssertNil(lost.record(reading(""), at: 3))
        XCTAssertEqual(lost.record(reading(""), at: 4.25), .init(ending: .fieldLost, edit: nil))
        var left = following()
        XCTAssertNil(left.record(reading("Hi. " + dictated, focused: false), at: 3))
        XCTAssertEqual(left.record(reading("Hi. " + dictated, focused: false), at: 8.25), .init(ending: .focusMoved, edit: nil))
    }

    func testFastTypingThenReturnIsNotLearned() {
        // The last reading shows "cod". The keys after it never showed before the message was sent.
        var observation = following()
        observation.keyPressed(isCommit: false, at: 2)
        XCTAssertNil(observation.record(reading("Hi. please open cod today"), at: 2.25))
        observation.keyPressed(isCommit: false, at: 2.5)
        observation.keyPressed(isCommit: false, at: 2.6)
        observation.keyPressed(isCommit: true, at: 2.65)
        XCTAssertNil(observation.record(reading(""), at: 2.85))
        XCTAssertEqual(observation.record(reading(""), at: 4), .init(ending: .committed, edit: nil))
    }

    func testTypingAfterReturnMeansTheReturnDidNotSend() {
        var observation = following()
        observation.keyPressed(isCommit: true, at: 3)
        observation.keyPressed(isCommit: false, at: 3.5)
        XCTAssertNil(observation.record(reading("Hi. " + corrected), at: 3.75))
        XCTAssertNil(observation.record(reading(""), at: 4))
        XCTAssertEqual(observation.record(reading(""), at: 5.25), .init(ending: .fieldLost, edit: nil))
    }

    func testReturnLongBeforeTheFieldEmptiesIsNotASend() {
        var observation = following()
        observation.keyPressed(isCommit: false, at: 3)
        XCTAssertNil(observation.record(reading("Hi. " + corrected), at: 3.25))
        observation.keyPressed(isCommit: true, at: 3.5)
        // Return added a line. The trailing newline is not part of the passage.
        XCTAssertNil(observation.record(reading("Hi. " + corrected + "\n"), at: 3.75))
        XCTAssertNil(observation.record(reading(""), at: 6.5))
        XCTAssertEqual(observation.record(reading(""), at: 7.75), .init(ending: .fieldLost, edit: nil))
    }

    func testFieldClearedWithoutReturnNeedsASettledCorrection() {
        var unsettled = following()
        unsettled.keyPressed(isCommit: false, at: 3)
        XCTAssertNil(unsettled.record(reading("Hi. " + corrected), at: 3.25))
        XCTAssertNil(unsettled.record(reading("Hi. " + corrected), at: 3.5))
        XCTAssertNil(unsettled.record(reading(""), at: 3.75))
        XCTAssertEqual(unsettled.record(reading(""), at: 5), .init(ending: .fieldLost, edit: nil))

        var settled = following()
        settled.keyPressed(isCommit: false, at: 3)
        XCTAssertNil(settled.record(reading("Hi. " + corrected), at: 3.25))
        XCTAssertNil(settled.record(reading("Hi. " + corrected), at: 4.5))
        XCTAssertNil(settled.record(reading(nil), at: 6))
        XCTAssertEqual(settled.record(reading(nil), at: 7.25), .init(ending: .fieldLost, edit: edit, keptPassage: corrected))
    }

    func testFocusMovedElsewhere() {
        var observation = following()
        observation.keyPressed(isCommit: false, at: 3)
        XCTAssertNil(observation.record(reading("Hi. " + corrected), at: 3.25))
        XCTAssertNil(observation.record(reading("Hi. " + corrected, focused: false), at: 10))
        XCTAssertNil(observation.record(reading("Hi. " + corrected, focused: false), at: 14.75))
        XCTAssertEqual(observation.record(reading("Hi. " + corrected, focused: false), at: 15), .init(ending: .focusMoved, edit: edit, keptPassage: corrected))
    }

    func testFocusThatComesBackKeepsTheObservation() {
        var observation = following()
        XCTAssertNil(observation.record(reading("Hi. " + dictated, focused: false), at: 10))
        XCTAssertNil(observation.record(reading("Hi. " + dictated), at: 12))
        XCTAssertNil(observation.record(reading("Hi. " + dictated, focused: false), at: 14))
        XCTAssertNil(observation.record(reading("Hi. " + dictated, focused: false), at: 18.75))
        XCTAssertNotNil(observation.record(reading("Hi. " + dictated, focused: false), at: 19))
    }

    func testWindowIsExtendedWhileTheUserIsTyping() {
        var observation = following()
        observation.keyPressed(isCommit: false, at: 59.5)
        XCTAssertNil(observation.record(reading("Hi. please open cod today"), at: 59.75))
        XCTAssertNil(observation.record(reading("Hi. please open cod today"), at: 60.25))
        observation.keyPressed(isCommit: false, at: 60.5)
        XCTAssertNil(observation.record(reading("Hi. " + corrected), at: 60.75))
        XCTAssertEqual(observation.record(reading("Hi. " + corrected), at: 62), .init(ending: .windowExpired, edit: edit, keptPassage: corrected))
    }

    func testWindowExtensionEndsWhileTheUserKeepsTyping() {
        var observation = following()
        var time = 59.0, text = "Hi. please open "
        var conclusion: CorrectionObservation.Conclusion?
        while conclusion == nil, time < 80 {
            observation.keyPressed(isCommit: false, at: time)
            text += "x"
            conclusion = observation.record(reading(text + " today"), at: time + 0.25)
            time += 0.5
        }
        XCTAssertEqual(conclusion, .init(ending: .windowExpired, edit: nil))
        XCTAssertEqual(time, 70.25, accuracy: 0.5)
    }

    // MARK: Finding the passage

    func testPasteMayLandAMomentAfterItIsConfirmed() {
        var observation = observation()
        XCTAssertNil(observation.record(reading("Hi. "), at: 0.1))
        XCTAssertFalse(observation.isFollowingPassage)
        XCTAssertNil(observation.record(reading("Hi. " + dictated), at: 0.6))
        XCTAssertTrue(observation.isFollowingPassage)
    }

    func testFieldThatNeverShowsThePassageIsGivenUp() {
        var observation = observation()
        observation.keyPressed(isCommit: false, at: 0.5)
        XCTAssertNil(observation.record(reading(nil), at: 0.5))
        XCTAssertNil(observation.record(reading("something else entirely"), at: 1.5))
        XCTAssertEqual(observation.record(reading("something else entirely"), at: 2), .init(ending: .passageNotFound, edit: nil))
    }

    func testInsertionPointIsOnlyAHint() {
        for caret in [nil, 0, 5, 9_999, -3] as [Int?] {
            var observation = observation()
            XCTAssertNil(observation.record(reading("Hi. " + dictated, caret: caret), at: 0.25))
            XCTAssertTrue(observation.isFollowingPassage, "caret \(String(describing: caret))")
        }
    }

    func testRepeatedPassageIsFollowedOnlyWhenTheInsertionPointSinglesOneOut() {
        let field = "open codec today. open codec today"
        // The insertion point of a web view may sit one or two units past the text.
        for caret in [34, 35, 36] {
            var observation = observation("open codec today")
            XCTAssertNil(observation.record(reading(field, caret: caret), at: 0.25))
            XCTAssertTrue(observation.isFollowingPassage, "caret \(caret)")
            observation.keyPressed(isCommit: false, at: 3)
            XCTAssertNil(observation.record(reading("open codec today. open codex today"), at: 3.25))
            XCTAssertEqual(observation.concludeForDictation(reading: nil, at: 4).edit,
                           ObservedEdit(before: field, after: "open codec today. open codex today", beginsField: true))
        }
        for caret in [nil, 0, 10, 37, 99] as [Int?] {
            var observation = observation("open codec today")
            XCTAssertNil(observation.record(reading(field, caret: caret), at: 0.25))
            XCTAssertFalse(observation.isFollowingPassage, "caret \(String(describing: caret))")
            XCTAssertEqual(observation.record(reading(field, caret: caret), at: 2), .init(ending: .passageNotFound, edit: nil))
        }
    }

    func testFirstOfTwoEqualPassagesIsFollowedWhenTheInsertionPointEndsIt() {
        var observation = observation("open codec today")
        XCTAssertNil(observation.record(reading("open codec today. open codec today", caret: 16), at: 0.25))
        observation.keyPressed(isCommit: false, at: 3)
        // An edit of the second occurrence is outside the passage that is followed.
        XCTAssertNil(observation.record(reading("open codec today. open codex today"), at: 3.25))
        XCTAssertEqual(observation.record(reading("open codec today. open codex today"), at: 4.5), .init(ending: .fieldLost, edit: nil))
    }

    func testPassageInsideAWordIsNotFollowed() {
        var inside = observation("art")
        XCTAssertNil(inside.record(reading("start the cart"), at: 0.25))
        XCTAssertEqual(inside.record(reading("start the cart"), at: 2), .init(ending: .passageNotFound, edit: nil))

        var standing = observation("art")
        XCTAssertNil(standing.record(reading("start the art."), at: 0.25))
        XCTAssertTrue(standing.isFollowingPassage)
    }

    func testFieldLongerThanTheLimitIsNotFollowed() {
        var limits = CorrectionObservation.Limits()
        limits.maximumFieldLength = 100
        var observation = observation(limits: limits)
        let field = String(repeating: "word ", count: 30) + dictated
        XCTAssertNil(observation.record(reading(field), at: 0.25))
        XCTAssertEqual(observation.record(reading(field), at: 2), .init(ending: .passageNotFound, edit: nil))
    }

    func testTextWithoutAWordOrBeyondTheLimitIsNotObserved() {
        XCTAssertNil(CorrectionObservation(insertedText: "", startedAt: 0))
        XCTAssertNil(CorrectionObservation(insertedText: " …\n", startedAt: 0))
        var limits = CorrectionObservation.Limits()
        limits.maximumFieldLength = 10
        XCTAssertNil(CorrectionObservation(insertedText: dictated, startedAt: 0, limits: limits))
        XCTAssertNotNil(CorrectionObservation(insertedText: " codec \n", startedAt: 0, limits: limits))
    }

    // MARK: Web views

    func testNoBreakSpacesAndTrailingNewlinesAreNotEdits() {
        var observation = observation()
        XCTAssertNil(observation.record(reading("Hi.\u{00A0}please\u{00A0}open codec today\n"), at: 0.25))
        XCTAssertTrue(observation.isFollowingPassage)
        XCTAssertNil(observation.record(reading("Hi. please open\u{202F}codec\u{2007}today"), at: 1))
        XCTAssertNil(observation.record(reading("Hi.\u{00A0}please open codec today\n\n"), at: 2))
        XCTAssertEqual(observation.concludeForDictation(reading: reading("Hi. please open codec today \n"), at: 3),
                       .init(ending: .dictationStarted, edit: nil))
    }

    func testCorrectionIsReadThroughNoBreakSpacesAndTrailingNewlines() {
        var observation = observation()
        XCTAssertNil(observation.record(reading("Hi.\u{00A0}please open codec today\n"), at: 0.25))
        observation.keyPressed(isCommit: false, at: 3)
        XCTAssertNil(observation.record(reading("Hi. please\u{00A0}open\u{00A0}codex today\n\n"), at: 3.25))
        XCTAssertEqual(observation.concludeForDictation(reading: reading("Hi. please open\u{00A0}codex today"), at: 5),
                       .init(ending: .dictationStarted, edit: edit, keptPassage: corrected))
    }

    func testTransientEmptyOrUnreadableValueIsTolerated() {
        var observation = following()
        observation.keyPressed(isCommit: false, at: 3)
        XCTAssertNil(observation.record(reading("Hi. " + corrected), at: 3.25))
        XCTAssertNil(observation.record(reading(""), at: 5))
        XCTAssertNil(observation.record(reading(nil), at: 5.5))
        XCTAssertNil(observation.record(reading("Hi. " + corrected), at: 5.75))
        XCTAssertNil(observation.record(reading(""), at: 20))
        XCTAssertNil(observation.record(reading("Hi. " + corrected), at: 20.75))
        XCTAssertEqual(observation.record(reading("Hi. " + corrected), at: 60), .init(ending: .windowExpired, edit: edit, keptPassage: corrected))
    }

    func testValueCutShortInsideThePassageIsNotAnEdit() {
        var observation = following(suffix: " And then some more text.")
        XCTAssertNil(observation.record(reading("Hi. please op"), at: 5))
        XCTAssertEqual(observation.record(reading("Hi. please op"), at: 6.25), .init(ending: .fieldLost, edit: nil))
    }

    func testValueCutShortAtTheEndOfTheFieldYieldsNoCorrection() {
        // With nothing after the passage the cut looks like an edit. The extractor refuses it.
        var observation = following()
        XCTAssertNil(observation.record(reading("Hi. please open cod"), at: 5))
        XCTAssertNil(observation.record(reading("Hi. please open cod"), at: 7))
        let conclusion = observation.record(reading("Hi. please open cod"), at: 60)
        let edit = try? XCTUnwrap(conclusion?.edit)
        XCTAssertEqual(edit?.after, "Hi. please open cod")
        XCTAssertTrue(edit.map { CorrectionExtractor.findings(in: $0, lexicon: correctionTestLexicon) }?.compactMap(\.candidate).isEmpty ?? false)
    }

    func testDeletedOrEmptiedPassageIsNotAnEdit() {
        for remains in ["Hi. ", "Hi. pl", "Hi. …"] {
            var observation = following()
            XCTAssertNil(observation.record(reading(remains), at: 5))
            XCTAssertEqual(observation.record(reading(remains), at: 6.25), .init(ending: .fieldLost, edit: nil), remains)
        }
    }

    func testPassageThatGrowsBeyondAnEditIsNotFollowed() {
        var observation = following()
        let grown = "Hi. " + corrected + String(repeating: " and more", count: 40)
        XCTAssertNil(observation.record(reading(grown), at: 5))
        XCTAssertEqual(observation.record(reading(grown), at: 6.25), .init(ending: .fieldLost, edit: nil))
    }

    // MARK: Edits around the passage

    func testWordsTypedAfterThePassageBelongToTheEdit() throws {
        var observation = following()
        observation.keyPressed(isCommit: false, at: 3)
        XCTAssertNil(observation.record(reading("Hi. " + corrected + " and then run it"), at: 3.25))
        let conclusion = observation.concludeForDictation(reading: nil, at: 4)
        let edit = try XCTUnwrap(conclusion.edit)
        XCTAssertEqual(edit.after, "Hi. " + corrected + " and then run it")
        XCTAssertEqual(CorrectionExtractor.findings(in: edit, lexicon: correctionTestLexicon).compactMap(\.candidate).map(\.canonical), ["codex"])
    }

    func testEditBeforeThePassageEndsTheObservationWithoutAResult() {
        var observation = following()
        observation.keyPressed(isCommit: false, at: 3)
        XCTAssertNil(observation.record(reading("Hello. " + dictated), at: 3.25))
        XCTAssertEqual(observation.record(reading("Hello. " + dictated), at: 4.5), .init(ending: .fieldLost, edit: nil))
    }

    func testEditAfterThePassageEndsTheObservationWithoutAResult() {
        var observation = following(suffix: " Bye.")
        observation.keyPressed(isCommit: false, at: 3)
        XCTAssertNil(observation.record(reading("Hi. " + dictated + " Goodbye."), at: 3.25))
        XCTAssertEqual(observation.record(reading("Hi. " + dictated + " Goodbye."), at: 4.5), .init(ending: .fieldLost, edit: nil))
    }

    func testSettledCorrectionSurvivesALaterEditElsewhereInTheField() {
        var observation = following(suffix: " Bye.")
        observation.keyPressed(isCommit: false, at: 3)
        XCTAssertNil(observation.record(reading("Hi. " + corrected + " Bye."), at: 3.25))
        XCTAssertNil(observation.record(reading("Hi. " + corrected + " Bye."), at: 4.5))
        observation.keyPressed(isCommit: false, at: 8)
        XCTAssertNil(observation.record(reading("Hello. " + corrected + " Bye."), at: 8.25))
        XCTAssertEqual(observation.record(reading("Hello. " + corrected + " Bye."), at: 9.5), .init(
            ending: .fieldLost, edit: ObservedEdit(before: "Hi. " + dictated + " Bye.", after: "Hi. " + corrected + " Bye.", beginsField: true), keptPassage: corrected))
    }

    func testUnsettledCorrectionDoesNotSurviveAnEditElsewhere() {
        var observation = following(suffix: " Bye.")
        observation.keyPressed(isCommit: false, at: 3)
        XCTAssertNil(observation.record(reading("Hi. please open cod today Bye."), at: 3.25))
        observation.keyPressed(isCommit: false, at: 3.5)
        XCTAssertNil(observation.record(reading("Hello. please open cod today Bye."), at: 3.75))
        XCTAssertEqual(observation.record(reading("Hello. please open cod today Bye."), at: 5), .init(ending: .fieldLost, edit: nil))
    }

    func testContextIsCutBetweenWords() throws {
        let before = (0..<80).map { "before\($0)" }.joined(separator: " ") + " "
        let after = " " + (0..<80).map { "after\($0)" }.joined(separator: " ")
        var observation = observation()
        XCTAssertNil(observation.record(reading(before + dictated + after), at: 0.25))
        observation.keyPressed(isCommit: false, at: 3)
        XCTAssertNil(observation.record(reading(before + corrected + after), at: 3.25))
        let edit = try XCTUnwrap(observation.concludeForDictation(reading: nil, at: 4).edit)
        XCTAssertFalse(edit.beginsField)
        let parts = edit.before.components(separatedBy: dictated)
        XCTAssertEqual(parts.count, 2)
        XCTAssertEqual(edit.after, parts[0] + corrected + parts[1])
        XCTAssertTrue(before.hasSuffix(parts[0]) && after.hasPrefix(parts[1]))
        XCTAssertTrue((100...160).contains(parts[0].utf16.count) && (100...160).contains(parts[1].utf16.count))
        XCTAssertTrue(parts[0].first!.isWhitespace, "starts between words")
        XCTAssertTrue(after.dropFirst(parts[1].count).first!.isWhitespace, "ends between words")
    }

    // MARK: Consecutive dictations

    func testRapidConsecutiveDictationsEachLearnFromTheirOwnPassage() throws {
        var first = observation("open codec")
        XCTAssertNil(first.record(reading("open codec", caret: 10), at: 0.25))
        first.keyPressed(isCommit: false, at: 1)
        XCTAssertNil(first.record(reading("open codex"), at: 1.25))
        let firstEdit = try XCTUnwrap(first.concludeForDictation(reading: reading("open codex"), at: 1.5).edit)
        XCTAssertEqual(firstEdit, ObservedEdit(before: "open codec", after: "open codex", beginsField: true))

        // The same words again, right behind the corrected ones.
        var second = CorrectionObservation(insertedText: "open codec", startedAt: 2)!
        XCTAssertNil(second.record(reading("open codex open codec", caret: 21), at: 2.25))
        XCTAssertTrue(second.isFollowingPassage)
        second.keyPressed(isCommit: false, at: 3)
        XCTAssertNil(second.record(reading("open codex open codex"), at: 3.25))
        let secondEdit = try XCTUnwrap(second.concludeForDictation(reading: nil, at: 3.5).edit)
        XCTAssertEqual(secondEdit, ObservedEdit(before: "open codex open codec", after: "open codex open codex", beginsField: true))
        let learned = CorrectionExtractor.findings(in: secondEdit, lexicon: correctionTestLexicon).compactMap(\.candidate)
        XCTAssertEqual(learned.map(\.mishearing), ["codec"])

        // The first observation is over and takes nothing from the second passage.
        XCTAssertEqual(first.record(reading("open codex open codex"), at: 4)?.edit, firstEdit)
    }

    func testSameWordsDictatedTwiceWithoutAnInsertionPointAreNotFollowed() {
        var second = CorrectionObservation(insertedText: "open codec", startedAt: 2)!
        XCTAssertNil(second.record(reading("open codec open codec"), at: 2.25))
        XCTAssertEqual(second.record(reading("open codec open codec"), at: 4), .init(ending: .passageNotFound, edit: nil))
    }

    // MARK: Properties

    private struct Generator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state
        }
    }

    func testAnyTimelineEndsAndReportsOnlyTextThatWasRead() {
        let passages = [dictated, corrected, "please open cod today", "please open today", "please open Kodex today now", "pl", ""]
        let fields: [String?] = passages.map { "Hi. " + $0 + " Bye." } + ["", nil, "Hello. " + corrected + " Bye.", "Message"]
        let readable = Set(passages.map { "Hi. " + $0 + " Bye." })
        var generator = Generator(state: 41)
        var reported = 0
        for _ in 0..<400 {
            var observation = observation()
            XCTAssertNil(observation.record(reading("Hi. " + dictated + " Bye."), at: 0.25))
            var time = 0.25
            var conclusion: CorrectionObservation.Conclusion?
            while conclusion == nil, time < 400 {
                time += Double(Int.random(in: 1...40, using: &generator)) / 8
                switch Int.random(in: 0..<10, using: &generator) {
                case 0...2: observation.keyPressed(isCommit: false, at: time)
                case 3: observation.keyPressed(isCommit: true, at: time)
                case 4: conclusion = observation.concludeForDictation(reading: reading(fields.randomElement(using: &generator)!), at: time)
                default:
                    conclusion = observation.record(
                        reading(fields.randomElement(using: &generator)!, focused: Bool.random(using: &generator)), at: time)
                }
            }
            guard let conclusion else { return XCTFail("still observing at \(time)") }
            XCTAssertEqual(observation.conclusion, conclusion)
            if let edit = conclusion.edit {
                reported += 1
                XCTAssertEqual(edit.before, "Hi. " + dictated + " Bye.")
                XCTAssertNotEqual(edit.after, edit.before)
                XCTAssertTrue(readable.contains(edit.after), edit.after)
                XCTAssertNotEqual(conclusion.ending, .passageNotFound)
            }
        }
        XCTAssertGreaterThan(reported, 0)
    }
}
