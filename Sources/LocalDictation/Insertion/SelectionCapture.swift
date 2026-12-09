import AppKit
import ApplicationServices
import Carbon.HIToolbox
import DictationCore
import TextProcessing

extension InsertionTarget {
    var isChromiumBased: Bool {
        if ChromiumApplicationDetector.isChromiumBased(bundleIdentifier: bundleIdentifier, frameworkNames: []) { return true }
        let application = NSRunningApplication(processIdentifier: processIdentifier)
        let frameworks = application?.bundleURL.map {
            (try? FileManager.default.contentsOfDirectory(atPath: $0.appendingPathComponent("Contents/Frameworks").path)) ?? []
        } ?? []
        return ChromiumApplicationDetector.isChromiumBased(bundleIdentifier: bundleIdentifier, frameworkNames: frameworks)
    }

    /// Blink exposes writable AXSelectedText on HTML text areas that can acknowledge a write without inserting.
    /// Check the field's role and document ancestry so native fields in the same application keep their own route.
    func isChromiumWebTextArea(_ field: AXUIElement) -> Bool {
        guard Accessibility.string(field, kAXRoleAttribute) == kAXTextAreaRole, isChromiumBased else { return false }
        var node = field
        for _ in 0..<24 {
            guard let parent = Accessibility.element(node, kAXParentAttribute),
                  let role = Accessibility.string(parent, kAXRoleAttribute) else { return false }
            if role == "AXWebArea" { return true }
            if role == kAXWindowRole || role == kAXApplicationRole { return false }
            node = parent
        }
        return false
    }
}

/// The selection Edit Mode will rewrite, captured when the Edit shortcut was pressed.
@MainActor struct CapturedSelection {
    enum Method { case accessibility, copy }

    let target: InsertionTarget
    let text: String
    /// What Accessibility reported at capture, compared again just before the replacement is pasted.
    let snapshot: SelectedTextSnapshot
    let method: Method
}

/// Reads the selected text for Edit Mode. Accessibility comes first. Only in Chromium and Electron applications, whose
/// Accessibility trees often omit the selected text, does it fall back to a synthetic Command-C, with the clipboard
/// restored afterwards and an editor's copy of the whole line (made when nothing is selected) refused.
@MainActor enum SelectionCapture {
    enum Failure: Error, Equatable {
        case noFocusedField
        case protectedField
        case disabledInApplication(String)
        case noSelection
        case selectionTooLong(Int)

        var message: String {
            switch self {
            case .noFocusedField: return "Edit selection needs a text field with selected text."
            case .protectedField: return "Edit selection is not available in password fields."
            case .disabledInApplication(let name): return "Edit selection is not available in \(name)."
            case .noSelection: return "Select the text to edit first."
            case .selectionTooLong(let limit): return "The selection is too long to edit (limit \(limit) characters)."
            }
        }
    }

    /// Accessibility calls during capture give up after this long, so a hung application cannot stall the shortcut.
    static let messagingTimeout: Float = 0.08
    /// The longest selection any backend takes. The cloud request and the paste stay reasonable below this.
    static let maximumSelectionCharacters = 20_000
    /// How long the copy fallback waits for the application to write the clipboard.
    static let copyTimeout: TimeInterval = 0.35

    /// Whether Edit Mode may run in `target` at all, before anything is read from it.
    static func gate(_ target: InsertionTarget, configuration: DictationConfiguration,
                     secureInput: Bool = IsSecureEventInputEnabled()) -> Failure? {
        guard target.processIdentifier != getpid(), target.setupTextTarget == nil else { return .noFocusedField }
        if target.wasSecure || secureInput { return .protectedField }
        let profile = configuration.profiles.profile(forBundleIdentifier: target.bundleIdentifier)
        // Overrides cannot opt terminals or password managers into Edit selection.
        guard !configuration.modelProcessingRestricted,
              let bundleIdentifier = target.bundleIdentifier, !bundleIdentifier.isEmpty,
              SelectionEditGate.permitsEditing(profile: profile),
              SelectionEditGate.permitsEditing(profile: ProfileResolver().profile(forBundleIdentifier: bundleIdentifier)),
              !configuration.textRepair.excludedApplications.contains(where: {
                  $0.caseInsensitiveCompare(bundleIdentifier) == .orderedSame
              })
        else { return .disabledInApplication(target.applicationName) }
        return nil
    }

    static func capture(_ captured: InsertionTarget, configuration: DictationConfiguration) async -> Result<CapturedSelection, Failure> {
        await capture(captured, configuration: configuration, readSnapshot: snapshot(of:))
    }

