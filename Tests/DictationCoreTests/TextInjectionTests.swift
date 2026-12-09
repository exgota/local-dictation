import CoreGraphics
import XCTest

@testable import DictationCore

final class InjectionPlannerTests: XCTestCase {
    func testSecureFieldRefused() {
        let element = FocusedElementDescription(isSecure: true, isEditable: true, acceptsSelectedTextInsertion: true, isValueReadable: true)
        XCTAssertEqual(InjectionPlanner.decide(for: element), .refuseSecureField)
    }

    func testNoFocusedElement() {
        XCTAssertEqual(InjectionPlanner.decide(for: nil), .noEditableFocus)
    }

    func testNonEditableElement() {
        let element = FocusedElementDescription(isSecure: false, isEditable: false, acceptsSelectedTextInsertion: false, isValueReadable: true)
        XCTAssertEqual(InjectionPlanner.decide(for: element), .noEditableFocus)
    }

    func testAccessibilityInsertionFirstWhenSupported() {
        let element = FocusedElementDescription(isSecure: false, isEditable: true, acceptsSelectedTextInsertion: true, isValueReadable: true)
        XCTAssertEqual(InjectionPlanner.decide(for: element), .accessibilityThenPaste)
    }

    func testPasteFirstWhenValueUnreadable() {
        let element = FocusedElementDescription(
            isSecure: false, isEditable: true, acceptsSelectedTextInsertion: true, isValueReadable: false)
        XCTAssertEqual(InjectionPlanner.decide(for: element), .paste)
    }

    func testPasteFirstWhereApplicationIgnoredAccessibilityInsertion() {
        let element = FocusedElementDescription(isSecure: false, isEditable: true, acceptsSelectedTextInsertion: true, isValueReadable: true)
        XCTAssertEqual(
            InjectionPlanner.decide(for: element, applicationIgnoresAccessibilityInsertion: true), .paste)
    }

    func testPasteFirstWithoutSelectedTextInsertion() {
        let element = FocusedElementDescription(isSecure: false, isEditable: true, acceptsSelectedTextInsertion: false, isValueReadable: true)
        XCTAssertEqual(InjectionPlanner.decide(for: element), .paste)
    }
}

@MainActor final class InjectionChainTests: XCTestCase {
    /// Records every call in order and answers with scripted results.
    final class SpyInjector: TextInjecting {
        var calls: [String] = []
        var focusChecks: [Bool] = []
        var accessibilityResult = InjectionAttempt.notDelivered
        var pasteResult = InjectionAttempt.notDelivered

        func isTargetStillFocused() -> Bool {
            calls.append("focus")
            return focusChecks.isEmpty ? true : focusChecks.removeFirst()
        }
        func insertViaAccessibility(_ text: String) async -> InjectionAttempt {
            calls.append("accessibility:\(text)")
            return accessibilityResult
        }
        func paste(_ text: String) async -> InjectionAttempt {
            calls.append("paste:\(text)")
            return pasteResult
        }
    }

    private let all: InjectionDecision = .accessibilityThenPaste

    func testStopsAtFirstConfirmedMethod() async {
        let spy = SpyInjector()
        spy.accessibilityResult = .delivered
        let outcome = await InjectionChain.run("hello", decision: all, injector: spy)
        XCTAssertEqual(outcome, .inserted(.accessibilityInsertion))
        XCTAssertEqual(spy.calls, ["focus", "accessibility:hello"])
    }

    func testPasteLanded() async {
        let spy = SpyInjector()
        spy.pasteResult = .delivered
        let outcome = await InjectionChain.run("hello", decision: .paste, injector: spy)
        XCTAssertEqual(outcome, .inserted(.paste))
    }

    func testPasteOnlyPlanDoesNotRetryAfterFailure() async {
        let spy = SpyInjector()
        let outcome = await InjectionChain.run("hello", decision: .paste, injector: spy)
        XCTAssertEqual(outcome, .unconfirmed(clipboard: .preserve))
        XCTAssertEqual(spy.calls, ["focus", "paste:hello"])
    }

    func testFocusLossStopsChainBeforeNextMethod() async {
        let spy = SpyInjector()
        spy.focusChecks = [true, false]
        let outcome = await InjectionChain.run("hello", decision: all, injector: spy)
        XCTAssertEqual(outcome, .targetChanged)
        XCTAssertEqual(spy.calls, ["focus", "accessibility:hello", "focus"])
    }

