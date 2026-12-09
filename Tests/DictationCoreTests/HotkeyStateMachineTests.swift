import XCTest

@testable import DictationCore

/// Drives the state machine with synthetic flagsChanged and key events, as the event tap would deliver them.
final class HotkeyStateMachineTests: XCTestCase {
    private let functionDown = EventFlagBits.secondaryFunction
    private let rightOptionDown = EventFlagBits.option | 0x40
    private let leftOptionDown = EventFlagBits.option | 0x20
    private let leftCommandDown = EventFlagBits.command | 0x08

    private func machine(_ mode: TriggerMode, trigger: TriggerKey = .function) -> HotkeyStateMachine {
        HotkeyStateMachine(
            configuration: HotkeyConfiguration(
                trigger: trigger, mode: mode, repasteChord: .defaultRepaste,
                pauseChord: KeyChord(keyCode: 35, modifiers: [.option, .shift])))
    }

    private func fn(_ down: Bool, at time: TimeInterval, extra: UInt64 = 0) -> HotkeyInput {
        .flagsChanged(keyCode: VirtualKey.function, flags: (down ? functionDown : 0) | extra, time: time)
    }

    private func key(_ keyCode: UInt16, at time: TimeInterval, flags: UInt64 = 0, isRepeat: Bool = false) -> HotkeyInput {
        .keyDown(keyCode: keyCode, flags: flags, isRepeat: isRepeat, time: time)
    }

    // MARK: Toggle

    func testToggleFiresOnCleanRelease() {
        var machine = machine(.toggle)
        XCTAssertEqual(machine.handle(fn(true, at: 0)), [])
        XCTAssertEqual(machine.handle(fn(false, at: 0.1)), [.toggle])
        XCTAssertEqual(machine.handle(fn(true, at: 2)), [])
        XCTAssertEqual(machine.handle(fn(false, at: 2.1)), [.toggle])
    }

    func testToggleIgnoresFunctionKeyChord() {
        var machine = machine(.toggle)
        _ = machine.handle(fn(true, at: 0))
        XCTAssertEqual(machine.handle(key(123, at: 0.1, flags: functionDown)), [])
        XCTAssertEqual(machine.handle(fn(false, at: 0.2)), [])
    }

    func testToggleIgnoresPressWithModifierAlreadyHeld() {
        var machine = machine(.toggle)
        _ = machine.handle(.flagsChanged(keyCode: VirtualKey.command, flags: leftCommandDown, time: 0))
        _ = machine.handle(fn(true, at: 0.1, extra: leftCommandDown))
        XCTAssertEqual(machine.handle(fn(false, at: 0.2, extra: leftCommandDown)), [])
    }

    func testToggleIgnoresModifierAddedDuringPress() {
        var machine = machine(.toggle)
        _ = machine.handle(fn(true, at: 0))
        _ = machine.handle(.flagsChanged(keyCode: VirtualKey.shift, flags: functionDown | EventFlagBits.shift | 0x02, time: 0.1))
        XCTAssertEqual(machine.handle(fn(false, at: 0.2, extra: EventFlagBits.shift | 0x02)), [])
    }

    // MARK: Hold

    func testHoldBeginsOnPressAndEndsOnRelease() {
        var machine = machine(.hold)
        XCTAssertEqual(machine.handle(fn(true, at: 0)), [.holdBegan])
        XCTAssertEqual(machine.handle(fn(false, at: 3)), [.holdEnded])
    }

    func testHoldInterruptedByKey() {
        var machine = machine(.hold)
        _ = machine.handle(fn(true, at: 0))
        XCTAssertEqual(machine.handle(key(0, at: 0.5, flags: functionDown)), [.holdInterrupted])
        XCTAssertEqual(machine.handle(fn(false, at: 1)), [])
    }

    func testHoldShortTapStillReportsEndForControllerToDiscard() {
        var machine = machine(.hold)
        XCTAssertEqual(machine.handle(fn(true, at: 0)), [.holdBegan])
        XCTAssertEqual(machine.handle(fn(false, at: 0.05)), [.holdEnded])
    }

