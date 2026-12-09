import AppKit
import XCTest
@testable import LocalDictation

final class ReleaseNotesTests: XCTestCase {
    private func announcement() throws -> ReleaseNotesAnnouncement {
        let suite = "ReleaseNotesTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        return ReleaseNotesAnnouncement(defaults: defaults)
    }

    func testAFreshInstallNeverShowsTheNotes() throws {
        let announcement = try announcement()
        announcement.recordFirstLaunch(settingsFileExists: false)
        XCTAssertFalse(announcement.isDue)
        // The first launch created settings.json, so the second finds one.
        announcement.recordFirstLaunch(settingsFileExists: true)
        XCTAssertFalse(announcement.isDue)
    }

    func testAnUpgradeShowsTheNotesOnce() throws {
        let announcement = try announcement()
        announcement.recordFirstLaunch(settingsFileExists: true)
        XCTAssertTrue(announcement.isDue)
        // Setup opened instead, so they are still due at the next launch.
        announcement.recordFirstLaunch(settingsFileExists: true)
        XCTAssertTrue(announcement.isDue)
        announcement.markShown()
        XCTAssertFalse(announcement.isDue)
        announcement.recordFirstLaunch(settingsFileExists: true)
        XCTAssertFalse(announcement.isDue)
    }

    func testWhatTheNotesCallOffIsOffAfterAnUpgrade() throws {
        XCTAssertEqual(ReleaseNotes.offUntilSetUp.map(\.name),
                       ["Names on screen", "Learn from my fixes", "Edit selection", "Stop and send with ⌘↩", "Mouse button",
                        "Voice snippets"])
        XCTAssertTrue(ReleaseNotes.offUntilSetUp.allSatisfy { $0.location?.hasPrefix("Settings → ") == true })
        XCTAssertTrue(ReleaseNotes.workingNow.allSatisfy { $0.location == nil })
        // A settings file from 1.x has none of the keys 2.0 added.
        let upgraded = try JSONDecoder().decode(DictationConfiguration.self, from: Data("{}".utf8))
        // Names on screen is on but does nothing until its model is downloaded.
        XCTAssertFalse(upgraded.correctionLearning.isEnabled)
        XCTAssertNil(upgraded.editShortcut)
        XCTAssertFalse(upgraded.stopAndSubmitOnCommandReturn)
        XCTAssertFalse(upgraded.acceptsAdditionalTrigger)
        XCTAssertTrue(upgraded.voiceSnippets.isEmpty)
    }

    @MainActor func testTheWindowFitsASmallScreenWithoutBeingShown() {
        let window = ReleaseNotesWindowController.makeWindow()
        defer { window.close() }
        window.layoutIfNeeded()
        XCTAssertFalse(window.isVisible)
        let size = window.contentView?.fittingSize ?? .zero
        XCTAssertEqual(size.width, 500)
        XCTAssertGreaterThan(size.height, 300)
        // With its title bar it clears the menu bar and Dock of an 800 pt tall screen.
        XCTAssertLessThan(size.height, 660)
    }
}