    /// Some web editors expose a range without its text. The diagnostic can reproduce that one
    /// missing attribute while the target, clipboard transaction, selection checks and paste stay live.
    static func capture(_ captured: InsertionTarget, configuration: DictationConfiguration,
                        readSnapshot: (AXUIElement) -> SelectedTextSnapshot) async -> Result<CapturedSelection, Failure> {
        if let failure = gate(captured, configuration: configuration) { return .failure(failure) }
        var target = captured
        // Chromium and Electron build their Accessibility tree only once asked, a moment after the first query.
        for _ in 0..<4 where target.focusedElement == nil {
            try? await Task.sleep(nanoseconds: 100_000_000)
            if let completed = target.withFocusedElement() { target = completed }
        }
        guard let element = target.focusedElement else { return .failure(.noFocusedField) }
        if let failure = gate(target, configuration: configuration) { return .failure(failure) }
        AXUIElementSetMessagingTimeout(element, messagingTimeout)
        if Accessibility.describe(element, processIdentifier: target.processIdentifier).isSecure { return .failure(.protectedField) }
        let snapshot = readSnapshot(element)
        let selected: String
        let method: CapturedSelection.Method
        if let text = snapshot.text, snapshot.hasSelection, !text.isEmpty {
            selected = text
            method = .accessibility
        } else if snapshot.length == 0 {
            // Accessibility reports an empty selection outright; a copy would only take the current line.
            return .failure(.noSelection)
        } else if target.isChromiumBased {
            switch await copySelection(in: target) {
            case .selection(let text):
                selected = text
                method = .copy
            case .emptySelectionCopy, .clipboardUnchanged, .noText:
                return .failure(.noSelection)
            }
        } else {
            return .failure(.noSelection)
        }
        guard selected.count <= maximumSelectionCharacters else { return .failure(.selectionTooLong(maximumSelectionCharacters)) }
        // The copy took time. The user may have moved on before it finished.
        guard target.resolvedFocusedElement() != nil else { return .failure(.noFocusedField) }
        return .success(CapturedSelection(target: target, text: selected, snapshot: snapshot, method: method))
    }

    static func snapshot(of element: AXUIElement) -> SelectedTextSnapshot {
        let range = Accessibility.selectedRange(element)
        return SelectedTextSnapshot(location: range.map { $0.location }, length: range.map { $0.length },
                                    text: Accessibility.string(element, kAXSelectedTextAttribute))
    }

    /// Checks, just before the paste, that the captured field still has focus and the selection is the captured one.
    static func replacementVerdict(for selection: CapturedSelection) async -> SelectionReplacementCheck.Verdict {
        let element = selection.target.resolvedFocusedElement()
        if let element { AXUIElementSetMessagingTimeout(element, messagingTimeout) }
        let current = element.map(snapshot(of:))
        let verdict = SelectionReplacementCheck.verdict(isSameField: element != nil, captured: selection.snapshot, current: current)
        guard verdict == .proceed, selection.method == .copy else { return verdict }
        // A range can stay put while its text changes. Verify the copied words again before replacing them.
        if let text = current?.text, !text.isEmpty { return text == selection.text ? .proceed : .selectionChanged }
        let copied = await copySelection(in: selection.target)
        guard selection.target.isStillFocused() else { return .focusMoved }
        return copied == .selection(selection.text) ? .proceed : .selectionChanged
    }

    /// Posts Command-C, waits for the clipboard to change, reads it, and puts the previous clipboard back.
    private static func copySelection(in target: InsertionTarget) async -> SelectionCopyInspection.Outcome {
        let pasteboard = NSPasteboard.general
        let system = SystemPasteboard()
        let before = pasteboard.changeCount
        let saved = system.takeSnapshot()
        // Taking the snapshot can wait on another application's promised data, which may itself have copied.
        guard !Task.isCancelled, let field = target.resolvedFocusedElement(),
              TranscriptRepairPermission.hasUnprotectedSubrole(field), pasteboard.changeCount == before
        else { return .clipboardUnchanged }
        TextInserter.postKey(VirtualKey.letterC, flags: .maskCommand)
        // Contents arriving from another device also move the change count. Only a copy made here is the selection.
        func hasCopied() -> Bool { pasteboard.changeCount != before && !pasteboard.holdsContentsFromAnotherDevice }
        let deadline = monotonicSeconds() + copyTimeout
        while !hasCopied(), monotonicSeconds() < deadline {
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
        let after = pasteboard.changeCount
        guard hasCopied() else { return .clipboardUnchanged }
        let outcome = SelectionCopyInspection.inspect(
            changeCountBefore: before, changeCountAfter: after, string: pasteboard.string(forType: .string),
            editorData: pasteboard.data(forType: NSPasteboard.PasteboardType(SelectionCopyInspection.editorDataType)))
        // Restore only over the copy this capture caused, never over something the user copied since.
        if pasteboard.changeCount == after { system.restore(saved) }
        return outcome
    }
}