    func testRefusalsNeverTouchInjector() async {
        let spy = SpyInjector()
        let secure = await InjectionChain.run("hello", decision: .refuseSecureField, injector: spy)
        let unfocused = await InjectionChain.run("hello", decision: .noEditableFocus, injector: spy)
        XCTAssertEqual(secure, .refusedSecureField)
        XCTAssertEqual(unfocused, .noEditableFocus)
        XCTAssertEqual(spy.calls, [])
    }

    func testCancelledDeliveryInsertsNothing() async {
        let spy = SpyInjector()
        spy.accessibilityResult = .delivered
        let all = self.all
        let task = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return await InjectionChain.run("hello", decision: all, injector: spy)
        }
        let outcome = await task.value
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertEqual(spy.calls, [])
    }

    func testFallsBackToPasteAfterAccessibilityProvablyFailed() async {
        let spy = SpyInjector()
        spy.pasteResult = .delivered
        let outcome = await InjectionChain.run("hello", decision: all, injector: spy)
        XCTAssertEqual(outcome, .inserted(.paste))
        XCTAssertEqual(spy.calls, ["focus", "accessibility:hello", "focus", "paste:hello"])
    }

    func testUncertainAccessibilityInsertionStopsBeforePaste() async {
        let spy = SpyInjector()
        spy.accessibilityResult = .uncertain(clipboard: .writeIfUnchanged(changeCount: 42))
        let outcome = await InjectionChain.run("hello", decision: all, injector: spy)
        XCTAssertEqual(outcome, .unconfirmed(clipboard: .writeIfUnchanged(changeCount: 42)))
        XCTAssertEqual(spy.calls, ["focus", "accessibility:hello"])
    }

    func testUnconfirmedPastePreservesClipboardForFallback() async {
        let spy = SpyInjector()
        spy.pasteResult = .uncertain(clipboard: .writeIfUnchanged(changeCount: 42))
        let outcome = await InjectionChain.run("hello", decision: .paste, injector: spy)
        XCTAssertEqual(outcome, .unconfirmed(clipboard: .preserve))
    }

    func testAllMethodsFailingIsUnconfirmed() async {
        let spy = SpyInjector()
        let outcome = await InjectionChain.run("hello", decision: all, injector: spy)
        XCTAssertEqual(outcome, .unconfirmed(clipboard: .preserve))
    }
}

@MainActor final class ClipboardPasteTransactionTests: XCTestCase {
    /// An in-memory clipboard. `contents` holds the plain items. Text written on demand is returned only by `read()`.
    /// As on macOS, only the first read runs the read callback; later reads get the clipboard's copy.
    final class FakePasteboard: PasteboardAccessing {
        var changeCount = 0
        var contents: [String] = ["original", "original-rich"]
        var holdsContentsFromAnotherDevice = false
        var snapshotsOfAnotherDevice = 0
        var failsWrite = false
        var afterFailedWrite: (() -> Void)?
        var duringSnapshot: (() -> Void)?
        private var onDemandText: String?
        private var onRead: (@MainActor () -> Void)?

        func takeSnapshot() -> [String] {
            if holdsContentsFromAnotherDevice {
                snapshotsOfAnotherDevice += 1
                return []
            }
            let snapshot = contents
            let during = duringSnapshot
            duringSnapshot = nil
            during?()
            return snapshot
        }
        func restore(_ snapshot: [String]) {
            changeCount += 1
            contents = snapshot
            holdsContentsFromAnotherDevice = false
        }
        func writeOnDemand(_ text: String, onRead: @escaping @MainActor () -> Void) -> (succeeded: Bool, changeCount: Int) {
            holdsContentsFromAnotherDevice = false
            changeCount += 1
            let ownChangeCount = changeCount
            contents = []
            if failsWrite {
                afterFailedWrite?()
                return (false, ownChangeCount)
            }
            contents = ["(on demand)"]
            onDemandText = text
            self.onRead = onRead
            return (true, ownChangeCount)
        }
        func writePlainText(_ text: String) {
            holdsContentsFromAnotherDevice = false
            changeCount += 1
            contents = [text]
            onDemandText = nil
        }
        /// What a process receives when it reads the clipboard. The first read of on-demand text runs the callback.
        func read() -> String? {
            guard let onDemandText else { return contents.first }
            onRead?()
            onRead = nil
            return onDemandText
        }
        /// Another application writing to the clipboard.
        func externalWrite(_ text: String) {
            holdsContentsFromAnotherDevice = false
            changeCount += 1
            contents = [text]
            onDemandText = nil
        }
        /// Universal Clipboard delivering what another device copied.
        func arrivalFromAnotherDevice(_ text: String) {
            externalWrite(text)
            holdsContentsFromAnotherDevice = true
        }
    }