    func testHoldNotStartedWhileOtherModifierHeld() {
        var machine = machine(.hold)
        _ = machine.handle(.flagsChanged(keyCode: VirtualKey.option, flags: leftOptionDown, time: 0))
        XCTAssertEqual(machine.handle(fn(true, at: 0.1, extra: leftOptionDown)), [])
        XCTAssertEqual(machine.handle(fn(false, at: 1, extra: leftOptionDown)), [])
    }

    func testRightOptionDoesNotReactToLeftOption() {
        var machine = machine(.hold, trigger: .rightOption)
        XCTAssertEqual(machine.handle(.flagsChanged(keyCode: VirtualKey.option, flags: leftOptionDown, time: 0)), [])
        XCTAssertEqual(machine.handle(.flagsChanged(keyCode: VirtualKey.option, flags: 0, time: 0.2)), [])
        XCTAssertEqual(machine.handle(.flagsChanged(keyCode: VirtualKey.rightOption, flags: rightOptionDown, time: 1)), [.holdBegan])
        XCTAssertEqual(machine.handle(.flagsChanged(keyCode: VirtualKey.rightOption, flags: 0, time: 2)), [.holdEnded])
    }

    // MARK: Double-tap lock

    func testDoubleTapLocksAndNextTapEnds() {
        var machine = machine(.doubleTapLock)
        XCTAssertEqual(machine.handle(fn(true, at: 0)), [.holdBegan])
        XCTAssertEqual(machine.handle(fn(false, at: 0.1)), [.scheduleDeadline(0.1 + HotkeyStateMachine.doubleTapInterval)])
        XCTAssertEqual(machine.handle(fn(true, at: 0.3)), [.lockBegan])
        XCTAssertEqual(machine.handle(fn(false, at: 0.4)), [])
        XCTAssertEqual(machine.handle(.deadlineElapsed(time: 0.5)), [])
        XCTAssertEqual(machine.handle(fn(true, at: 20)), [])
        XCTAssertEqual(machine.handle(fn(false, at: 20.1)), [.lockEnded])
    }

    func testSingleTapEndsAtDeadline() {
        var machine = machine(.doubleTapLock)
        _ = machine.handle(fn(true, at: 0))
        _ = machine.handle(fn(false, at: 0.1))
        XCTAssertEqual(machine.handle(.deadlineElapsed(time: 0.2)), [])
        XCTAssertEqual(machine.handle(.deadlineElapsed(time: 0.45)), [.holdEnded])
    }

    func testSecondTapAfterDeadlineIsANewHold() {
        var machine = machine(.doubleTapLock)
        _ = machine.handle(fn(true, at: 0))
        _ = machine.handle(fn(false, at: 0.1))
        XCTAssertEqual(machine.handle(.deadlineElapsed(time: 0.5)), [.holdEnded])
        XCTAssertEqual(machine.handle(fn(true, at: 0.6)), [.holdBegan])
    }

    func testLongPressInDoubleTapModeIsAHold() {
        var machine = machine(.doubleTapLock)
        _ = machine.handle(fn(true, at: 0))
        XCTAssertEqual(machine.handle(fn(false, at: 2)), [.holdEnded])
    }

    func testTypingBetweenTapsCancelsDoubleTap() {
        var machine = machine(.doubleTapLock)
        _ = machine.handle(fn(true, at: 0))
        _ = machine.handle(fn(false, at: 0.1))
        XCTAssertEqual(machine.handle(key(0, at: 0.2)), [.holdEnded])
        XCTAssertEqual(machine.handle(.deadlineElapsed(time: 0.5)), [])
    }

