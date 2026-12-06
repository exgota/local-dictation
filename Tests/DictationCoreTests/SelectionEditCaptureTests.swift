import XCTest

@testable import DictationCore

final class SelectionCopyInspectionTests: XCTestCase {
    private func editorData(emptySelection: Bool) -> Data {
        Data(#"{"version":1,"isFromEmptySelection":\#(emptySelection),"multicursorText":null,"mode":"swift"}"#.utf8)
    }

    func testVisualStudioCodeEmptySelectionCopyIsRefused() {
        let outcome = SelectionCopyInspection.inspect(changeCountBefore: 4, changeCountAfter: 5, string: "    let value = 1\n",
                                                      editorData: editorData(emptySelection: true))
        XCTAssertEqual(outcome, .emptySelectionCopy)
    }

    func testVisualStudioCodeRealSelectionIsAccepted() {
        let outcome = SelectionCopyInspection.inspect(changeCountBefore: 4, changeCountAfter: 5, string: "let value",
                                                      editorData: editorData(emptySelection: false))
        XCTAssertEqual(outcome, .selection("let value"))
    }

    func testUnchangedClipboardMeansNoSelection() {
        XCTAssertEqual(SelectionCopyInspection.inspect(changeCountBefore: 9, changeCountAfter: 9, string: "old clipboard",
                                                       editorData: nil), .clipboardUnchanged)
    }

    func testBlankOrMissingTextIsRefused() {
        XCTAssertEqual(SelectionCopyInspection.inspect(changeCountBefore: 1, changeCountAfter: 2, string: nil, editorData: nil), .noText)
        XCTAssertEqual(SelectionCopyInspection.inspect(changeCountBefore: 1, changeCountAfter: 2, string: " \n", editorData: nil), .noText)
    }

    func testUnreadableEditorDataFallsBackToTheText() {
        XCTAssertEqual(SelectionCopyInspection.inspect(changeCountBefore: 1, changeCountAfter: 2, string: "word",
                                                       editorData: Data("not json".utf8)), .selection("word"))
    }
}

final class SelectionReplacementCheckTests: XCTestCase {
    private let captured = SelectedTextSnapshot(location: 10, length: 5, text: "hello")

    func testProceedsWhenFieldAndSelectionAreUnchanged() {
        XCTAssertEqual(SelectionReplacementCheck.verdict(isSameField: true, captured: captured, current: captured), .proceed)
    }

    func testAbortsWhenFocusMoved() {
        XCTAssertEqual(SelectionReplacementCheck.verdict(isSameField: false, captured: captured, current: captured), .focusMoved)
        XCTAssertEqual(SelectionReplacementCheck.verdict(isSameField: false, captured: captured, current: nil), .focusMoved)
    }

    func testAbortsWhenSelectionMovedOrCollapsed() {
        let moved = SelectedTextSnapshot(location: 12, length: 5, text: "llo w")
        XCTAssertEqual(SelectionReplacementCheck.verdict(isSameField: true, captured: captured, current: moved), .selectionChanged)
        let collapsed = SelectedTextSnapshot(location: 15, length: 0, text: "")
        XCTAssertEqual(SelectionReplacementCheck.verdict(isSameField: true, captured: captured, current: collapsed), .selectionChanged)
        XCTAssertEqual(SelectionReplacementCheck.verdict(isSameField: true, captured: captured, current: nil), .selectionChanged)
    }

    func testAbortsWhenSelectedTextWasEditedInPlace() {
        let retyped = SelectedTextSnapshot(location: 10, length: 5, text: "HELLO")
        XCTAssertEqual(SelectionReplacementCheck.verdict(isSameField: true, captured: captured, current: retyped), .selectionChanged)
    }

    func testCopiedSelectionIsCheckedByFocusAndAnyReadableSelection() {
        let copied = SelectedTextSnapshot()
        XCTAssertEqual(SelectionReplacementCheck.verdict(isSameField: true, captured: copied, current: SelectedTextSnapshot()), .proceed)
        XCTAssertEqual(SelectionReplacementCheck.verdict(isSameField: true, captured: copied,
                                                         current: SelectedTextSnapshot(location: 3, length: 0)), .selectionChanged)
    }

    func testSnapshotReportsSelection() {
        XCTAssertTrue(SelectedTextSnapshot(location: 0, length: 3).hasSelection)
        XCTAssertTrue(SelectedTextSnapshot(text: "word").hasSelection)
        XCTAssertFalse(SelectedTextSnapshot(location: 4, length: 0, text: "").hasSelection)
        XCTAssertFalse(SelectedTextSnapshot().hasSelection)
    }
}

final class ChromiumApplicationDetectorTests: XCTestCase {
    func testRecognizesElectronAndChromiumApplications() {
        XCTAssertTrue(ChromiumApplicationDetector.isChromiumBased(bundleIdentifier: "com.microsoft.VSCode",
                                                                  frameworkNames: ["Electron Framework.framework", "Squirrel.framework"]))
        XCTAssertTrue(ChromiumApplicationDetector.isChromiumBased(bundleIdentifier: "com.google.Chrome", frameworkNames: []))
        XCTAssertTrue(ChromiumApplicationDetector.isChromiumBased(bundleIdentifier: "com.example.browser",
                                                                  frameworkNames: ["Chromium Embedded Framework.framework"]))
    }

