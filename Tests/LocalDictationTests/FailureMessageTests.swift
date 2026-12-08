import DictationCore
import XCTest
@testable import LocalDictation

final class FailureMessageTests: XCTestCase {
    func testOnlyAFailureNothingElseShowsIsReported() {
        let inserted = DeliveryLifecycle.Outcome.inserted(application: "Editor", method: .paste, profile: "verbatim")
        XCTAssertNil(FailureMessage.message(for: inserted, submissionIsUnsent: false))
        XCTAssertEqual(FailureMessage.message(for: inserted, submissionIsUnsent: true),
                       "Inserted, but not sent. Press ⌘Return to send.")
        XCTAssertEqual(FailureMessage.message(for: .refused("No speech was recognized."), submissionIsUnsent: false),
                       "No speech was recognized.")
        XCTAssertEqual(FailureMessage.message(for: .refused("No speech was recognized."), submissionIsUnsent: true),
                       "No speech was recognized. Nothing was sent.")
        for unsent in [false, true] {
            XCTAssertNil(FailureMessage.message(for: .cancelled, submissionIsUnsent: unsent))
            for miss in DictationMiss.allCases {
                XCTAssertNil(FailureMessage.message(for: .parked(miss), submissionIsUnsent: unsent), "Park shows \(miss)")
            }
        }
    }

    func testAnEditThatWasNotAppliedSaysHowToRecoverIt() {
        XCTAssertEqual(FailureMessage.editNotApplied("Focus moved", pasteShortcut: "⌥⇧V"),
                       "Focus moved, so nothing was replaced. Press ⌥⇧V to paste the edit.")
        XCTAssertEqual(FailureMessage.editNotApplied("The selection changed", pasteShortcut: nil),
                       "The selection changed, so nothing was replaced. Paste Last Text has the edit.")
    }
}