    private func transaction(_ pasteboard: FakePasteboard) -> ClipboardPasteTransaction<FakePasteboard> {
        ClipboardPasteTransaction(
            pasteboard: pasteboard, timing: .init(readTimeout: 0.5, restoreDelay: 0.15, pollInterval: 0.005),
            clock: { ProcessInfo.processInfo.systemUptime })
    }

    func testClipboardCopiedAfterStopPreventsPasteAndPreservesEveryItem() async {
        let pasteboard = FakePasteboard()
        let stoppedChangeCount = pasteboard.changeCount
        pasteboard.externalWrite("newer clipboard marker")
        pasteboard.contents.append("newer rich text")
        let newerChangeCount = pasteboard.changeCount
        let outcome = await transaction(pasteboard).paste("transcript", expectedChangeCount: stoppedChangeCount,
            postPasteShortcut: { XCTFail("A newer clipboard must not be pasted into the target") },
            onLanded: { XCTFail("No text was delivered") })
        XCTAssertEqual(outcome, .clipboardChanged)
        XCTAssertEqual(pasteboard.contents, ["newer clipboard marker", "newer rich text"])
        XCTAssertEqual(pasteboard.changeCount, newerChangeCount)
    }

    func testClipboardCopiedWhileSnapshotLoadsPreventsPaste() async {
        let pasteboard = FakePasteboard()
        let stoppedChangeCount = pasteboard.changeCount
        pasteboard.duringSnapshot = { pasteboard.externalWrite("copied while promised data loads") }
        let outcome = await transaction(pasteboard).paste("transcript", expectedChangeCount: stoppedChangeCount,
            postPasteShortcut: { XCTFail("The snapshot became stale before the write") })
        XCTAssertEqual(outcome, .clipboardChanged)
        XCTAssertEqual(pasteboard.contents, ["copied while promised data loads"])
        XCTAssertEqual(pasteboard.changeCount, stoppedChangeCount + 1)
    }

    func testContentsFromAnotherDeviceSinceStopDoNotPreventPaste() async {
        let pasteboard = FakePasteboard()
        let stoppedChangeCount = pasteboard.changeCount
        pasteboard.arrivalFromAnotherDevice("copied on a phone")
        var pasted: String?
        let outcome = await transaction(pasteboard).paste("transcript", expectedChangeCount: stoppedChangeCount,
            postPasteShortcut: { pasted = pasteboard.read() }, showsText: { true })
        XCTAssertEqual(outcome, .landed)
        XCTAssertEqual(pasted, "transcript")
        XCTAssertEqual(pasteboard.contents, [], "Contents that were never read cannot be restored")
    }

    func testContentsFromAnotherDeviceArrivingDuringTheSnapshotLeaveNothingStaleToRestore() async {
        let pasteboard = FakePasteboard()
        pasteboard.duringSnapshot = { pasteboard.arrivalFromAnotherDevice("copied on a phone") }
        var pasted: String?
        let outcome = await transaction(pasteboard).paste("transcript", expectedChangeCount: pasteboard.changeCount,
            postPasteShortcut: { pasted = pasteboard.read() }, showsText: { true })
        XCTAssertEqual(outcome, .landed)
        XCTAssertEqual(pasted, "transcript")
        XCTAssertEqual(pasteboard.snapshotsOfAnotherDevice, 1)
        XCTAssertEqual(pasteboard.contents, [])
    }

    func testContentsFromAnotherDeviceArrivingAfterTheReadAreLeftAlone() async {
        let pasteboard = FakePasteboard()
        let outcome = await transaction(pasteboard).paste("transcript",
            postPasteShortcut: { _ = pasteboard.read() },
            showsText: { pasteboard.arrivalFromAnotherDevice("copied on a phone"); return true })
        XCTAssertEqual(outcome, .landed)
        XCTAssertEqual(pasteboard.contents, ["copied on a phone"])
    }

