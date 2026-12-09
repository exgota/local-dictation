import XCTest
@testable import LocalDictation

final class SubmissionHoldTests: XCTestCase {
    private func dictation(stoppedAt: TimeInterval, process: pid_t? = 10, isRetained: Bool = false,
                           requiresRecovery: Bool = false) -> SubmissionHold.PendingDictation {
        .init(identifier: UUID(), stoppedAt: stoppedAt, processIdentifier: process, isRetained: isRetained,
              requiresRecovery: requiresRecovery)
    }

    func testTheMostRecentPendingDictationReceivesTheSend() {
        let older = dictation(stoppedAt: 1), newer = dictation(stoppedAt: 2, process: 11)
        XCTAssertEqual(SubmissionHold.recipient(among: [newer, older]), newer)
        XCTAssertEqual(SubmissionHold.recipient(among: [older, newer]), newer)
        XCTAssertNil(SubmissionHold.recipient(among: []))
    }

    func testCommandReturnPassesThroughInAnyOtherApplication() {
        let pending = [dictation(stoppedAt: 1)]
        XCTAssertTrue(SubmissionHold.holdsCommandReturn(among: pending, frontmostProcessIdentifier: 10))
        XCTAssertFalse(SubmissionHold.holdsCommandReturn(among: pending, frontmostProcessIdentifier: 11))
        XCTAssertFalse(SubmissionHold.holdsCommandReturn(among: pending, frontmostProcessIdentifier: nil))
        XCTAssertFalse(SubmissionHold.holdsCommandReturn(among: [], frontmostProcessIdentifier: 10))
    }

    func testNothingIsHeldForTextThatCannotBeSentSoon() {
        let ready = dictation(stoppedAt: 2)
        // A retained dictation holds up every later one.
        XCTAssertNil(SubmissionHold.recipient(among: [dictation(stoppedAt: 1, isRetained: true, requiresRecovery: true), ready]))
        XCTAssertNil(SubmissionHold.recipient(among: [dictation(stoppedAt: 3, requiresRecovery: true), ready]))
        // An edit or a protected target is the latest: the send must not go to the dictation before it.
        XCTAssertNil(SubmissionHold.recipient(among: [ready, dictation(stoppedAt: 3, process: nil)]))
    }
}