    func testChordWhileLockedDoesNotEndLock() {
        var machine = machine(.doubleTapLock)
        _ = machine.handle(fn(true, at: 0))
        _ = machine.handle(fn(false, at: 0.1))
        _ = machine.handle(fn(true, at: 0.2))
        _ = machine.handle(fn(false, at: 0.3))
        _ = machine.handle(fn(true, at: 5))
        _ = machine.handle(key(123, at: 5.1, flags: functionDown))
        XCTAssertEqual(machine.handle(fn(false, at: 5.2)), [])
        XCTAssertEqual(machine.handle(fn(true, at: 8)), [])
        XCTAssertEqual(machine.handle(fn(false, at: 8.1)), [.lockEnded])
    }

    // MARK: Key triggers, Escape, chords, pause

    func testFunctionKeyTriggerHold() {
        let f13 = KeyChord(keyCode: 105, modifiers: [])
        var machine = machine(.hold, trigger: .key(f13))
        XCTAssertEqual(machine.handle(key(105, at: 0, flags: functionDown)), [.holdBegan])
        XCTAssertEqual(machine.handle(key(105, at: 0.5, flags: functionDown, isRepeat: true)), [])
        XCTAssertEqual(machine.handle(.keyUp(keyCode: 105, flags: 0, time: 2)), [.holdEnded])
    }

    func testKeyTriggerRequiresExactModifiers() {
        let chord = KeyChord(keyCode: 105, modifiers: [.command])
        var machine = machine(.toggle, trigger: .key(chord))
        _ = machine.handle(key(105, at: 0))
        XCTAssertEqual(machine.handle(.keyUp(keyCode: 105, flags: 0, time: 0.1)), [])
        _ = machine.handle(key(105, at: 1, flags: EventFlagBits.command))
        XCTAssertEqual(machine.handle(.keyUp(keyCode: 105, flags: EventFlagBits.command, time: 1.1)), [.toggle])
    }

    func testEscapeReported() {
        var machine = machine(.toggle)
        XCTAssertEqual(machine.handle(key(VirtualKey.escape, at: 0)), [.escapePressed])
        XCTAssertEqual(machine.handle(key(VirtualKey.escape, at: 0.1, isRepeat: true)), [])
    }

    func testEscapeDuringHoldInterruptsThenReportsEscape() {
        var machine = machine(.hold)
        _ = machine.handle(fn(true, at: 0))
        XCTAssertEqual(machine.handle(key(VirtualKey.escape, at: 1, flags: functionDown)), [.holdInterrupted, .escapePressed])
    }

    func testRepasteChord() {
        var machine = machine(.toggle)
        XCTAssertEqual(machine.handle(key(VirtualKey.letterV, at: 0, flags: EventFlagBits.option | EventFlagBits.shift)), [.repasteRequested])
        XCTAssertEqual(machine.handle(key(VirtualKey.letterV, at: 1, flags: EventFlagBits.option)), [])
    }

    func testPauseSuppressesTriggerButNotPauseChordOrEscape() {
        var machine = machine(.toggle)
        XCTAssertEqual(machine.handle(key(35, at: 0, flags: EventFlagBits.option | EventFlagBits.shift)), [.pauseToggled])
        machine.isPaused = true
        _ = machine.handle(fn(true, at: 1))
        XCTAssertEqual(machine.handle(fn(false, at: 1.1)), [])
        XCTAssertEqual(machine.handle(key(VirtualKey.letterV, at: 2, flags: EventFlagBits.option | EventFlagBits.shift)), [])
        XCTAssertEqual(machine.handle(key(VirtualKey.escape, at: 3)), [.escapePressed])
        XCTAssertEqual(machine.handle(key(35, at: 4, flags: EventFlagBits.option | EventFlagBits.shift)), [.pauseToggled])
    }

    func testResetSessionForgetsHold() {
        var machine = machine(.hold)
        _ = machine.handle(fn(true, at: 0))
        machine.resetSession()
        XCTAssertEqual(machine.handle(fn(false, at: 1)), [])
    }