    func testTranscriptReplacesContentsFromAnotherDeviceWhenNothingReads() async {
        let pasteboard = FakePasteboard()
        let outcome = await transaction(pasteboard).paste("transcript") { pasteboard.arrivalFromAnotherDevice("copied on a phone") }
        XCTAssertEqual(outcome, .notRead)
        XCTAssertEqual(pasteboard.contents, ["transcript"])
    }

    func testFailedWriteRestoresClipboardWithoutPostingPaste() async {
        let pasteboard = FakePasteboard()
        pasteboard.failsWrite = true
        var posted = false
        let outcome = await transaction(pasteboard).paste("transcript") { posted = true }
        XCTAssertEqual(outcome, .writeFailed)
        XCTAssertFalse(posted)
        XCTAssertEqual(pasteboard.contents, ["original", "original-rich"])
    }

    func testFailedWriteDoesNotOverwriteNewerClipboard() async {
        let pasteboard = FakePasteboard()
        pasteboard.failsWrite = true
        pasteboard.afterFailedWrite = { pasteboard.externalWrite("copied by the user") }
        var posted = false
        let outcome = await transaction(pasteboard).paste("transcript") { posted = true }
        XCTAssertEqual(outcome, .writeFailed)
        XCTAssertFalse(posted)
        XCTAssertEqual(pasteboard.contents, ["copied by the user"])
    }

    func testRestoresOnlyAfterSlowTargetReads() async {
        let pasteboard = FakePasteboard()
        var pasted: String?
        var contentsBeforeRead: [String] = []
        let outcome = await transaction(pasteboard).paste("transcript") {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 200_000_000)
                contentsBeforeRead = pasteboard.contents
                pasted = pasteboard.read()
            }
        }
        XCTAssertEqual(outcome, .landed)
        XCTAssertEqual(contentsBeforeRead, ["(on demand)"], "the clipboard must not be restored before the target reads")
        XCTAssertEqual(pasted, "transcript")
        XCTAssertEqual(pasteboard.contents, ["original", "original-rich"])
    }

    func testCancelledPasteStillWaitsForReadAndRestoresClipboard() async {
        let pasteboard = FakePasteboard()
        var task: Task<PasteOutcome, Never>?
        task = Task { @MainActor in
            await transaction(pasteboard).paste("transcript") {
                Task { @MainActor in
                    task?.cancel()
                    try? await Task.sleep(nanoseconds: 20_000_000)
                    _ = pasteboard.read()
                }
            }
        }
        let outcome = await task?.value
        XCTAssertEqual(outcome, .landed)
        XCTAssertEqual(pasteboard.contents, ["original", "original-rich"])
    }

    func testTranscriptKeptWhenNothingReads() async {
        let pasteboard = FakePasteboard()
        let outcome = await transaction(pasteboard).paste("transcript") {}
        XCTAssertEqual(outcome, .notRead)
        XCTAssertEqual(pasteboard.contents, ["transcript"])
    }

    func testNoRestoreWhenAnotherApplicationWroteMeanwhile() async {
        let pasteboard = FakePasteboard()
        let outcome = await transaction(pasteboard).paste("transcript") {
            _ = pasteboard.read()
            pasteboard.externalWrite("copied by the user")
        }
        XCTAssertEqual(outcome, .landed)
        XCTAssertEqual(pasteboard.contents, ["copied by the user"])
    }

    func testNoTranscriptWriteWhenAnotherApplicationWroteBeforeTimeout() async {
        let pasteboard = FakePasteboard()
        let outcome = await transaction(pasteboard).paste("transcript") {
            pasteboard.externalWrite("copied by the user")
        }
        XCTAssertEqual(outcome, .notRead)
        XCTAssertEqual(pasteboard.contents, ["copied by the user"])
    }

    func testReportsLandingOnceBeforeRestoring() async {
        let pasteboard = FakePasteboard()
        var landings = 0
        var contentsAtLanding: [String] = []
        let outcome = await transaction(pasteboard).paste("transcript", postPasteShortcut: {
            _ = pasteboard.read()
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 20_000_000)
                _ = pasteboard.read()
            }
        }, onLanded: {
            landings += 1
            contentsAtLanding = pasteboard.contents
        })
        XCTAssertEqual(outcome, .landed)
        XCTAssertEqual(landings, 1, "landing is reported once, however often the target reads")
        XCTAssertEqual(contentsAtLanding, ["(on demand)"], "landing is reported before the clipboard is restored")
        XCTAssertEqual(pasteboard.contents, ["original", "original-rich"])
    }

    func testNoLandingWhenNothingReads() async {
        let pasteboard = FakePasteboard()
        var landed = false
        let outcome = await transaction(pasteboard).paste("transcript", postPasteShortcut: {}, onLanded: { landed = true })
        XCTAssertEqual(outcome, .notRead)
        XCTAssertFalse(landed)
    }

    func testClipboardManagerReadDoesNotCutShortSlowTarget() async {
        let pasteboard = FakePasteboard()
        var pasted: String?
        let outcome = await transaction(pasteboard).paste("transcript") {
            _ = pasteboard.read()
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 100_000_000)
                pasted = pasteboard.read()
            }
        }
        XCTAssertEqual(outcome, .landed)
        XCTAssertEqual(pasted, "transcript", "a target that reads after a clipboard manager must still get the transcript")
        XCTAssertEqual(pasteboard.contents, ["original", "original-rich"])
    }

    func testRestoresAsSoonAsTargetShowsText() async {
        let pasteboard = FakePasteboard()
        let slow = ClipboardPasteTransaction(
            pasteboard: pasteboard, timing: .init(readTimeout: 0.5, restoreDelay: 5, pollInterval: 0.005),
            clock: { ProcessInfo.processInfo.systemUptime })
        var pasted: String?
        let start = ProcessInfo.processInfo.systemUptime
        let outcome = await slow.paste("transcript", postPasteShortcut: { pasted = pasteboard.read() }, showsText: {
            pasted != nil
        })
        XCTAssertEqual(outcome, .landed)
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - start, 1, "a confirmed paste does not wait the full delay")
        XCTAssertEqual(pasteboard.contents, ["original", "original-rich"])
    }
}

