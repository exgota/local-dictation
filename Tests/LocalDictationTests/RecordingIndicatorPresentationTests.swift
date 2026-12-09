import AppKit
import DictationCore
import XCTest
@testable import LocalDictation

/// The indicator controller's mapping of dictation events onto states, driven offscreen at 1/120 s.
@MainActor final class RecordingIndicatorPresentationTests: XCTestCase {
    private let step = 1.0 / 120

    private func makeDisplay() -> HeadsUpDisplayController {
        let display = HeadsUpDisplayController(observesPasteEvents: false, displaysPanel: false)
        display.reduceMotionOverride = false
        return display
    }

    private func advance(_ display: HeadsUpDisplayController, seconds: Double) {
        for _ in 0..<Int((seconds / step).rounded()) { display.advance(by: step) }
    }

    private var screen: NSScreen { NSScreen.screens[0] }

    func testEveryMissMapsToItsStateAndKeepsItsAnnouncement() {
        let expected: [DictationMiss: RecordingIndicatorModel.State] = [
            .focusMoved: .copied, .noTextField: .copied, .unconfirmed: .copied, .modelUnavailable: .copied,
            .microphoneDisconnected: .copied, .clipboardChanged: .clipboardNewer, .secureField: .passwordRefused,
            .deliveryTimedOut: .deliveryTimedOut, .transcriptionTimedOut: .transcriptionTimedOut,
        ]
        for reason in DictationMiss.allCases {
            XCTAssertEqual(HeadsUpDisplayController.state(for: reason), expected[reason], "\(reason)")
            let display = makeDisplay()
            display.showPark(reason: reason, clipboardChangeCount: 1, pasteShortcut: "⌥⇧V")
            XCTAssertEqual(display.state, expected[reason])
            XCTAssertTrue(display.isParked)
        }
        // The unconfirmed cause keeps its warning to check before pasting.
        XCTAssertTrue(DictationMiss.unconfirmed.announcement(pasteShortcut: nil).contains("Check before pressing Command V"))
    }

    func testWordsSayOnlyWhatToDo() {
        func texts(_ reason: DictationMiss, _ shortcut: String?) -> [String]? {
            HeadsUpDisplayController.label(for: reason, pasteShortcut: shortcut)?.parts.map(\.text)
        }
        XCTAssertEqual(texts(.focusMoved, "⌥⇧V"), ["⌘V"])
        XCTAssertEqual(texts(.clipboardChanged, "⌥⇧V"), ["⌥⇧V"])
        XCTAssertEqual(HeadsUpDisplayController.label(for: .clipboardChanged, pasteShortcut: "⌥⇧V")?.parts.first?.kind, .key)
        // A cleared shortcut shows the command's name in words.
        XCTAssertEqual(texts(.clipboardChanged, nil), ["Paste Last Text"])
        XCTAssertEqual(HeadsUpDisplayController.label(for: .clipboardChanged, pasteShortcut: nil)?.parts.first?.kind, .text)
        XCTAssertNil(texts(.secureField, nil))
        XCTAssertEqual(texts(.deliveryTimedOut, nil), ["Check what got typed"])
        XCTAssertEqual(texts(.transcriptionTimedOut, nil), ["Say it again"])
    }

    func testMatchingCommandPasteShowsPastedButNewerClipboardDoesNot() {
        let display = makeDisplay()
        display.showPark(reason: .focusMoved, clipboardChangeCount: 42, pasteShortcut: nil)
        advance(display, seconds: 1)
        display.observePaste(clipboardChangeCount: 43)
        XCTAssertEqual(display.state, .copied)
        display.observePaste(clipboardChangeCount: 42)
        XCTAssertEqual(display.state, .pasted)
        advance(display, seconds: 1.25)
        XCTAssertEqual(display.state, .hidden)
        XCTAssertFalse(display.isParked)
    }

    func testCopiedHoldsWhileHoveredAndOthersKeepTheirTimes() {
        let display = makeDisplay()
        display.showPark(reason: .focusMoved, clipboardChangeCount: 1, pasteShortcut: nil)
        advance(display, seconds: 4.9)
        XCTAssertEqual(display.state, .copied)
        advance(display, seconds: 0.2)
        XCTAssertEqual(display.state, .hidden)
        for (reason, seconds) in [(DictationMiss.clipboardChanged, 2.72), (.secureField, 1.57), (.deliveryTimedOut, 5),
                                  (.transcriptionTimedOut, 5)] {
            let display = makeDisplay()
            display.showPark(reason: reason, clipboardChangeCount: nil, pasteShortcut: nil)
            advance(display, seconds: seconds - 0.05)
            XCTAssertTrue(display.isParked, "\(reason)")
            advance(display, seconds: 0.1)
            XCTAssertFalse(display.isParked, "\(reason)")
        }
    }

    func testPasswordRefusalIsNotReleasedByAPaste() {
        let display = makeDisplay()
        display.showPark(reason: .secureField, clipboardChangeCount: nil, pasteShortcut: nil)
        display.releasePark()
        XCTAssertEqual(display.state, .passwordRefused)
    }

    func testPasteLastTextReleasesClipboardNewer() async {
        let target = InsertionTarget(processIdentifier: getpid(), applicationName: "Test target",
                                     bundleIdentifier: nil, focusedElement: nil)
        for outcome in [InjectionOutcome.inserted(.accessibilityInsertion), .inserted(.paste), .noEditableFocus, .targetChanged] {
            let display = makeDisplay()
            display.showPark(reason: .clipboardChanged, clipboardChangeCount: nil, pasteShortcut: nil)
            _ = await LastTranscriptPaste.perform(text: "test dictation", target: target, insert: { _, _ in outcome },
                copy: { _ in false }, onInserted: { display.releasePark() }, log: { _ in })
            if case .inserted = outcome { XCTAssertEqual(display.state, .pasted) }
            else { XCTAssertEqual(display.state, .clipboardNewer) }
        }
    }