    func testInterruptedPressDoesNotCarryCleanlinessOrTimingIntoNextPress() {
        var machine = machine(.doubleTapLock)
        XCTAssertEqual(machine.handle(fn(true, at: 0)), [.holdBegan])
        XCTAssertEqual(machine.handle(key(123, at: 1, flags: functionDown)), [.holdInterrupted])
        XCTAssertEqual(machine.handle(fn(false, at: 2)), [])
        XCTAssertEqual(machine.handle(fn(true, at: 3)), [.holdBegan])
        let releaseTime = 3.1
        XCTAssertEqual(machine.handle(fn(false, at: releaseTime)), [.scheduleDeadline(releaseTime + HotkeyStateMachine.doubleTapInterval)])
    }

    func testDuplicateKeyReleaseDoesNotReuseCompletedPress() {
        var machine = machine(.doubleTapLock, trigger: .key(KeyChord(keyCode: 105, modifiers: [])))
        XCTAssertEqual(machine.handle(key(105, at: 0)), [.holdBegan])
        let releaseTime = 0.1
        let deadline = releaseTime + HotkeyStateMachine.doubleTapInterval
        XCTAssertEqual(machine.handle(.keyUp(keyCode: 105, flags: 0, time: releaseTime)), [.scheduleDeadline(deadline)])
        XCTAssertEqual(machine.handle(.keyUp(keyCode: 105, flags: 0, time: 0.2)), [])
        XCTAssertEqual(machine.handle(.deadlineElapsed(time: deadline)), [.holdEnded])
    }

    func testChangingTriggerDiscardsPreviousPress() {
        var machine = machine(.doubleTapLock, trigger: .key(KeyChord(keyCode: 105, modifiers: [])))
        XCTAssertEqual(machine.handle(key(105, at: 0)), [.holdBegan])
        machine.configuration.trigger = .function
        XCTAssertEqual(machine.handle(.keyUp(keyCode: 105, flags: 0, time: 0.1)), [])
        XCTAssertEqual(machine.handle(fn(true, at: 0.2)), [.holdBegan])
        let releaseTime = 0.3
        XCTAssertEqual(machine.handle(fn(false, at: releaseTime)), [.scheduleDeadline(releaseTime + HotkeyStateMachine.doubleTapInterval)])
    }

    func testResetSessionPreservesHeldTriggerUntilRelease() {
        var machine = machine(.hold)
        XCTAssertEqual(machine.handle(fn(true, at: 0)), [.holdBegan])
        machine.resetSession()
        XCTAssertEqual(machine.handle(fn(true, at: 1)), [])
        XCTAssertEqual(machine.handle(fn(false, at: 2)), [])
        XCTAssertEqual(machine.handle(fn(true, at: 3)), [.holdBegan])
        XCTAssertEqual(machine.handle(fn(false, at: 4)), [.holdEnded])
    }
}

extension HotkeyStateMachineTests {
    private func machineWithMouseButton(_ mode: TriggerMode) -> HotkeyStateMachine {
        HotkeyStateMachine(
            configuration: HotkeyConfiguration(
                trigger: .function, mode: mode, repasteChord: .defaultRepaste, pauseChord: nil,
                additionalTrigger: .mouseButtonTrigger))
    }

    func testAdditionalTriggerHoldsLikeTheConfiguredTrigger() {
        var machine = machineWithMouseButton(.hold)
        let f18 = KeyChord.mouseButtonTrigger.keyCode
        XCTAssertEqual(machine.handle(.keyDown(keyCode: f18, flags: 0, isRepeat: false, time: 0)), [.holdBegan])
        XCTAssertEqual(machine.handle(.keyDown(keyCode: f18, flags: 0, isRepeat: true, time: 0.5)), [])
        XCTAssertEqual(machine.handle(.keyUp(keyCode: f18, flags: 0, time: 1)), [.holdEnded])
        // The configured Fn trigger still works alongside it.
        XCTAssertEqual(machine.handle(.flagsChanged(keyCode: VirtualKey.function, flags: EventFlagBits.secondaryFunction, time: 2)), [.holdBegan])
        XCTAssertEqual(machine.handle(.flagsChanged(keyCode: VirtualKey.function, flags: 0, time: 3)), [.holdEnded])
    }