final class FocusedFieldIdentityTests: XCTestCase {
    private var composer: FocusedFieldIdentity {
        FocusedFieldIdentity(role: "AXTextArea", subrole: nil, identifier: nil, domIdentifier: "composer",
                             placeholder: "Message", frame: CGRect(x: 10, y: 500, width: 400, height: 80))
    }

    private func matches(_ current: FocusedFieldIdentity, original: FocusedFieldIdentity? = nil) -> Bool {
        (original ?? composer).matchesReplacement(current)
    }

    func testRecreatedComposerMatches() {
        XCTAssertTrue(matches(composer))
        var unnamedComposer = composer
        unnamedComposer.domIdentifier = nil
        XCTAssertTrue(matches(unnamedComposer, original: unnamedComposer), "A distinctive placeholder also supports contenteditable fields")
    }

    func testSearchFieldInSameWindowRefused() {
        var search = composer
        search.domIdentifier = "search"
        XCTAssertFalse(matches(search))
        search = composer
        search.subrole = "AXSearchField"
        XCTAssertFalse(matches(search))
        search = composer
        search.placeholder = "Search"
        XCTAssertFalse(matches(search))
    }

    func testMissingOrChangedEvidenceRefused() {
        var current = composer
        current.frame = nil
        XCTAssertFalse(matches(current))
        current = composer
        current.frame?.origin.y += 1
        XCTAssertFalse(matches(current), "Geometry has no tolerance that could merge adjacent fields")
        current = composer
        current.domIdentifier = nil
        XCTAssertFalse(matches(current))
        current.placeholder = nil
        XCTAssertFalse(matches(current, original: current), "Geometry alone never establishes identity")
        current = composer
        current.role = nil
        XCTAssertFalse(matches(current, original: current))
        current = composer
        current.frame = .zero
        XCTAssertFalse(matches(current, original: current))
    }

    func testSecureRoleChangeRefused() {
        var current = composer
        current.subrole = "AXSecureTextField"
        XCTAssertFalse(matches(current))
        current = composer
        current.role = "AXButton"
        XCTAssertFalse(matches(current))
    }
}