    func testNativeEditorsGetNoCopyFallback() {
        XCTAssertFalse(ChromiumApplicationDetector.isChromiumBased(bundleIdentifier: "dev.zed.Zed", frameworkNames: []))
        XCTAssertFalse(ChromiumApplicationDetector.isChromiumBased(bundleIdentifier: "com.sublimetext.4",
                                                                   frameworkNames: ["Sparkle.framework"]))
        XCTAssertFalse(ChromiumApplicationDetector.isChromiumBased(bundleIdentifier: nil, frameworkNames: []))
    }
}

final class EditChordHotkeyTests: XCTestCase {
    private let editChord = KeyChord(keyCode: 14, modifiers: [.control, .option])
    private let editFlags = EventFlagBits.control | EventFlagBits.option

    private func machine() -> HotkeyStateMachine {
        HotkeyStateMachine(configuration: HotkeyConfiguration(
            trigger: .function, mode: .toggle, repasteChord: .defaultRepaste, pauseChord: nil, editChord: editChord))
    }

    func testEditChordRequestsEditOnKeyDownOnly() {
        var machine = machine()
        XCTAssertEqual(machine.handle(.keyDown(keyCode: 14, flags: editFlags, isRepeat: false, time: 0)), [.editRequested])
        XCTAssertEqual(machine.handle(.keyDown(keyCode: 14, flags: editFlags, isRepeat: true, time: 0.1)), [])
        XCTAssertEqual(machine.handle(.keyUp(keyCode: 14, flags: editFlags, time: 0.2)), [])
    }

    func testHeldEditChordEndsOnRelease() {
        var machine = machine()
        _ = machine.handle(.keyDown(keyCode: 14, flags: editFlags, isRepeat: false, time: 0))
        XCTAssertEqual(machine.handle(.keyUp(keyCode: 14, flags: editFlags, time: HotkeyStateMachine.editHoldDuration + 0.1)),
                       [.editHoldEnded])
    }

    func testEditChordNeedsExactModifiersAndIsInertWhilePaused() {
        var machine = machine()
        XCTAssertEqual(machine.handle(.keyDown(keyCode: 14, flags: EventFlagBits.control, isRepeat: false, time: 0)), [])
        machine.isPaused = true
        XCTAssertEqual(machine.handle(.keyDown(keyCode: 14, flags: editFlags, isRepeat: false, time: 1)), [])
    }

    func testUnassignedEditChordDoesNothing() {
        var machine = HotkeyStateMachine(configuration: HotkeyConfiguration(
            trigger: .function, mode: .toggle, repasteChord: .defaultRepaste, pauseChord: nil))
        XCTAssertEqual(machine.handle(.keyDown(keyCode: 14, flags: editFlags, isRepeat: false, time: 0)), [])
    }

    func testEventTapSwallowsEditChordUnlessPaused() {
        let state = EventTapSharedState()
        state.publish(configuration: HotkeyConfiguration(
            trigger: .function, mode: .toggle, repasteChord: nil, pauseChord: nil, editChord: editChord))
        let down = TappedKeyEvent(kind: .keyDown, keyCode: 14, flags: editFlags, isRepeat: false, time: 0)
        let up = TappedKeyEvent(kind: .keyUp, keyCode: 14, flags: editFlags, isRepeat: false, time: 0.1)
        XCTAssertTrue(state.shouldSwallow(down))
        XCTAssertTrue(state.shouldSwallow(up))
        state.publish(dictationActive: false, paused: true)
        XCTAssertFalse(state.shouldSwallow(down))
        state.publish(configuration: HotkeyConfiguration(trigger: .function, mode: .toggle, repasteChord: nil, pauseChord: nil))
        state.publish(dictationActive: false, paused: false)
        XCTAssertFalse(state.shouldSwallow(down))
    }
}

final class EditModifierChordHotkeyTests: XCTestCase {
    private let function = EventFlagBits.secondaryFunction
    private let control = EventFlagBits.control | EventFlagBits.deviceLeftControl
    private let arrow: UInt16 = 123

    private func configuration(mode: TriggerMode = .toggle) -> HotkeyConfiguration {
        .init(trigger: .function, mode: mode, repasteChord: .defaultRepaste, pauseChord: nil,
              editModifierChord: ModifierChord([.function, .control]))
    }