    func testAdditionalTriggerTogglesOnRelease() {
        var machine = machineWithMouseButton(.toggle)
        let f18 = KeyChord.mouseButtonTrigger.keyCode
        XCTAssertEqual(machine.handle(.keyDown(keyCode: f18, flags: 0, isRepeat: false, time: 0)), [])
        XCTAssertEqual(machine.handle(.keyUp(keyCode: f18, flags: 0, time: 0.1)), [.toggle])
    }
}

final class EventTapSharedStateTests: XCTestCase {
    private func event(_ kind: TappedKeyEvent.Kind, _ keyCode: UInt16, flags: UInt64 = 0, isRepeat: Bool = false) -> TappedKeyEvent {
        TappedKeyEvent(kind: kind, keyCode: keyCode, flags: flags, isRepeat: isRepeat, time: 0)
    }

    private func state(trigger: TriggerKey = .function) -> EventTapSharedState {
        let state = EventTapSharedState()
        state.publish(configuration: HotkeyConfiguration(trigger: trigger, mode: .toggle, repasteChord: .defaultRepaste, pauseChord: nil))
        return state
    }

    func testCommandReturnCapturesOnePressOnlyDuringNormalRecording() {
        let state = state()
        var configuration = HotkeyConfiguration(trigger: .function, mode: .toggle, repasteChord: nil, pauseChord: nil)
        var machine = HotkeyStateMachine(configuration: configuration)
        let key = VirtualKey.carriageReturn
        let flags = EventFlagBits.command
        func down() -> TappedKeyEvent { event(.keyDown, key, flags: flags) }

        state.publish(dictationActive: true, paused: false, normalRecording: true)
        XCTAssertFalse(state.shouldSwallow(down())) // setting off
        configuration.stopAndSubmitOnCommandReturn = true
        state.publish(configuration: configuration)
        for (active, recording, paused, suspended) in [(false, false, false, false), (true, false, false, false),
                                                       (true, true, true, false), (true, true, false, true)] {
            state.publish(dictationActive: active, paused: paused, suspended: suspended, normalRecording: recording)
            var passed = down()
            XCTAssertFalse(state.classify(&passed))
            XCTAssertFalse(passed.capturedSubmission)
            XCTAssertFalse(state.shouldSwallow(event(.keyUp, key)))
        }
        state.publish(dictationActive: true, paused: false, normalRecording: true)
        for modifier in [EventFlagBits.option, EventFlagBits.control, EventFlagBits.shift] {
            XCTAssertFalse(state.shouldSwallow(event(.keyDown, key, flags: flags | modifier)))
        }
        XCTAssertFalse(state.shouldSwallow(event(.keyDown, VirtualKey.keypadEnter, flags: flags)))
        var first = down()
        XCTAssertTrue(state.classify(&first))
        XCTAssertEqual(machine.handle(first.hotkeyInput!), [.stopAndSubmit(chord: .commandReturn)])
        state.publish(dictationActive: false, paused: false)
        var repeated = event(.keyDown, key, flags: flags, isRepeat: true)
        XCTAssertTrue(state.classify(&repeated))
        XCTAssertFalse(repeated.capturedSubmission)
        XCTAssertTrue(state.shouldSwallow(event(.keyUp, key)))
        XCTAssertFalse(state.shouldSwallow(down()))
    }

    func testCommandWhileHoldingCanSubmitButOtherChordsStillInterrupt() {
        let trigger = KeyChord.mouseButtonTrigger
        let configuration = HotkeyConfiguration(trigger: .key(trigger), mode: .hold, repasteChord: nil,
                                                 pauseChord: nil, stopAndSubmitOnCommandReturn: true)
        var machine = HotkeyStateMachine(configuration: configuration)
        let press = HotkeyInput.keyDown(keyCode: trigger.keyCode, flags: 0, isRepeat: false, time: 0)
        let command = HotkeyInput.flagsChanged(keyCode: VirtualKey.command, flags: EventFlagBits.command | 8, time: 1)
        XCTAssertEqual(machine.handle(press), [.holdBegan])
        XCTAssertEqual(machine.handle(command), [])
        var interrupted = machine
        XCTAssertEqual(interrupted.handle(.keyDown(keyCode: 8, flags: EventFlagBits.command, isRepeat: false, time: 2)), [.holdInterrupted])
        XCTAssertEqual(machine.handle(.stopAndSubmit), [.stopAndSubmit(chord: .commandReturn)])
        XCTAssertEqual(machine.handle(.keyUp(keyCode: trigger.keyCode, flags: 0, time: 3)), [])
    }

