import AppKit
import DictationCore
import SwiftUI
import TextProcessing
import XCTest
@testable import LocalDictation

final class SettingsCopyAndRulesTests: XCTestCase {
    func testFunctionKeyIsLowercaseAndFollowsTheModifierSymbols() throws {
        XCTAssertEqual(TriggerKey.function.displayName, "fn")
        XCTAssertEqual(try XCTUnwrap(ModifierChord([.function, .control])).displayName, "⌃ fn")
        XCTAssertEqual(try XCTUnwrap(ModifierChord([.function, .option, .command])).displayName, "⌥⌘ fn")
        XCTAssertEqual(try XCTUnwrap(ModifierChord([.option, .command])).displayName, "⌥⌘")
        for chord in [ModifierChord([.function, .shift]), ModifierChord([.function, .control])].compactMap({ $0 }) {
            XCTAssertFalse(chord.displayName.contains("Fn"), chord.displayName)
        }
    }

    @MainActor func testShortcutFieldInvitesAClickWhenEmpty() throws {
        XCTAssertEqual(SettingsShortcutField.title(nil, recording: false), "Click to Record")
        XCTAssertEqual(SettingsShortcutField.title(nil, recording: true), "Type Shortcut")
        let chord = try XCTUnwrap(ModifierChord([.function, .control]))
        XCTAssertEqual(SettingsShortcutField.title(.modifiers(chord), recording: false), "⌃ fn")
    }

    @MainActor func testRecordingModesUseTheirShortNames() {
        XCTAssertEqual(GeneralPane.recordingModes.map(\.title), ["Toggle", "Push to talk", "Push to talk, double-press to lock"])
        XCTAssertEqual(GeneralPane.recordingModes.map(\.mode), [.toggle, .hold, .doubleTapLock])
    }

    @MainActor func testStopAndSendNamesTheChordItPresses() {
        XCTAssertEqual(GeneralPane.stopAndSendExplanation, "Inserts the text, then presses ⌘↩.")
    }

    @MainActor func testTabGlyphsAreDitheredAt2xAndSolidAt1x() throws {
        func alphas(_ image: NSImage, pixels: Int) throws -> [Int] {
            let bitmap = try XCTUnwrap(image.representations.compactMap { $0 as? NSBitmapImageRep }.first { $0.pixelsWide == pixels })
            let data = try XCTUnwrap(bitmap.bitmapData)
            return (0..<pixels * pixels).map { Int(data[$0 * 4 + 3]) }
        }
        for pane in SettingsPane.allCases {
            let image = SettingsTabGlyph.image(for: pane)
            XCTAssertTrue(try alphas(image, pixels: 48).allSatisfy { $0 == 0 || $0 == 255 }, pane.title)
            XCTAssertTrue(try alphas(image, pixels: 24).contains { $0 > 0 && $0 < 255 }, pane.title)
        }
        // The 2x fade thins the lower half. At 1x the clock's ring is as strong below as above.
        let clock = try alphas(SettingsTabGlyph.image(for: .history), pixels: 24)
        let top = clock.prefix(24 * 8).reduce(0, +), bottom = clock.suffix(24 * 8).reduce(0, +)
        XCTAssertGreaterThan(Double(bottom), Double(top) * 0.8)
    }

    @MainActor func testProviderKeyFootnoteHoldsForBothKeyStores() {
        // Ad-hoc signed builds keep keys in a private file, so the footnote must not promise Keychain.
        XCTAssertFalse(ProviderKeyList.storageFootnote.contains("Keychain"))
        XCTAssertEqual(ProviderKeyList.storageFootnote, "Stored on this Mac and sent only to its provider.")
    }

    private let discord = AppExceptionEntry(id: "com.hnc.Discord", name: "Discord", url: nil, builtIn: true)
    private let notes = AppExceptionEntry(id: "com.apple.Notes", name: "Notes", url: nil, builtIn: false)

    func testBuiltInRuleShowsResetOnlyAfterItsStyleChanges() {
        var profiles = ProfileResolver()
        XCTAssertEqual(ApplicationRowAccessory.of(discord, exclusions: false, profiles: profiles), .none)
        profiles.setStyle(.unformatted, for: "com.hnc.discord")
        XCTAssertEqual(profiles.override(for: discord.id), .verbatim)
        XCTAssertEqual(ApplicationRowAccessory.of(discord, exclusions: false, profiles: profiles), .restoreDefault)
        profiles.removeOverride(for: discord.id)
        XCTAssertTrue(profiles.overrides.isEmpty)
        XCTAssertEqual(profiles.profile(forBundleIdentifier: discord.id), .chat)
        XCTAssertEqual(ApplicationRowAccessory.of(discord, exclusions: false, profiles: profiles), .none)
    }

    func testChoosingTheDefaultStyleRemovesTheOverride() {
        var profiles = ProfileResolver()
        profiles.overrides["com.apple.Terminal"] = .chat
        // Terminal's built-in profile shows as Unformatted, so choosing Unformatted restores the Terminal profile.
        profiles.setStyle(.unformatted, for: "com.apple.terminal")
        XCTAssertNil(profiles.override(for: "com.apple.Terminal"))
        XCTAssertEqual(profiles.profile(forBundleIdentifier: "com.apple.Terminal"), .terminal)
        // A saved override equal to the default style needs no reset.
        profiles.overrides["com.hnc.Discord"] = .chat
        XCTAssertFalse(profiles.overridesBuiltInStyle(of: "com.hnc.Discord"))
    }

    func testAddedRulesAndExclusionsAreRemovable() {
        var profiles = ProfileResolver()
        profiles.setStyle(.doNotInsert, for: notes.id)
        XCTAssertEqual(profiles.override(for: notes.id), .suppressed)
        XCTAssertEqual(ApplicationRowAccessory.of(notes, exclusions: false, profiles: profiles), .remove)
        XCTAssertEqual(ApplicationRowAccessory.of(discord, exclusions: true, profiles: profiles), .remove)
    }

    func testRuleStylesKeepTheirStoredProfiles() {
        XCTAssertEqual(ApplicationTextStyle(.code), .unformatted)
        XCTAssertEqual(ApplicationTextStyle(.terminal), .unformatted)
        XCTAssertEqual(ApplicationTextStyle.allCases.map(\.profile), [.verbatim, .chat, .suppressed])
    }

    @MainActor func testRuleMenuShowsAndChangesTheStyle() throws {
        // The menu sends its action through the application object, which no earlier test is certain to have created.
        _ = NSApplication.shared
        var style = ApplicationTextStyle.formatted
        let binding = Binding(get: { style }, set: { style = $0 })
        let hosting = NSHostingController(rootView: ApplicationStylePopUpButton(title: "Text style for Notes", selection: binding).fixedSize())
        let window = NSWindow(contentViewController: hosting)
        defer { window.close() }
        window.layoutIfNeeded()
        func find(_ view: NSView) -> NSPopUpButton? { (view as? NSPopUpButton) ?? view.subviews.lazy.compactMap(find).first }
        let button = try XCTUnwrap(find(hosting.view))
        XCTAssertEqual(button.itemArray.map(\.title), ["Unformatted", "Formatted", "", "Do not insert"])
        XCTAssertEqual(button.titleOfSelectedItem, "Formatted")
        XCTAssertEqual(button.accessibilityLabel(), "Text style for Notes")
        let menu = try XCTUnwrap(button.menu)
        menu.performActionForItem(at: try XCTUnwrap(button.itemArray.firstIndex { $0.title == "Do not insert" }))
        XCTAssertEqual(style, .doNotInsert)
    }
}