    func testFunctionControlTapAndHoldInBothPressAndReleaseOrders() {
        let modifiers = [(VirtualKey.function, function), (VirtualKey.control, control)]
        for pressOrder in [modifiers, modifiers.reversed()] {
            for releaseOrder in [modifiers, modifiers.reversed()] {
                for duration in [0.15, 0.5, 0.8] {
                    var machine = HotkeyStateMachine(configuration: configuration())
                    XCTAssertEqual(machine.handle(.flagsChanged(keyCode: pressOrder[0].0, flags: pressOrder[0].1, time: 0)), [])
                    XCTAssertEqual(machine.handle(.flagsChanged(keyCode: pressOrder[1].0, flags: function | control, time: 0)),
                                   [.modifierEditBegan])
                    XCTAssertEqual(machine.handle(.flagsChanged(keyCode: releaseOrder[0].0, flags: releaseOrder[1].1, time: duration)),
                                   [.modifierEditReleased(held: duration >= 0.5)])
                    XCTAssertEqual(machine.handle(.flagsChanged(keyCode: releaseOrder[1].0, flags: 0, time: duration + 0.1)), [])
                    XCTAssertEqual(machine.handle(.flagsChanged(keyCode: VirtualKey.function, flags: function, time: 2)), [])
                    XCTAssertEqual(machine.handle(.flagsChanged(keyCode: VirtualKey.function, flags: 0, time: 2.1)), [.toggle])
                }
            }
        }
    }

    func testArrowCancelsProvisionalEditAndPassesBothKeyEventsThrough() throws {
        let state = EventTapSharedState()
        state.publish(configuration: configuration())
        var machine = HotkeyStateMachine(configuration: configuration())
        for controlFirst in [false, true] {
            let first = controlFirst ? VirtualKey.control : VirtualKey.function
            let second = controlFirst ? VirtualKey.function : VirtualKey.control
            for (key, flags, expected): (UInt16, UInt64, [HotkeyAction]) in [
                (first, controlFirst ? control : function, []),
                (second, function | control, [.modifierEditBegan]),
            ] {
                let event = TappedKeyEvent(kind: .flagsChanged, keyCode: key, flags: flags, isRepeat: false, time: 0)
                XCTAssertFalse(state.shouldSwallow(event))
                XCTAssertEqual(machine.handle(try XCTUnwrap(event.hotkeyInput)), expected)
            }
            state.publish(dictationActive: true, paused: false)
            for kind in [TappedKeyEvent.Kind.keyDown, .keyUp] {
                let event = TappedKeyEvent(kind: kind, keyCode: arrow, flags: function | control, isRepeat: false, time: 0.6)
                XCTAssertFalse(state.shouldSwallow(event))
                XCTAssertEqual(machine.handle(try XCTUnwrap(event.hotkeyInput)), kind == .keyDown ? [.modifierEditCancelled] : [])
            }
            XCTAssertEqual(machine.handle(.flagsChanged(keyCode: second, flags: controlFirst ? control : function, time: 0.7)), [])
            XCTAssertEqual(machine.handle(.flagsChanged(keyCode: first, flags: 0, time: 0.8)), [])
        }
    }

    func testFnHoldIsInterruptedBeforeEditBeginsAndNeverFinishesOnRelease() {
        for mode in [TriggerMode.hold, .doubleTapLock] {
            var machine = HotkeyStateMachine(configuration: configuration(mode: mode))
            XCTAssertEqual(machine.handle(.flagsChanged(keyCode: VirtualKey.function, flags: function, time: 0)), [.holdBegan])
            XCTAssertEqual(machine.handle(.flagsChanged(keyCode: VirtualKey.control, flags: function | control, time: 0.1)),
                           [.holdInterrupted, .modifierEditBegan])
            XCTAssertEqual(machine.handle(.flagsChanged(keyCode: VirtualKey.function, flags: control, time: 0.7)),
                           [.modifierEditReleased(held: true)])
            XCTAssertEqual(machine.handle(.flagsChanged(keyCode: VirtualKey.control, flags: 0, time: 0.8)), [])
        }
    }

    func testThirdModifierCancelsWithoutRearmingOnItsRelease() {
        var machine = HotkeyStateMachine(configuration: configuration())
        let shift = EventFlagBits.shift | EventFlagBits.deviceLeftShift
        _ = machine.handle(.flagsChanged(keyCode: VirtualKey.function, flags: function, time: 0))
        XCTAssertEqual(machine.handle(.flagsChanged(keyCode: VirtualKey.control, flags: function | control, time: 0.1)), [.modifierEditBegan])
        XCTAssertEqual(machine.handle(.flagsChanged(keyCode: VirtualKey.shift, flags: function | control | shift, time: 0.2)),
                       [.modifierEditCancelled])
        XCTAssertEqual(machine.handle(.flagsChanged(keyCode: VirtualKey.shift, flags: function | control, time: 0.3)), [])
        XCTAssertEqual(machine.handle(.flagsChanged(keyCode: VirtualKey.control, flags: function, time: 0.4)), [])
        XCTAssertEqual(machine.handle(.flagsChanged(keyCode: VirtualKey.function, flags: 0, time: 0.5)), [])
    }
}