    func testCommandReturnIsHeldWhileADictationIsOnItsWay() {
        let state = EventTapSharedState()
        var configuration = HotkeyConfiguration(trigger: .function, mode: .toggle, repasteChord: nil, pauseChord: nil)
        let down = event(.keyDown, VirtualKey.carriageReturn, flags: EventFlagBits.command)
        let up = event(.keyUp, VirtualKey.carriageReturn)
        state.publish(configuration: configuration)
        state.publish(dictationActive: true, paused: false, holdsSubmission: true)
        XCTAssertFalse(state.shouldSwallow(down), "Stop and send is off")
        configuration.stopAndSubmitOnCommandReturn = true
        state.publish(configuration: configuration)
        // Every press is kept from the application; the controller attaches one send.
        for _ in 0..<2 {
            var held = down
            XCTAssertTrue(state.classify(&held))
            XCTAssertTrue(held.capturedSubmission)
            XCTAssertTrue(state.shouldSwallow(up))
        }
        for (paused, suspended, holds) in [(true, false, true), (false, true, true), (false, false, false)] {
            state.publish(dictationActive: true, paused: paused, suspended: suspended, holdsSubmission: holds)
            XCTAssertFalse(state.shouldSwallow(down))
            XCTAssertFalse(state.shouldSwallow(up))
        }
    }

    func testHoldingRightOptionToTalkIsNotPartOfCommandReturn() {
        let rightOption: UInt64 = EventFlagBits.option | 0x40
        let leftOption: UInt64 = EventFlagBits.option | 0x20
        let command: UInt64 = EventFlagBits.command | 0x08
        func captures(_ flags: UInt64, mode: TriggerMode, trigger: TriggerKey = .rightOption) -> Bool {
            let state = EventTapSharedState()
            state.publish(configuration: HotkeyConfiguration(trigger: trigger, mode: mode, repasteChord: nil, pauseChord: nil,
                                                             stopAndSubmitOnCommandReturn: true))
            state.publish(dictationActive: true, paused: false, normalRecording: true)
            return state.shouldSwallow(event(.keyDown, VirtualKey.carriageReturn, flags: flags))
        }
        for mode in [TriggerMode.hold, .doubleTapLock] {
            XCTAssertTrue(captures(command | rightOption, mode: mode))
            XCTAssertTrue(captures(command, mode: mode))
            XCTAssertFalse(captures(command | leftOption, mode: mode))
            XCTAssertFalse(captures(command | rightOption | leftOption, mode: mode))
            XCTAssertFalse(captures(command | rightOption | EventFlagBits.shift, mode: mode))
            XCTAssertFalse(captures(rightOption, mode: mode))
        }
        XCTAssertFalse(captures(command | rightOption, mode: .toggle), "Nothing is held to talk in toggle mode")
        XCTAssertFalse(captures(command | rightOption, mode: .hold, trigger: .function))

        var machine = HotkeyStateMachine(configuration: HotkeyConfiguration(
            trigger: .rightOption, mode: .hold, repasteChord: nil, pauseChord: nil, stopAndSubmitOnCommandReturn: true))
        XCTAssertEqual(machine.handle(.flagsChanged(keyCode: VirtualKey.rightOption, flags: rightOption, time: 0)), [.holdBegan])
        XCTAssertEqual(machine.handle(.flagsChanged(keyCode: VirtualKey.command, flags: rightOption | command, time: 1)), [])
        XCTAssertEqual(machine.handle(.stopAndSubmit), [.stopAndSubmit(chord: .commandReturn)])
        XCTAssertEqual(machine.handle(.flagsChanged(keyCode: VirtualKey.rightOption, flags: command, time: 2)), [])
    }