    func testAMissWaitsForTheRecordingToStop() {
        let display = makeDisplay()
        display.showListening(on: screen)
        advance(display, seconds: 0.5)
        display.showPark(reason: .noTextField, clipboardChangeCount: 1, pasteShortcut: nil)
        XCTAssertEqual(display.state, .listening)
        XCTAssertFalse(display.isParked)
        display.showStopped()
        display.advance(by: step)
        XCTAssertEqual(display.state, .copied)
    }

    func testANewRecordingReplacesAMiss() {
        let display = makeDisplay()
        display.showPark(reason: .focusMoved, clipboardChangeCount: 1, pasteShortcut: nil)
        advance(display, seconds: 1)
        display.showListening(on: screen)
        XCTAssertEqual(display.state, .appearing)
        advance(display, seconds: 0.2)
        XCTAssertEqual(display.state, .listening)
    }

    func testEscapeDismissesAMissAndHideLeavesItAlone() {
        let display = makeDisplay()
        display.showPark(reason: .focusMoved, clipboardChangeCount: 1, pasteShortcut: nil)
        display.hide()
        XCTAssertEqual(display.state, .copied)
        display.dismissPark()
        XCTAssertEqual(display.state, .hidden)
    }

    func testStopAndCancelFinishTheirOwnTimeWhatEverDeliveryAsks() {
        for cancel in [false, true] {
            let display = makeDisplay()
            display.showListening(on: screen)
            advance(display, seconds: 0.5)
            if cancel { display.showCancelled() } else { display.showStopped() }
            display.hide()
            XCTAssertEqual(display.state, cancel ? .cancelled : .stopped)
            advance(display, seconds: 0.23)
            XCTAssertNotNil(display.model.frame())
            advance(display, seconds: 0.02)
            XCTAssertEqual(display.state, .hidden)
            XCTAssertNil(display.model.frame())
        }
    }

    func testWorkRipplesFromTheStopUntilTheTextIsTyped() {
        let display = makeDisplay()
        display.showListening(on: screen)
        advance(display, seconds: 0.5)
        display.showWorking(.polishing)
        XCTAssertEqual(display.state, .polishing)
        // Repeated updates do not restart it.
        advance(display, seconds: 0.3)
        let age = display.model.age
        display.showWorking(.polishing)
        XCTAssertEqual(display.model.age, age)
        display.hide()
        XCTAssertEqual(display.state, .hidden)
        advance(display, seconds: 0.13)
        XCTAssertNil(display.model.frame())
    }

    func testEditRecordingShowsTheInstructionAndThenEditing() {
        let display = makeDisplay()
        display.showListening(on: screen, instruction: true)
        advance(display, seconds: 0.5)
        XCTAssertEqual(display.state, .instruction)
        display.showWorking(.editing)
        XCTAssertEqual(display.state, .editing)
    }

    func testSilentMicrophoneAndBack() {
        let display = makeDisplay()
        display.showListening(on: screen)
        advance(display, seconds: 0.5)
        display.showSilentMicrophone()
        XCTAssertEqual(display.state, .microphoneSilent)
        advance(display, seconds: 0.5)
        display.resumeListening()
        XCTAssertEqual(display.state, .listening)
        // A stop from the silent circle leaves without reopening the bars.
        display.showSilentMicrophone()
        display.showStopped()
        XCTAssertEqual(display.state, .hidden)
    }

    func testLevelPipelineDrivesTheBarsOnlyWhileListening() {
        let display = makeDisplay()
        display.showListening(on: screen)
        advance(display, seconds: 0.3)
        let samples = (0..<16000).map { Float(0.05 * sin(2 * Double.pi * 300 * Double($0) / 16000)) }
        var meter = MicrophoneLevelMeter()
        // A quiet room first, so the floor settles, then a voice.
        let quiet = [Float](repeating: 0.0001, count: 267)
        for _ in 0..<60 {
            display.receive(meter.measure(quiet))
            display.advance(by: 1.0 / 60)
        }
        for start in stride(from: 0, to: 16000 - 267, by: 267) {
            display.receive(meter.measure(Array(samples[start..<start + 267])))
            display.advance(by: 1.0 / 60)
        }
        XCTAssertTrue(display.model.gateIsOpen)
        XCTAssertGreaterThan(display.model.level, 0.3)
    }

    func testNativeLocalPasteMonitorObservesWithoutConsumingAndStopsCleanly() throws {
        _ = NSApplication.shared
        var observed = 0
        var forwarded = 0
        let monitor = ParkPasteMonitor { event in
            if ParkPasteMonitor.isCommandPaste(event) { observed += 1 }
        }
        monitor.start()
        monitor.start()
        defer { monitor.stop() }
        let followingMonitor = try XCTUnwrap(NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            forwarded += 1
            return event
        })
        defer { NSEvent.removeMonitor(followingMonitor) }
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: 0, context: nil, characters: "v", charactersIgnoringModifiers: "v",
            isARepeat: false, keyCode: VirtualKey.letterV))
        // Dispatch inside the test process only. No system event is posted and no other app receives it.
        NSApp.sendEvent(event)
        XCTAssertEqual(observed, 1)
        XCTAssertEqual(forwarded, 1)
        monitor.stop()
        NSApp.sendEvent(event)
        XCTAssertEqual(observed, 1)
        XCTAssertEqual(forwarded, 2)
    }
}
