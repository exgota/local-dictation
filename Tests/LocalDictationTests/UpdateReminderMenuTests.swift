import AppKit
import XCTest
@testable import LocalDictation

final class UpdateReminderMenuTests: XCTestCase {
    @MainActor func testUpdateCommandIsAbsentWithoutPendingUpdate() {
        let menu = NSMenu()
        for recording in [false, true] {
            StatusMenu.populate(menu, state: .init(recording: recording), target: nil)
            XCTAssertNil(menu.item(withTitle: "Install Update…"))
        }
    }

    @MainActor func testPendingUpdateStartsSecondCommandGroupWhileIdleOrRecording() throws {
        let menu = NSMenu()
        let target = NSObject()
        for recording in [false, true] {
            StatusMenu.populate(menu, state: .init(recording: recording, hasPendingUpdate: true), target: target)
            let update = try XCTUnwrap(menu.item(withTitle: "Install Update…"))
            let index = menu.index(of: update)
            XCTAssertTrue(menu.item(at: index - 1)?.isSeparatorItem == true)
            XCTAssertEqual(menu.item(at: index + 1)?.title, "Settings…")
            XCTAssertEqual(update.action, #selector(ApplicationDelegate.checkForUpdates))
            XCTAssertTrue(update.target === target)
            XCTAssertTrue(update.isEnabled)
            XCTAssertEqual(update.keyEquivalent, "")
            XCTAssertNil(menu.items.first?.view)
        }
    }

    @MainActor func testRebuildingMenuKeepsOneReminderAndClearingPendingUpdateRemovesIt() {
        let menu = NSMenu()
        StatusMenu.populate(menu, state: .init(showsHistory: true, hasPendingUpdate: true), target: nil)
        StatusMenu.populate(menu, state: .init(showsHistory: true, hasPendingUpdate: true), target: nil)
        XCTAssertEqual(menu.items.filter { $0.title == "Install Update…" }.count, 1)
        XCTAssertNotNil(menu.item(withTitle: "History…"))
        StatusMenu.populate(menu, state: .init(showsHistory: true), target: nil)
        XCTAssertNil(menu.item(withTitle: "Install Update…"))
        let settingsIndex = menu.indexOfItem(withTitle: "Settings…")
        XCTAssertTrue(menu.item(at: settingsIndex - 1)?.isSeparatorItem == true)
    }
}
