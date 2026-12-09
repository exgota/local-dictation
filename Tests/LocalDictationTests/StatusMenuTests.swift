import AppKit
import Carbon.HIToolbox
import DictationCore
import XCTest
@testable import LocalDictation

@MainActor private final class MenuActionTarget: NSObject {
    var pasteCount = 0
    @objc func repasteLastTranscript() { pasteCount += 1 }
}

final class StatusMenuTests: XCTestCase {
    /// Rows as titles, with "—" for a separator.
    @MainActor private func outline(_ menu: NSMenu) -> [String] { menu.items.map { $0.isSeparatorItem ? "—" : $0.title } }

    @MainActor func testMenuHasFourGroupsInTitleCaseWithQuitAlone() {
        let menu = NSMenu()
        StatusMenu.populate(menu, state: .init(canPaste: true, showsHistory: true, hasPendingUpdate: true), target: nil)
        XCTAssertEqual(outline(menu), [
            "Start Dictation", "Paste Last Text", "History…", "—", "Pause Shortcuts", "—",
            "Install Update…", "Settings…", "—", "Quit Local Dictation",
        ])
        XCTAssertEqual(menu.item(withTitle: "Settings…")?.keyEquivalent, ",")
        XCTAssertEqual(menu.item(withTitle: "Quit Local Dictation")?.keyEquivalent, "q")
        XCTAssertTrue(menu.item(withTitle: "Quit Local Dictation")?.target === NSApp)
    }

    @MainActor func testEveryRowHasItsSymbolAndNoRowReservesACheckmarkColumn() throws {
        let menu = NSMenu()
        StatusMenu.populate(menu, state: .init(canPaste: true, showsHistory: true, hasPendingUpdate: true), target: nil)
        XCTAssertFalse(menu.showsStateColumn)
        XCTAssertTrue(menu.items.allSatisfy { $0.isSeparatorItem || ($0.image != nil && $0.state == .off && $0.view == nil) })
        XCTAssertNil(menu.item(withTitle: "Open at login"))
        XCTAssertFalse(menu.items.contains { $0.action == NSSelectorFromString("toggleOpenAtLogin") })
        let expected: [String: String] = [
            "Start Dictation": StatusMenu.Symbol.start, "Paste Last Text": StatusMenu.Symbol.paste,
            "History…": StatusMenu.Symbol.history, "Pause Shortcuts": StatusMenu.Symbol.pause,
            "Install Update…": StatusMenu.Symbol.update, "Settings…": StatusMenu.Symbol.settings,
            "Quit Local Dictation": StatusMenu.Symbol.quit,
        ]
        for (title, symbol) in expected {
            let image = try XCTUnwrap(menu.item(withTitle: title)?.image, title)
            let reference = try XCTUnwrap(NSImage(systemSymbolName: symbol, accessibilityDescription: nil))
            XCTAssertEqual(image.size, reference.size, title)
        }
    }

    @MainActor func testEveryRowKeepsItsSymbolVisibleOnMacOS27() throws {
        guard #available(macOS 27.0, *) else { throw XCTSkip("Menu image visibility exists from macOS 27") }
        let states: [StatusMenu.State] = [
            .init(offersEditSelection: true, canPaste: true, showsHistory: true, hasPendingUpdate: true),
            .init(recording: true, paused: true, secureInput: .init(processIdentifier: 1, applicationName: "Terminal"),
                  failure: FailureMessage.modelUnavailable),
        ]
        for state in states {
            let menu = NSMenu()
            StatusMenu.populate(menu, state: state, target: nil)
            for item in menu.items where !item.isSeparatorItem {
                XCTAssertEqual(item.value(forKey: StatusMenu.imageVisibilityKey) as? Int, StatusMenu.visibleImage, item.title)
            }
        }
    }

    @MainActor func testAFailureIsExplainedAtTheTopOfTheMenu() throws {
        let menu = NSMenu()
        StatusMenu.populate(menu, state: .init(failure: FailureMessage.submissionHeldBack), target: nil)
        let row = try XCTUnwrap(menu.items.first)
        XCTAssertEqual(row.title, StatusMenu.failureTitle)
        XCTAssertEqual(row.subtitle, "Inserted, but not sent.\nPress ⌘Return to send.")
        XCTAssertEqual(StatusMenu.wrapped("The speech model could not be loaded from this disk.", lineLength: 20),
                       "The speech model\ncould not be loaded\nfrom this disk.")
        XCTAssertFalse(row.isEnabled)
        XCTAssertTrue(menu.items[1].isSeparatorItem)
        StatusMenu.populate(menu, state: .init(), target: nil)
        XCTAssertNil(menu.item(withTitle: StatusMenu.failureTitle))
    }

