#if MOON_DIAGNOSTICS
import AppKit
import ApplicationServices
import Carbon.HIToolbox
import DictationCore
import TextProcessing
import os

/// A passive observation at the scratch application's event queue, downstream of the real HID tap.
/// TextEdit has no submit action. For web fixtures the page independently records actual form submissions.
@MainActor private final class ReturnDeliveryObserver {
    struct Delivery { let tagged: Bool; let time: Double; let fieldValue: String? }
    private(set) var deliveries: [Delivery] = []
    private var port: CFMachPort?
    private let fixture: LiveGUIFixture

    init(_ fixture: LiveGUIFixture) throws {
        self.fixture = fixture
        port = CGEvent.tapCreateForPid(pid: fixture.pid, place: .tailAppendEventTap, options: .listenOnly,
            eventsOfInterest: 1 << CGEventType.keyDown.rawValue, callback: { _, type, event, context in
                if type == .keyDown, event.getIntegerValueField(.keyboardEventKeycode) == kVK_Return,
                   event.flags.contains(.maskCommand), let context {
                    MainActor.assumeIsolated {
                        let observer = Unmanaged<ReturnDeliveryObserver>.fromOpaque(context).takeUnretainedValue()
                        let tagged = event.getIntegerValueField(.eventSourceUserData) == HotkeyEventTap.syntheticEventMarker
                        observer.deliveries.append(Delivery(tagged: tagged, time: monotonicSeconds(),
                                                           fieldValue: try? observer.fixture.value()))
                    }
                }
                return Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let port, let source = CFMachPortCreateRunLoopSource(nil, port, 0) else {
            throw LiveGUIFailure("Cannot observe Command-Return at the scratch process.")
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
    }

    func stop() { if let port { CFMachPortInvalidate(port) } }
}

@MainActor final class LiveGUIVerification {
    static let bundleIdentifier = "com.exgota.LocalDictation.V2Test"
    static let root = URL(fileURLWithPath: "/tmp/LocalDictationV2Test", isDirectory: true).resolvingSymlinksInPath()
    static let electronBundle = root.appendingPathComponent("electron-scratch/node_modules/electron/dist/Electron.app")
    private struct Check: Codable { let name: String; let status: String; let detail: String }
    private var checks: [Check] = []
    // Tagged copy/paste shortcuts in this disposable app are pinned to the verified scratch PID.
    // Only the untagged stop chord must travel through the system HID tap.
    static var keyboardFixture: LiveGUIFixture?
    private var fixtures: [LiveGUIFixture] = []
    private let directory: URL
    private let tap = HotkeyEventTap()
    private var capturedDown = 0
    private var swallowedUp = 0
    private let sentinel = "Clipboard fixture " + UUID().uuidString
    private let transcript = "The scratch text has arrived."
    private init(directory: URL) { self.directory = directory }

    static func run(directory: URL, screenNameOnly: Bool = false) async -> Int32 {
        let output = directory.standardizedFileURL.resolvingSymlinksInPath()
        // The launcher allocates an empty run directory. Two invocations may not drive the desktop together.
        guard output.deletingLastPathComponent().path == root.path,
              (try? FileManager.default.contentsOfDirectory(atPath: output.path).isEmpty) == true else { return 64 }
        let lock = open(root.appendingPathComponent("verification.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { return 1 }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { return 1 }
        let verification = LiveGUIVerification(directory: output)
        let previous = NSWorkspace.shared.frontmostApplication
        do {
            if screenNameOnly {
                try requireGUIObservation(AXIsProcessTrusted(), "Screen name verification needs Accessibility.")
                try await verification.verifyScreenName()
            } else { try await verification.exercise() }
        }
        catch { verification.record("verification prerequisites", "fail", String(describing: error)) }
        for fixture in verification.fixtures.reversed() where !fixture.application.isTerminated {
            _ = fixture.application.forceTerminate()
            do {
                try await waitForGUIObservation("Scratch process did not exit.", timeout: 5) { fixture.application.isTerminated }
            } catch { verification.record("close " + fixture.kind.rawValue, "fail", String(describing: error)) }
        }
        if screenNameOnly { _ = previous?.activate(options: []) }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(verification.checks).write(to: output.appendingPathComponent("results.json"), options: .atomic)
        } catch { return 1 }
        return verification.checks.contains { $0.status == "fail" } ? 1 : 0
    }

    private func record(_ name: String, _ status: String, _ detail: String) {
        checks.append(Check(name: name, status: status, detail: detail))
    }

    private func check(_ name: String, _ operation: () async throws -> String) async {
        do { record(name, "pass", try await operation()) }
        catch { record(name, "fail", String(describing: error)) }
    }

    private func launch(_ kind: LiveGUIFixture.Kind, context: Bool = false) async throws -> LiveGUIFixture {
        let fixture = try await LiveGUIFixture.launch(kind, in: directory, context: context)
        fixtures.append(fixture)
        return fixture
    }

    private func exercise() async throws {
        try requireGUIObservation(AXIsProcessTrusted(), "Grant Accessibility to Local Dictation V2 Test and run it again.")
        record("accessibility", "pass", "The disposable app is trusted.")
        tap.sharedState.publish(configuration: .init(trigger: .function, mode: .toggle, repasteChord: nil,
                                                     pauseChord: nil, stopAndSubmitOnCommandReturn: true))
        tap.onEvent = { [weak self] event in
            guard event.keyCode == kVK_Return, event.wasSwallowed else { return }
            if event.kind == .keyDown && event.capturedSubmission { self?.capturedDown += 1 }
            if event.kind == .keyUp { self?.swallowedUp += 1 }
        }
        try requireGUIObservation(tap.install(), "The real hotkey tap could not install.")
        defer { tap.uninstall() }
        try requireGUIObservation(tap.health.isEnabled, "The hotkey tap is disabled.")
        record("hotkey tap", "pass", "Installed and enabled in the disposable app.")

        let board = SystemPasteboard()
        let before = board.changeCount
        let saved = board.takeSnapshot()
        try requireGUIObservation(board.changeCount == before, "Clipboard changed during setup.")
        board.writePlainText(sentinel)
        defer {
            // Only overwrite clipboard material belonging to this run.
            if NSPasteboard.general.string(forType: .string) == sentinel { board.restore(saved) }
            else { record("clipboard cleanup", "fail", "Clipboard ownership changed. Left current contents in place.") }
        }

        let native = try await launch(.textEdit)
        let chrome = try await launch(.chrome)
        var editors = [native, chrome]
        if FileManager.default.fileExists(atPath: Self.electronBundle.path) {
            await check("Electron launch") {
                editors.append(try await self.launch(.electron))
                return "Opened the disposable Electron fixture."
            }
        } else { record("Electron", "skip", "No scratch Electron distribution is installed.") }
        for editor in editors {
            Self.keyboardFixture = editor
            defer { Self.keyboardFixture = nil }
            let other = editor.kind == .textEdit ? chrome : native
            for changeFocus in [false, true] {
                await check(editor.kind.rawValue + (changeFocus ? " focus-change cancellation" : " stop and send")) {
                    try await self.submission(editor, other: other, changeFocus: changeFocus)
                }
            }
            await check(editor.kind.rawValue + " selection, clipboard and undo") { try await self.editSelection(editor) }
            await check(editor.kind.rawValue + " cursor spacing") { try await self.spacing(editor) }
        }
        for kind in [LiveGUIFixture.Kind.chrome, .textEdit] {
            let name = kind == .textEdit ? "TextEdit focused document context" : "Chrome visible context with empty input"
            await check(name) { try await self.context(kind) }
        }
        await check("Terminal spacing and selection policies") { try await self.terminal() }
        try requireGUIObservation(tap.health.isEnabled && tap.health.droppedEventCount == 0, "Hotkey events were lost.")
    }

    private func submission(_ editor: LiveGUIFixture, other: LiveGUIFixture, changeFocus: Bool) async throws -> String {
        try await editor.activate()
        try await editor.setText("")
        let target = try editor.target()
        guard let anchor = target.submissionAnchor() else { throw LiveGUIFailure("No submission anchor at the starting caret.") }
        let receiver = try ReturnDeliveryObserver(editor)
        defer { receiver.stop() }
        let alternate = try ReturnDeliveryObserver(other)
        defer { alternate.stop() }
        let prior = editor.isWeb ? try editor.submissions().count : 0
        let downs = capturedDown, ups = swallowedUp
        tap.sharedState.publish(dictationActive: true, paused: false, normalRecording: true)
        defer { tap.sharedState.publish(dictationActive: false, paused: false) }
        try editor.command(kVK_Return, throughHotkey: true)
        try await waitForGUIObservation("The real HID tap did not swallow both halves of the stop chord.") {
            self.capturedDown == downs + 1 && self.swallowedUp == ups + 1
        }
        tap.sharedState.publish(dictationActive: false, paused: false)
        try requireGUIObservation(receiver.deliveries.isEmpty, "The original Command-Return reached the editor.")
        if editor.isWeb { try requireGUIObservation(try editor.submissions().count == prior, "The form submitted before paste.") }
        let outcome = await TextInserter.replaceSelection(transcript, in: target)
        try requireGUIObservation(outcome == .inserted(.paste), "Paste was not delivered: \(outcome).")
        try requireGUIObservation(try editor.value() == transcript, "Pasted field does not match.")
        if changeFocus { try await other.activate() }
        let start = monotonicSeconds()
        let sent = await DictationController.replaySubmission(after: outcome, text: transcript, chord: .commandReturn,
                                                              target: target, anchor: anchor, isPending: { true })
        let elapsed = monotonicSeconds() - start
        try requireGUIObservation(sent == !changeFocus, "Unexpected replay decision.")
        if !changeFocus {
            try await waitForGUIObservation("Tagged replay did not reach the editor.") { !receiver.deliveries.isEmpty }
        }
        // Give the receiver a turn to handle the last event, including any erroneous second or redirected submit.
        try await Task.sleep(for: .milliseconds(250))
        try requireGUIObservation(alternate.deliveries.isEmpty, "Command-Return reached the alternate window.")
        try requireGUIObservation(receiver.deliveries.count == (changeFocus ? 0 : 1), "Unexpected number of delivered returns.")
        if let delivery = receiver.deliveries.first {
            try requireGUIObservation(delivery.tagged && delivery.time - start >= 0.1 && delivery.fieldValue == transcript,
                                      "Delivered return was early, untagged, or saw the wrong field value.")
        }
        try await editor.activate()
        var evidence = changeFocus ? "Focus moved. No replay delivered." : "One tagged return delivered after paste."
        if editor.isWeb {
            let submissions = try editor.submissions()
            try requireGUIObservation(submissions.count == prior + (changeFocus ? 0 : 1), "Unexpected form submit count.")
            if !changeFocus, let last = submissions.last {
                guard let paste = last.pasteTime, last.value == transcript, last.time >= paste else {
                    throw LiveGUIFailure("The form did not see a committed paste at submission.")
                }
                evidence += " Page paste \(paste) ms, submit \(last.time) ms, submitted value: \(last.value)"
            }
        }
        return evidence + " Replay decision after \(Int(elapsed * 1000)) ms."
    }

    private func editSelection(_ editor: LiveGUIFixture) async throws -> String {
        try await editor.activate()
        try await editor.setText("The original words remain.", selection: NSRange(location: 4, length: 14))
        // TextEdit undoes this write together with a paste made right after it. A person selects, then speaks.
        try await Task.sleep(for: .seconds(1))
        let target = try editor.target()
        try requireGUIObservation(NSPasteboard.general.string(forType: .string) == sentinel, "Starting clipboard sentinel is missing.")
        let observed = try await SelectionCapture.capture(target, configuration: .init()).get()
        try requireGUIObservation(observed.text == "original words", "Wrong selection read.")
        var selection = observed
        var method = "native AX selection"
        if editor.isWeb {
            method = "live Command-C fallback"
            if observed.method == .accessibility {
                // Chromium builds vary. Remove only the selected-text attribute so the real reader takes its fallback.
                selection = try await SelectionCapture.capture(target, configuration: .init(), readSnapshot: { field in
                    var snapshot = SelectionCapture.snapshot(of: field)
                    snapshot.text = nil
                    return snapshot
                }).get()
                method += " (AX also supplied text. Tested the missing-attribute case.)"
            }
            try requireGUIObservation(selection.method == .copy, "The Command-C fallback did not run.")
        } else { try requireGUIObservation(selection.method == .accessibility, "Native selection was not read using AX.") }
        try requireGUIObservation(selection.text == "original words" && NSPasteboard.general.string(forType: .string) == sentinel,
                                  "Selection text or clipboard restore after capture was wrong.")
        try requireGUIObservation(await SelectionCapture.replacementVerdict(for: selection) == .proceed, "Selection changed before paste.")
        let result = await TextInserter.replaceSelection("replacement", in: target)
        try requireGUIObservation(result == .inserted(.paste), "Replacement paste failed.")
        try await waitForGUIObservation("Replacement did not land.") { (try? editor.value()) == "The replacement remain." }
        try requireGUIObservation(NSPasteboard.general.string(forType: .string) == sentinel, "Replacement paste lost the clipboard sentinel.")
        try editor.command(kVK_ANSI_Z)
        try await waitForGUIObservation("One Undo did not restore the complete original.") {
            (try? editor.value()) == "The original words remain."
        }
        return method + ". Clipboard restored after capture and paste. One Undo restored the original."
    }

    private func spacing(_ editor: LiveGUIFixture) async throws -> String {
        try await editor.activate()
        try await editor.setText("We work today.", selection: NSRange(location: 7, length: 0))
        let target = try editor.target()
        guard let field = target.focusedElement else { throw LiveGUIFailure("The fixture has no focused field.") }
        let range = Accessibility.selectedRange(field)
        let count = Accessibility.integer(field, kAXNumberOfCharactersAttribute)
        let surroundings = Accessibility.surroundings(of: field)
        let evidence = "AX caret \(range.map { "\($0.location)+\($0.length)" } ?? "unavailable"), length \(count.map(String.init) ?? "unavailable"), surroundings readable \(surroundings != nil)."
        let result = await TextInserter.insert("Together ", into: target, profile: .chat)
        guard case .inserted = result else { throw LiveGUIFailure("Smart insertion failed. " + evidence) }
        try requireGUIObservation(try editor.value() == "We work together today.", "Wrong mid-sentence spacing or capitalization. " + evidence)
        return "Chat capitalization enabled. Observed exactly: We work together today."
    }

    /// Exercise T3's Chromium reading policy inside a disposable Electron process. The
    /// product enables the accessibility tree. The test never opens the user's T3 window.
    private func verifyScreenName() async throws {
        let editor = try await LiveGUIFixture.launch(.electron, in: directory, context: true, coldAccessibility: true)
        fixtures.append(editor)
        _ = try editor.window()
        var configuration = DictationConfiguration()
        configuration.vocabularyBoostingEnabled = true
        ContextVocabularyHarvester.prepareAccessibility(processIdentifier: editor.pid, bundleIdentifier: "com.t3tools.t3code",
                                                        configuration: configuration)
        // Model time spent looking at the application before starting dictation. The real
        // activation observer and recorder never wait for this timer.
        try await Task.sleep(for: .milliseconds(2500))
        guard let current = InsertionTarget.current(), current.processIdentifier == editor.pid else {
            throw LiveGUIFailure("The isolated Electron application did not retain focus.")
        }
        let target = InsertionTarget(processIdentifier: editor.pid, applicationName: "Electron fixture",
                                     bundleIdentifier: "com.t3tools.t3code", focusedElement: current.focusedElement,
                                     wasSecure: current.wasSecure)
        var request = ContextVocabularyHarvester.request(for: target, configuration: configuration, learned: .init(), manualTerms: [])
        let observation = OSAllocatedUnfairLock(initialState: "No window sample.")
        request.observeWindowReading = { detail in observation.withLock { $0 = detail } }
        let terms = await ContextVocabularyHarvester.provider(for: request)()
        let capturedRole = current.focusedElement.flatMap { Accessibility.string($0, kAXRoleAttribute) } ?? "none"
        let detail = "Initial AX role \(capturedRole). " + observation.withLock { $0 }
        try requireGUIObservation((try? editor.value()) == "", "Empty scratch field could not be verified. " + detail)
        try requireGUIObservation(terms.contains("Wispr"), "Visible name missing from ranked terms. " + detail)
        record("Electron visible name", "pass", "Wispr reached the booster term list from the page. " + detail)
    }

    private func context(_ kind: LiveGUIFixture.Kind) async throws -> String {
        let editor = try await launch(kind, context: true)
        let expected = ["ZorblaxianKestrel", "QuasitronPipeline"]
        let fieldValue = try editor.value()
        try requireGUIObservation(fieldValue == (kind == .textEdit ? expected.joined(separator: " ") : ""),
                                  "The focused fixture field did not have its expected starting value.")
        let target = try editor.target()
        var request = ContextVocabularyHarvester.request(for: target, configuration: .init(), learned: .init(), manualTerms: [])
        let observation = OSAllocatedUnfairLock(initialState: "No window reading returned before the harvest deadline.")
        request.observeWindowReading = { detail in observation.withLock { $0 = detail } }
        let terms = await ContextVocabularyHarvester.provider(for: request)()
        let missing = expected.filter { !terms.contains($0) }
        try requireGUIObservation(missing.isEmpty, "Missing \(missing.joined(separator: ", ")). Ranked terms \(terms.count). \(observation.withLock { $0 })")
        return kind == .textEdit ? "Both terms came from the focused scratch document." : "Both terms came from the visible window with the input empty."
    }

    private func terminal() async throws -> String {
        let editor = try await launch(.terminal)
        let target = try editor.target()
        let configuration = DictationConfiguration()
        let profile = configuration.profiles.profile(forBundleIdentifier: target.bundleIdentifier)
        try requireGUIObservation(profile == .terminal, "Terminal profile was not recognized.")
        var reads = 0
        func surroundings() -> CursorInsertionFormatter.Surroundings? {
            reads += 1
            return target.focusedElement.flatMap(Accessibility.surroundings(of:))
        }
        let original = " Two Words  "
        let formatted = TextInserter.formattedText(original, profile: profile, surroundings: surroundings())
        try requireGUIObservation(reads == 0 && formatted == original, "Terminal cursor formatting did not bypass context.")
        let capture = await SelectionCapture.capture(target, configuration: configuration)
        guard case .failure(.disabledInApplication) = capture else { throw LiveGUIFailure("Terminal Select-to-Edit was not blocked.") }
        return "Real Terminal target. No cursor reads. Text unchanged. Select-to-Edit blocked before reading. No keys sent."
    }
}
#endif
