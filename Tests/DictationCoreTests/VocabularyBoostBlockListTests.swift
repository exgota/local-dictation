import XCTest

@testable import DictationCore

final class VocabularyBoostBlockListTests: XCTestCase {
    func testUndoneReplacementIsBlockedIgnoringCaseAndPunctuation() {
        let blockList = VocabularyBoostBlockList([.init(original: "customers", term: "Kustomer")])
        XCTAssertFalse(blockList.permits(original: "Customers,", term: "kustomer"))
        XCTAssertTrue(blockList.permits(original: "clients", term: "Kustomer"))
        XCTAssertTrue(blockList.permits(original: "customers", term: "Supabase"))
        XCTAssertFalse(blockList.permits([.init(original: "super base", term: "Supabase"), .init(original: "customers", term: "Kustomer")]))
    }

    func testEmptyOriginalBlocksTheTermEverywhere() {
        let blockList = VocabularyBoostBlockList([.init(original: "", term: "Kioxia")])
        XCTAssertFalse(blockList.permits(original: "anything", term: "kioxia"))
        XCTAssertTrue(VocabularyBoostBlockList().permits(original: "customers", term: "Kustomer"))
        XCTAssertTrue(VocabularyBoostBlockList().isEmpty)
    }
}