    @MainActor func testRecordingSwapsToARedStopAndPauseOffersResume() throws {
        let menu = NSMenu()
        StatusMenu.populate(menu, state: .init(recording: true, paused: true), target: nil)
        let stop = try XCTUnwrap(menu.item(withTitle: "Stop Dictation"))
        XCTAssertNotNil(stop.image)
        XCTAssertFalse(try XCTUnwrap(stop.image).isTemplate)
        XCTAssertNotNil(menu.item(withTitle: "Resume Shortcuts"))
        XCTAssertNil(menu.item(withTitle: "Pause Shortcuts"))
    }

    @MainActor func testDictationKeyHintShowsOnlyWhileTheKeyWorks() throws {
        let menu = NSMenu()
        StatusMenu.populate(menu, state: .init(), target: nil)
        XCTAssertEqual(menu.items.first?.badge?.stringValue, "fn")
        XCTAssertEqual(menu.items.first?.keyEquivalent, "")
        XCTAssertNil(menu.items.first?.attributedTitle)
        StatusMenu.populate(menu, state: .init(trigger: .rightOption), target: nil)
        XCTAssertEqual(menu.items.first?.badge?.stringValue, "Right ⌥")
        // Pausing stops the key, not the menu: DictationController.toggle() ignores the pause.
        StatusMenu.populate(menu, state: .init(paused: true), target: nil)
        let start = try XCTUnwrap(menu.item(withTitle: "Start Dictation"))
        XCTAssertNil(start.badge)
        XCTAssertTrue(start.isEnabled)
    }

