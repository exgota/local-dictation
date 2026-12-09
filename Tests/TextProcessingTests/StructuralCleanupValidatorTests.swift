import XCTest
@testable import TextProcessing

final class StructuralCleanupValidatorTests: XCTestCase {
    private func assertAccepted(_ examples: [(String, String)], file: StaticString = #filePath, line: UInt = #line) {
        for (original, cleanup) in examples {
            XCTAssertNil(StructuralCleanupValidator.rejection(of: cleanup, original: original),
                         "\(original) → \(cleanup)", file: file, line: line)
        }
    }

    private func assertRejected(
        _ examples: [(String, String)], reason: StructuralCleanupValidator.Rejection? = nil,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        for (original, cleanup) in examples {
            let rejection = StructuralCleanupValidator.rejection(of: cleanup, original: original)
            if let reason {
                XCTAssertEqual(rejection, reason, "\(original) → \(cleanup)", file: file, line: line)
            } else {
                XCTAssertNotNil(rejection, "\(original) → \(cleanup)", file: file, line: line)
            }
        }
    }

    func testAllowsCapitalizationPunctuationAndListMarkers() {
        assertAccepted([
            ("we need apples pears and plums", "We need:\n1. Apples\n2. Pears\n3. And plums."),
            ("we need apples pears and plums", "We need:\n- Apples\n- Pears\n- And plums."),
            ("1. Apples\r\n2. Pears", "- Apples\n- Pears"),
            ("review the out of office draft", "Review the out-of-office draft."),
            ("is the build green", "Is the build green?"),
            ("Keep café data.", "Keep cafe\u{0301} data."),
        ])
        XCTAssertTrue(StructuralCleanupValidator.accepts("Unchanged.", original: "Unchanged."))
    }

    func testAllowsHesitationsAndAdjacentStutters() {
        assertAccepted([
            ("um please please send the the report", "Please send the report."),
            ("we can we can ship today", "We can ship today."),
            ("send it to to Alex, uh, please", "Send it to Alex, please."),
            ("so, like, we should go", "So we should go."),
            ("uh, um", ""),
        ])
        assertRejected([
            ("I like the report", "I the report."),
            ("I had had enough", "I had enough."),
            ("Go. Go home.", "Go home."),
            ("ship today, then ship tomorrow", "Ship today, then tomorrow."),
            ("please please send this", "Send this."),
            ("it is very far away", "It is far away."),
        ])
    }

    func testAllowsDeterministicEmailURLAndCodeFormatting() {
        assertAccepted([
            ("email jane dot doe at example dot net", "Email jane.doe@example.net."),
            ("open example dot net slash docs", "Open example.net/docs."),
            ("use the doc string in git hub", "Use the docstring in GitHub."),
            ("run generate underscore docs", "Run generate_docs."),
            ("use check out in the namespace", "Use check out in the NameSpace."),
            ("read v three", "Read v3."),
        ])
        assertRejected([
            ("email jane dot doe at example dot net", "Email jane.doe@examples.net."),
            ("open example net", "Open example.net."),
            ("open the docs", "Open the docs at example.net."),
            ("call the rapist", "Call therapist."),
            ("read path underscores", "Read path_."),
            ("use camel case identifier", "Use camelCaseIdentifier."),
        ])
    }

    func testAllowsUnambiguousNumberFormatting() {
        assertAccepted([
            ("the invoice is twenty three thousand four hundred and fifty dollars", "The invoice is $23,450."),
            ("the balance is minus three point zero five", "The balance is −3.05."),
            ("we grew by twelve point six percent", "We grew by 12.6%."),
            ("pay twenty five pounds sterling", "Pay £25."),
            ("one million two hundred thousand tickets", "1,200,000 tickets."),
            ("a hundred and fifty dollars", "$150."),
            ("a thousand tickets", "1,000 tickets."),
            ("open the twenty third page", "Open the 23rd page."),
            ("ship January sixth", "Ship January 6."),
            ("save to room ٤٢", "Save to room 42."),
            ("the reading was - 4", "The reading was -4."),
        ])
    }