    func testEscapeSwallowedOnlyWhileActive() {
        let state = state()
        XCTAssertFalse(state.shouldSwallow(event(.keyDown, VirtualKey.escape)))
        XCTAssertFalse(state.shouldSwallow(event(.keyUp, VirtualKey.escape)))
        state.publish(dictationActive: true, paused: false)
        let previousEscape = state.escapeGeneration
        XCTAssertTrue(state.shouldSwallow(event(.keyDown, VirtualKey.escape)))
        XCTAssertNotEqual(state.escapeGeneration, previousEscape)
        state.publish(dictationActive: false, paused: false)
        // The key-up of a swallowed key-down is swallowed even after the dictation ended.
        XCTAssertTrue(state.shouldSwallow(event(.keyUp, VirtualKey.escape)))
        XCTAssertFalse(state.shouldSwallow(event(.keyUp, VirtualKey.escape)))
    }

    func testAdditionalTriggerSwallowedWithKeyUp() {
        let state = EventTapSharedState()
        state.publish(configuration: HotkeyConfiguration(
            trigger: .function, mode: .toggle, repasteChord: .defaultRepaste, pauseChord: nil,
            additionalTrigger: .mouseButtonTrigger))
        let f18 = KeyChord.mouseButtonTrigger.keyCode
        XCTAssertTrue(state.shouldSwallow(event(.keyDown, f18)))
        XCTAssertTrue(state.shouldSwallow(event(.keyUp, f18)))
        state.publish(dictationActive: false, paused: true)
        XCTAssertFalse(state.shouldSwallow(event(.keyDown, f18)))
    }

    func testKeyTriggerSwallowedWithRepeatsAndKeyUp() {
        let state = state(trigger: .key(KeyChord(keyCode: 105, modifiers: [])))
        XCTAssertTrue(state.shouldSwallow(event(.keyDown, 105)))
        XCTAssertTrue(state.shouldSwallow(event(.keyDown, 105, isRepeat: true)))
        XCTAssertTrue(state.shouldSwallow(event(.keyUp, 105)))
        XCTAssertFalse(state.shouldSwallow(event(.keyDown, 106)))
    }

    func testModifiersNeverSwallowed() {
        let state = state()
        state.publish(dictationActive: true, paused: false)
        XCTAssertFalse(state.shouldSwallow(event(.flagsChanged, VirtualKey.function, flags: EventFlagBits.secondaryFunction)))
    }

    func testRepasteSwallowedUnlessPaused() {
        let state = state()
        let flags = EventFlagBits.option | EventFlagBits.shift
        XCTAssertTrue(state.shouldSwallow(event(.keyDown, VirtualKey.letterV, flags: flags)))
        XCTAssertTrue(state.shouldSwallow(event(.keyUp, VirtualKey.letterV, flags: flags)))
        state.publish(dictationActive: false, paused: true)
        XCTAssertFalse(state.shouldSwallow(event(.keyDown, VirtualKey.letterV, flags: flags)))
        XCTAssertFalse(state.shouldSwallow(event(.keyDown, VirtualKey.letterV)))
    }

    func testQueueIsFirstInFirstOutAndDropsWhenFull() {
        let queue = TappedKeyEventQueue(capacity: 4)
        for keyCode in 0..<3 { XCTAssertTrue(queue.push(event(.keyDown, UInt16(keyCode)))) }
        XCTAssertFalse(queue.push(event(.keyDown, 9)))
        XCTAssertEqual(queue.dropped, 1)
        XCTAssertEqual(queue.pop()?.keyCode, 0)
        XCTAssertEqual(queue.pop()?.keyCode, 1)
        XCTAssertTrue(queue.push(event(.keyDown, 7)))
        XCTAssertEqual(queue.pop()?.keyCode, 2)
        XCTAssertEqual(queue.pop()?.keyCode, 7)
        XCTAssertNil(queue.pop())
    }
}
