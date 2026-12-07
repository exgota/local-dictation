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