    func testClockFormattingPreservesBothNumbersAndTheirRanges() {
        assertAccepted([("7 30", "7:30"), ("at 23 05", "At 23:05.")])
        assertRejected([("7 30", "7:03"), ("7 61", "7:61"), ("24 30", "24:30"), ("7 5", "7:05"),
                        ("7. 30", "7:30"), ("7 30", "7:30 PM")])
    }

    func testRejectsInventedOrChangedNumbersAndUnits() {
        assertRejected([
            ("send the report", "Send report 2."),
            ("the invoice is $23,450", "The invoice is $2,345."),
            ("the invoice is $23,450", "The invoice is €23,450."),
            ("the sign was -3.05", "The sign was 3.05."),
            ("pay five dollars", "Pay five."),
            ("the code is 0042", "The code is 42."),
            ("the number is one two", "The number is 12."),
            ("the total is 4,56", "The total is 456."),
            ("read v2", "Read v3."),
            ("the reading was - five", "The reading was five."),
            ("ship January second", "Ship January 3."),
            ("inventory count", "7. Inventory count."),
            ("take 2 pills", "1. Take pills."),
            ("take the dose", "Take 2 doses."),
        ], reason: .number)
        assertRejected([("pick 3–5", "Pick 3 5.")])
    }

    func testAcceptsNegationTypographyButRejectsPolarityEdits() {
        assertAccepted([
            ("do not ship it", "Don’t ship it."),
            ("we can't merge it", "We cannot merge it."),
            ("we won't move", "We will not move."),
        ])
        assertRejected([
            ("don't ship it", "Ship it."),
            ("ship it", "Do not ship it."),
            ("never ship it", "Ship it."),
            ("no no changes", "No changes."),
            ("there is nothing else", "There is something else."),
            ("do it without an audit", "Do it with an audit."),
            ("x equals ¬ready", "x equals ready"),
        ], reason: .negation)
        assertRejected([("positive and negative values", "Positive and values.")])
    }

    func testAllowsCueAnchoredReparandaAndPreservesReplacement() {
        assertAccepted([
            ("send it to Lee no wait to Rivera", "Send it to Rivera."),
            ("book two seats, actually three seats", "Book three seats."),
            ("make it four actually five", "Make it five."),
            ("use six, no, seven", "Use seven."),
            ("use six, wait no, seven", "Use seven."),
            ("send it Tuesday, sorry, Wednesday", "Send it Wednesday."),
            ("use 14, make that 41", "Use 41."),
            ("File it. Cancel order two. Scratch that, cancel order three.", "File it. Cancel order three."),
            ("undo my last git commit, actually no, the last three commits", "Undo my last three commits."),
            ("Don't ship it, no wait, ship it.", "Ship it."),
            ("send the old file, I mean, send the updated file", "Send the updated file."),
            ("use 2, no wait, 3, make that 4", "Use 4."),
        ])
        assertRejected([
            ("Send the report, but do not publish the appendix.", "Send the report."),
            ("Don't ship it. Actually, review the draft.", "Review the draft."),
            ("Don't ship it, actually, review the draft.", "Review the draft."),
            ("Buy tea rather than coffee.", "Buy coffee."),
            ("I am sorry you lost the file", "You lost the file."),
            ("Buy tea, no wait", "Buy tea."),
            ("Send it to Lee, no wait to Rivera.", "Send it."),
            ("Send 2 files. Book Monday, no wait, Tuesday.", "Book Tuesday."),
            ("Use 3, make that 4.", "Use 5."),
            ("Notify Lee, no wait, notify Rivera on Tuesday.", "Notify Rivera."),
        ])
    }

    func testRejectsSubstitutionsReorderingAndUnsupportedDeletions() {
        assertRejected([
            ("ship the patch today", "Deploy the patch today."),
            ("ship the patch today", "Today ship the patch."),
            ("ship the patch today", "Ship today."),
            ("ship the patch today", "Sure, ship the patch today."),
            ("review and send", "Send and review."),
        ], reason: .unsupportedEdit)
        assertRejected([("review the draft", ""), ("review the draft", "...")], reason: .empty)
        assertRejected([(String(repeating: "review ", count: 1025), "Review.")], reason: .tooLong)
    }
}