    @MainActor func testEditSelectionJoinsTheDictationGroupOnlyWhenAModelCanEdit() throws {
        let menu = NSMenu()
        StatusMenu.populate(menu, state: .init(canPaste: true), target: nil)
        XCTAssertNil(menu.item(withTitle: "Edit Selection"))
        let target = NSObject()
        StatusMenu.populate(menu, state: .init(offersEditSelection: true, canPaste: true, showsHistory: true), target: target)
        XCTAssertEqual(Array(outline(menu).prefix(5)), ["Start Dictation", "Edit Selection", "Paste Last Text", "History…", "—"])
        let edit = try XCTUnwrap(menu.item(withTitle: "Edit Selection"))
        XCTAssertEqual(edit.action, #selector(ApplicationDelegate.toggleEditSelection))
        XCTAssertTrue(edit.target === target)
        XCTAssertTrue(edit.isEnabled)
        XCTAssertEqual(edit.keyEquivalent, "")
        XCTAssertNil(edit.badge)
        let image = try XCTUnwrap(edit.image)
        let reference = try XCTUnwrap(NSImage(systemSymbolName: StatusMenu.Symbol.editSelection, accessibilityDescription: nil))
        XCTAssertEqual(image.size, reference.size)
        StatusMenu.populate(menu, state: .init(recording: true, offersEditSelection: true), target: target)
        XCTAssertFalse(try XCTUnwrap(menu.item(withTitle: "Edit Selection")).isEnabled)
    }

    @MainActor func testEditSelectionShowsItsShortcutAsAKeyEquivalentOrAHint() throws {
        let menu = NSMenu()
        func row(_ shortcut: RecordedShortcut, paused: Bool = false) throws -> NSMenuItem {
            StatusMenu.populate(menu, state: .init(offersEditSelection: true, editShortcut: shortcut, paused: paused), target: nil)
            return try XCTUnwrap(menu.item(withTitle: "Edit Selection"))
        }
        let chord = try row(.key(KeyChord(keyCode: 122, modifiers: [.control])))
        XCTAssertEqual(chord.keyEquivalent, String(UnicodeScalar(NSF1FunctionKey)!))
        XCTAssertEqual(chord.keyEquivalentModifierMask, [.control])
        XCTAssertNil(chord.badge)
        // Modifiers alone, and a chord with fn, cannot be key equivalents.
        let modifiers = try XCTUnwrap(ModifierChord([.function, .control]))
        XCTAssertEqual(try row(.modifiers(modifiers)).badge?.stringValue, "⌃ fn")
        XCTAssertEqual(try row(.modifiers(modifiers)).keyEquivalent, "")
        let functionChord = KeyChord(keyCode: 122, modifiers: [.function])
        XCTAssertEqual(try row(.key(functionChord)).badge?.stringValue, functionChord.displayName)
        // Like the dictation key's hint, it is shown only while the keys work.
        XCTAssertNil(try row(.modifiers(modifiers), paused: true).badge)
    }

    @MainActor func testEditSelectionIsOfferedExactlyWhenTheEditPermissionAllowsAModel() throws {
        try XCTSkipIf(IsSecureEventInputEnabled(), "Secure input forbids every edit")
        let target = InsertionTarget(processIdentifier: 4242, applicationName: "Notes", bundleIdentifier: "com.apple.Notes",
                                     focusedElement: nil, wasSecure: false)
        let openAI = try XCTUnwrap(CloudRepairProvider.openai.endpoint())
        let repairRoutes: [AIRoute] = [.off, .appleIntelligence, .model(openAI, "")]
        var offered = 0, withheld = 0
        for repairRoute in repairRoutes {
            for mode in SelectionEditMode.allCases {
                for (provider, fallback) in [(CloudRepairProvider.openai, true), (.custom, true), (.custom, false)] {
                    for restricted in [false, true] {
                        var configuration = DictationConfiguration()
                        configuration.setRoute(repairRoute, for: .repair)
                        configuration.selectionEdit.mode = mode
                        // A custom provider without a URL has nowhere to send.
                        configuration.selectionEdit.provider = provider
                        configuration.selectionEdit.offlineFallback = fallback
                        configuration.modelProcessingRestricted = restricted
                        for availability in [AppleIntelligenceAvailability.available, .preparing, .disabledInSystemSettings, .unsupported] {
                            let consent = TranscriptRepairPermission.consent(
                                for: target, configuration: configuration, purpose: .selectionEdit, availability: availability)
                            let offers = configuration.permitsSelectionEditing(availability: availability)
                            XCTAssertEqual(offers, consent != .init(), "\(repairRoute) \(mode) \(provider) \(fallback) \(restricted) \(availability)")
                            if offers { offered += 1 } else { withheld += 1 }
                        }
                    }
                }
            }
        }
        XCTAssertGreaterThan(offered, 0)
        XCTAssertGreaterThan(withheld, 0)
    }

    @MainActor func testSecureInputPutsADisabledAmberRowOnTop() throws {
        let menu = NSMenu()
        StatusMenu.populate(menu, state: .init(secureInput: .init(processIdentifier: 42, applicationName: "1Password")), target: nil)
        let blocked = try XCTUnwrap(menu.items.first)
        XCTAssertEqual(blocked.title, "Shortcuts Blocked by 1Password")
        XCTAssertFalse(blocked.isEnabled)
        XCTAssertNil(blocked.action)
        XCTAssertFalse(try XCTUnwrap(blocked.image).isTemplate)
        XCTAssertNotNil(blocked.subtitle)
        XCTAssertTrue(menu.items[1].isSeparatorItem)
        XCTAssertEqual(menu.items[2].title, "Start Dictation")
        XCTAssertTrue(menu.items[2].isEnabled)
        XCTAssertNil(menu.items[2].badge)
        for name in ["loginwindow", "", "Another app"] {
            StatusMenu.populate(menu, state: .init(secureInput: .init(processIdentifier: nil, applicationName: name)), target: nil)
            XCTAssertEqual(menu.items.first?.title, "Shortcuts Blocked by Secure Input")
        }
        StatusMenu.populate(menu, state: .init(), target: nil)
        XCTAssertEqual(menu.items.first?.title, "Start Dictation")
    }

    @MainActor func testPasteKeyEquivalentActuallyInvokesTheMenuAction() throws {
        // The menu sends its action through the application object, which no earlier test is certain to have created.
        _ = NSApplication.shared
        let target = MenuActionTarget()
        let menu = NSMenu()
        StatusMenu.populate(menu, state: .init(canPaste: true), target: target)
        let item = try XCTUnwrap(menu.item(withTitle: "Paste Last Text"))
        XCTAssertEqual(item.keyEquivalent, "v")
        XCTAssertEqual(item.keyEquivalentModifierMask, [.option, .shift])
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.option, .shift],
            timestamp: 0, windowNumber: 0, context: nil, characters: "V", charactersIgnoringModifiers: "v", isARepeat: false, keyCode: VirtualKey.letterV))
        XCTAssertTrue(menu.performKeyEquivalent(with: event))
        XCTAssertEqual(target.pasteCount, 1)
    }

    @MainActor func testConfiguredShortcutsUseNativeModifiersAndUnsupportedKeysStayEmpty() throws {
        let menu = NSMenu()
        StatusMenu.populate(menu, state: .init(pasteChord: KeyChord(keyCode: 122, modifiers: [.control]),
                                               pauseChord: KeyChord(keyCode: 9, modifiers: [.command, .shift])), target: nil)
        XCTAssertEqual(menu.item(withTitle: "Paste Last Text")?.keyEquivalent, String(UnicodeScalar(NSF1FunctionKey)!))
        XCTAssertEqual(menu.item(withTitle: "Paste Last Text")?.keyEquivalentModifierMask, [.control])
        XCTAssertEqual(menu.item(withTitle: "Pause Shortcuts")?.keyEquivalent, "v")
        XCTAssertEqual(menu.item(withTitle: "Pause Shortcuts")?.keyEquivalentModifierMask, [.command, .shift])
        for code in [VirtualKey.function, VirtualKey.rightOption, UInt16.max] {
            StatusMenu.populate(menu, state: .init(pasteChord: KeyChord(keyCode: code, modifiers: [.option])), target: nil)
            XCTAssertEqual(menu.item(withTitle: "Paste Last Text")?.keyEquivalent, "")
        }
    }
}
