import AppKit
import ApplicationServices
import Carbon.HIToolbox
import DictationCore
import TextProcessing
import os

@MainActor struct InsertionTargetAccessibility {
    var frontmostProcessIdentifier: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    var focusedElement: (pid_t) -> AXUIElement? = Accessibility.focusedElement
    var element: (AXUIElement, String) -> AXUIElement? = Accessibility.element
    var fieldSnapshot: (AXUIElement) -> (identity: FocusedFieldIdentity?, isSecure: Bool) = Accessibility.fieldSnapshot
    var selectedRange: (AXUIElement) -> CFRange? = Accessibility.selectedRange
    var textInRange: (AXUIElement, CFRange) -> String? = Accessibility.string(_:forRange:)
    var fieldValue: (AXUIElement) -> String? = { Accessibility.string($0, kAXValueAttribute) }
    var isUnprotectedEditor: @MainActor (AXUIElement) -> Bool = TranscriptRepairPermission.hasUnprotectedSubrole
    var children: (AXUIElement, Int) -> [AXUIElement]? = Accessibility.children
}

/// The application and element that had focus when dictation started.
@MainActor struct InsertionTarget {
    let processIdentifier: pid_t
    let applicationName: String
    let bundleIdentifier: String?
    let focusedElement: AXUIElement?
    let wasSecure: Bool
    let setupTextTarget: SetupTextInsertionTarget?
    private let uniqueCapturedIdentity: FocusedFieldIdentity?
    private let window: AXUIElement?
    private let parent: AXUIElement?
    private let accessibility: InsertionTargetAccessibility

    init(processIdentifier: pid_t, applicationName: String, bundleIdentifier: String?,
         focusedElement: AXUIElement?, wasSecure: Bool = false, setupTextTarget: SetupTextInsertionTarget? = nil,
         accessibility: InsertionTargetAccessibility = .init()) {
        self.processIdentifier = processIdentifier
        self.applicationName = applicationName
        self.bundleIdentifier = bundleIdentifier
        self.focusedElement = focusedElement
        self.setupTextTarget = setupTextTarget
        self.accessibility = accessibility
        let snapshot = focusedElement.map(accessibility.fieldSnapshot)
        self.wasSecure = wasSecure || snapshot?.isSecure == true
        self.window = focusedElement.flatMap { accessibility.element($0, kAXWindowAttribute) }
        self.parent = focusedElement.flatMap { accessibility.element($0, kAXParentAttribute) }
        // A unique match at delivery can be a surviving lookalike. At capture, verify just a sole child.
        if !self.wasSecure, self.window != nil, let parent, let focusedElement,
           let identity = snapshot?.identity, identity.supportsReplacement,
           let children = accessibility.children(parent, 1), children.count == 1, CFEqual(children[0], focusedElement) {
            self.uniqueCapturedIdentity = identity
        } else {
            self.uniqueCapturedIdentity = nil
        }
    }

    /// The same target with the element now focused in its application, for a target whose first query found none. Nil
    /// when the target already has an element, when another application is frontmost, or when the query finds none.
    func withFocusedElement() -> InsertionTarget? {
        guard processIdentifier != getpid(), setupTextTarget == nil, focusedElement == nil,
            accessibility.frontmostProcessIdentifier() == processIdentifier, let element = accessibility.focusedElement(processIdentifier)
        else { return nil }
        return InsertionTarget(
            processIdentifier: processIdentifier, applicationName: applicationName, bundleIdentifier: bundleIdentifier,
            focusedElement: element, wasSecure: wasSecure, accessibility: accessibility)
    }

    /// Identifies the application across dictations: its bundle identifier, or its name when it has none.
    var applicationKey: String { bundleIdentifier ?? applicationName }

    static func current() -> InsertionTarget? {
        guard let application = NSWorkspace.shared.frontmostApplication else { return nil }
        return capture(
            processIdentifier: application.processIdentifier,
            applicationName: application.localizedName ?? "the application", bundleIdentifier: application.bundleIdentifier,
            wasSecure: SecureInputMonitor.currentHolder()?.processIdentifier == application.processIdentifier,
            focusedElement: { Accessibility.focusedElement(of: application.processIdentifier) },
            setupTextTarget: SetupTextInsertionTarget.current)
    }

    /// A setup editor can only belong to this process. Its existence never redirects another application's dictation.
    static func capture(processIdentifier: pid_t, applicationName: String, bundleIdentifier: String?, wasSecure: Bool,
                        focusedElement: () -> AXUIElement?, setupTextTarget: () -> SetupTextInsertionTarget?) -> InsertionTarget {
        let isOwnApplication = processIdentifier == getpid()
        return InsertionTarget(processIdentifier: processIdentifier, applicationName: applicationName,
                               bundleIdentifier: bundleIdentifier, focusedElement: isOwnApplication ? nil : focusedElement(),
                               wasSecure: wasSecure, setupTextTarget: isOwnApplication ? setupTextTarget() : nil)
    }

    /// Returns the current object only after it has been matched to the immutable recording-time target.
    /// An unchanged object retains the original behavior. Replacement objects require a stable window and parent.
    func resolvedFocusedElement() -> AXUIElement? {
        guard accessibility.frontmostProcessIdentifier() == processIdentifier,
            let focusedElement, let now = accessibility.focusedElement(processIdentifier)
        else { return nil }
        let currentWindow = accessibility.element(now, kAXWindowAttribute)
        if let window, let currentWindow, !CFEqual(window, currentWindow) { return nil }
        if CFEqual(focusedElement, now) { return now }
        guard let uniqueCapturedIdentity, let window, let currentWindow, let parent,
            let currentParent = accessibility.element(now, kAXParentAttribute),
            CFEqual(window, currentWindow), CFEqual(parent, currentParent),
            let current = accessibility.fieldSnapshot(now).identity, uniqueCapturedIdentity.matchesReplacement(current),
            let children = accessibility.children(currentParent, 256)
        else { return nil }
        var foundFocusedChild = false
        for child in children {
            if CFEqual(child, now) {
                guard !foundFocusedChild else { return nil }
                foundFocusedChild = true
            } else {
                guard let identity = accessibility.fieldSnapshot(child).identity, identity != current else { return nil }
            }
        }
        // Attribute reads cross process boundaries. Recheck after the sibling scan before accepting its result.
        guard foundFocusedChild,
            let latestWindow = accessibility.element(now, kAXWindowAttribute), CFEqual(window, latestWindow),
            let latestParent = accessibility.element(now, kAXParentAttribute), CFEqual(parent, latestParent),
            accessibility.frontmostProcessIdentifier() == processIdentifier,
            let latest = accessibility.focusedElement(processIdentifier), CFEqual(now, latest)
        else { return nil }
        return now
    }

    /// Sending is irreversible. Require the original AX object in its original window,
    /// and reject protected input before asking the field for any text.
    func submissionElement() -> AXUIElement? {
        guard !wasSecure, !IsSecureEventInputEnabled(), let focusedElement, let window,
              accessibility.frontmostProcessIdentifier() == processIdentifier,
              let now = accessibility.focusedElement(processIdentifier), CFEqual(now, focusedElement),
              let currentWindow = accessibility.element(now, kAXWindowAttribute), CFEqual(window, currentWindow),
              accessibility.isUnprotectedEditor(now) else { return nil }
        return now
    }

    enum SubmissionAnchor {
        case caret(Int)
        /// A web editor may expose its value but no caret. An exact append still proves insertion.
        case value(String)
    }

    func submissionAnchor() -> SubmissionAnchor? {
        guard let element = submissionElement() else { return nil }
        if let range = accessibility.selectedRange(element), range.location >= 0 { return .caret(range.location) }
        return accessibility.fieldValue(element).map(SubmissionAnchor.value)
    }

    func confirmsInsertion(_ text: String, at anchor: SubmissionAnchor?) -> Bool {
        guard !text.isEmpty, let anchor, let element = submissionElement() else { return false }
        switch anchor {
        case .value(let original):
            guard accessibility.fieldValue(element) == original + text else { return false }
        case .caret(let start):
            guard let selection = accessibility.selectedRange(element), selection.length == 0,
                  selection.location >= start, selection.location - start == text.utf16.count else { return false }
            let range = CFRange(location: start, length: text.utf16.count)
            let inserted = accessibility.textInRange(element, range) ?? {
                guard let value = accessibility.fieldValue(element) as NSString?, selection.location <= value.length else { return nil }
                return value.substring(with: NSRange(location: start, length: range.length))
            }()
            guard inserted == text else { return false }
        }
        return submissionElement() != nil
    }

    func isStillFocused() -> Bool { setupTextTarget?.isStillFocused ?? (resolvedFocusedElement() != nil) }
}

/// A process builds one accessibility tree shared by its windows. Do not hold the lock during AX messaging.
final class AccessibilityEnablementCache: Sendable {
    private let processes = OSAllocatedUnfairLock(initialState: [pid_t]())

    func enable(processIdentifier: pid_t, set: (String) -> AXError) {
        let claimed = processes.withLock { identifiers in
            guard !identifiers.contains(processIdentifier) else { return false }
            if identifiers.count == 128 { identifiers.removeFirst() }
            identifiers.append(processIdentifier)
            return true
        }
        guard claimed else { return }
        var result = set("AXManualAccessibility")
        if result == .attributeUnsupported || result == .notImplemented {
            result = set("AXEnhancedUserInterface")
        }
        if result != .success && result != .attributeUnsupported && result != .notImplemented {
            processes.withLock { $0.removeAll { $0 == processIdentifier } }
        }
    }
}

enum Accessibility {
    private static let enablement = AccessibilityEnablementCache()

    static func enableTree(of application: AXUIElement, processIdentifier: pid_t) {
        enablement.enable(processIdentifier: processIdentifier) { attribute in
            AXUIElementSetAttributeValue(application, attribute as CFString, kCFBooleanTrue)
        }
    }

    static func focusedElement(of processIdentifier: pid_t) -> AXUIElement? {
        let application = AXUIElementCreateApplication(processIdentifier)
        if let element = element(application, kAXFocusedUIElementAttribute) { return element }
        enableTree(of: application, processIdentifier: processIdentifier)
        return element(application, kAXFocusedUIElementAttribute)
    }

    /// Caller sets its own messaging timeout. An unsupported subrole is normal; a failed query is not proof of safety.
    static func isUnprotectedEditor(_ element: AXUIElement) -> Bool {
        guard let role = Accessibility.string(element, kAXRoleAttribute) else { return false }
        let editable = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role)
            || Accessibility.isSettable(element, kAXSelectedTextAttribute)
        guard editable else { return false }
        var subrole: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole) {
        case .success:
            guard let name = subrole as? String, name != kAXSecureTextFieldSubrole else { return false }
        case .attributeUnsupported, .noValue: break
        default: return false
        }
        return !IsSecureEventInputEnabled()
    }

    static func children(_ element: AXUIElement, maximumCount: Int) -> [AXUIElement]? {
        let attribute = kAXChildrenAttribute as CFString
        var count = 0
        guard AXUIElementGetAttributeValueCount(element, attribute, &count) == .success else { return nil }
        return childElements(expectedCount: count, maximumCount: maximumCount) { limit in
            var values: CFArray?
            guard AXUIElementCopyAttributeValues(element, attribute, 0, limit, &values) == .success else { return nil }
            return values
        }
    }

    static func childElements(expectedCount: Int, maximumCount: Int = 256, read: (Int) -> CFArray?) -> [AXUIElement]? {
        // Request one extra item so growth between the count and the read also invalidates the scan.
        guard expectedCount > 0, expectedCount <= maximumCount, let values = read(expectedCount + 1),
            CFArrayGetCount(values) == expectedCount else { return nil }
        let children = values as [AnyObject]
        guard children.allSatisfy({ CFGetTypeID($0) == AXUIElementGetTypeID() }) else { return nil }
        return children.map { $0 as! AXUIElement }
    }

    private static let identityAttributes = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXIdentifierAttribute, "AXDOMIdentifier", kAXPlaceholderValueAttribute,
        kAXPositionAttribute, kAXSizeAttribute,
    ]

    /// A single AX request reads the focused field. Unsupported optional strings are common, but a failed read
    /// must never make another child appear distinguishable from the focused field.
    static func fieldSnapshot(_ element: AXUIElement) -> (identity: FocusedFieldIdentity?, isSecure: Bool) {
        var result: CFArray?
        if AXUIElementCopyMultipleAttributeValues(element, identityAttributes as CFArray, [], &result) == .success, let result {
            let snapshot = fieldSnapshot(values: result as [AnyObject])
            if snapshot.identity != nil || snapshot.isSecure { return snapshot }
        }
        return (nil, string(element, kAXSubroleAttribute) == kAXSecureTextFieldSubrole)
    }

    static func fieldSnapshot(values: [AnyObject]) -> (identity: FocusedFieldIdentity?, isSecure: Bool) {
        guard values.count == identityAttributes.count else { return (nil, false) }
        let isSecure = (values[1] as? String) == kAXSecureTextFieldSubrole
        for value in values.prefix(5) where !(value is String) && CFGetTypeID(value) != CFNullGetTypeID() {
            guard CFGetTypeID(value) == AXValueGetTypeID() else { return (nil, isSecure) }
            var error = AXError.success
            guard AXValueGetValue(value as! AXValue, .axError, &error), error == .attributeUnsupported || error == .noValue
            else { return (nil, isSecure) }
        }
        var position = CGPoint.zero
        var size = CGSize.zero
        guard let role = values[0] as? String, !role.isEmpty,
            CFGetTypeID(values[5]) == AXValueGetTypeID(), CFGetTypeID(values[6]) == AXValueGetTypeID(),
            AXValueGetValue(values[5] as! AXValue, .cgPoint, &position), AXValueGetValue(values[6] as! AXValue, .cgSize, &size)
        else { return (nil, isSecure) }
        return (FocusedFieldIdentity(
            role: role, subrole: values[1] as? String, identifier: values[2] as? String,
            domIdentifier: values[3] as? String, placeholder: values[4] as? String,
            frame: CGRect(origin: position, size: size)), isSecure)
    }

    static func describe(_ element: AXUIElement, processIdentifier: pid_t) -> FocusedElementDescription {
        let role = string(element, kAXRoleAttribute)
        let subrole = string(element, kAXSubroleAttribute)
        let textRoles: Set<String> = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole]
        let secureInputHolder = SecureInputMonitor.currentHolder()?.processIdentifier
        return FocusedElementDescription(
            isSecure: subrole == kAXSecureTextFieldSubrole || secureInputHolder == processIdentifier,
            isEditable: role.map(textRoles.contains) == true || isSettable(element, kAXValueAttribute),
            acceptsSelectedTextInsertion: isSettable(element, kAXSelectedTextAttribute),
            isValueReadable: string(element, kAXValueAttribute) != nil)
    }

    static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success, let value,
            CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        return (value as! AXUIElement)
    }

    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    static func integer(_ element: AXUIElement, _ attribute: String) -> Int? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return (value as? NSNumber)?.intValue
    }

    static func selectedRange(_ element: AXUIElement) -> CFRange? {
        var value: CFTypeRef?
        var range = CFRange()
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
            let value, CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetValue(value as! AXValue, .cfRange, &range)
        else { return nil }
        return range
    }

    /// Up to two characters on each side of the selection, for `CursorInsertionFormatter`. Nil when the field does not
    /// expose its selection and length, or reports a selection outside its text, as web views with a stale caret do.
    /// The element answers within 50 ms or the read is abandoned.
    static func surroundings(of element: AXUIElement) -> CursorInsertionFormatter.Surroundings? {
        AXUIElementSetMessagingTimeout(element, 0.05)
        defer { AXUIElementSetMessagingTimeout(element, 0) }
        guard let selection = selectedRange(element), selection.location >= 0, selection.length >= 0,
              let characterCount = integer(element, kAXNumberOfCharactersAttribute),
              selection.location + selection.length <= characterCount else { return nil }
        let beforeStart = max(0, selection.location - 2)
        let afterStart = selection.location + selection.length
        let afterLength = min(2, characterCount - afterStart)
        guard let before = string(element, forRange: CFRange(location: beforeStart, length: selection.location - beforeStart)),
              let after = string(element, forRange: CFRange(location: afterStart, length: afterLength)) else { return nil }
        return .init(before: before, after: after, beginsField: selection.location == 0)
    }

    /// The text in `range`, in UTF-16 units. An empty range reads as an empty string without asking the application.
    static func string(_ element: AXUIElement, forRange range: CFRange) -> String? {
        guard range.length > 0 else { return range.length == 0 ? "" : nil }
        var range = range
        guard let parameter = AXValueCreate(.cfRange, &range) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
                element, kAXStringForRangeParameterizedAttribute as CFString, parameter, &value) == .success
        else { return nil }
        return value as? String
    }

    static func isSettable(_ element: AXUIElement, _ attribute: String) -> Bool {
        var settable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success && settable.boolValue
    }
}

/// Delivers text into one target through the chain chosen by `InjectionPlanner`.
@MainActor final class TextInserter: TextInjecting {
    private let target: InsertionTarget
    private var element: AXUIElement
    private let onLanded: @MainActor () -> Void
    private let clipboardChangeCount: Int

    private init(target: InsertionTarget, element: AXUIElement, clipboardChangeCount: Int,
                 onLanded: @escaping @MainActor () -> Void) {
        self.target = target
        self.element = element
        self.onLanded = onLanded
        self.clipboardChangeCount = clipboardChangeCount
    }

    /// Probes the target's focused element, then inserts `text`, fitted to the characters around the insertion point
    /// by `CursorInsertionFormatter`. Text is never sent to a different element. `profile` defaults to the built-in
    /// profile of the target's application. A text that opens with the saved text of one of `snippets` keeps its letter
    /// case. `onFormatted` receives the text as it is sent, before it lands.
    /// `onLanded` runs after Accessibility confirms arrival, or on the first clipboard read before the clipboard is restored.
    static func insert(
        _ text: String, into target: InsertionTarget, profile: TranscriptProfile? = nil, snippets: [VoiceSnippet] = [],
        clipboardChangeCount: Int? = nil,
        onLanded: @escaping @MainActor () -> Void = {}, onFormatted: @MainActor (String) -> Void = { _ in }
    ) async -> InjectionOutcome {
        let clipboardChangeCount = clipboardChangeCount ?? NSPasteboard.general.changeCount
        guard !Task.isCancelled else { return .cancelled }
        guard !target.wasSecure else { return .refusedSecureField }
        if let setupTextTarget = target.setupTextTarget {
            let outcome = setupTextTarget.insert(text)
            if case .inserted = outcome { onLanded() }
            return outcome
        }
        guard let element = target.resolvedFocusedElement() else {
            return target.focusedElement == nil ? .noEditableFocus : .targetChanged
        }
        let description = Accessibility.describe(element, processIdentifier: target.processIdentifier)
        var decision = InjectionPlanner.decide(
            for: description,
            applicationIgnoresAccessibilityInsertion: applicationsIgnoringAccessibilityInsertion.contains(target.applicationKey))
        if decision == .accessibilityThenPaste, NSPasteboard.general.changeCount == clipboardChangeCount,
           target.isChromiumWebTextArea(element) {
            decision = .paste
        }
        let inserter = TextInserter(target: target, element: element, clipboardChangeCount: clipboardChangeCount, onLanded: onLanded)
        let profile = profile ?? ProfileResolver().profile(forBundleIdentifier: target.bundleIdentifier)
        let formatted = formattedText(text, profile: profile, snippets: snippets,
                                      surroundings: Accessibility.surroundings(of: element))
        onFormatted(formatted)
        return await InjectionChain.run(formatted, decision: decision, injector: inserter)
    }

    static func formattedText(_ text: String, profile: TranscriptProfile, snippets: [VoiceSnippet] = [],
                              surroundings: @autoclosure () -> CursorInsertionFormatter.Surroundings?) -> String {
        CursorInsertionFormatter.format(
            text, surroundings: profile == .terminal ? nil : surroundings(), profile: profile,
            adjustsCapitalization: profile.defaultOptions().capitalizeFirst
                && !VoiceSnippetExpander.opensWithExpansion(text, snippets: snippets),
            isOrdinaryWord: WordLexicon.system.isOrdinaryWord)
    }

    /// Replaces the target's current selection with `text` by paste only, so the application records one change that its
    /// own Undo reverts. No separating space is added. The caller has already checked that the selection is unchanged.
    static func replaceSelection(_ text: String, in target: InsertionTarget, onLanded: @escaping @MainActor () -> Void = {})
        async -> InjectionOutcome
    {
        guard !Task.isCancelled else { return .cancelled }
        guard !target.wasSecure, target.setupTextTarget == nil else { return .refusedSecureField }
        guard let element = target.resolvedFocusedElement() else { return .targetChanged }
        guard !Accessibility.describe(element, processIdentifier: target.processIdentifier).isSecure else { return .refusedSecureField }
        let inserter = TextInserter(target: target, element: element, clipboardChangeCount: NSPasteboard.general.changeCount,
                                    onLanded: onLanded)
        return await InjectionChain.run(text, decision: .paste, injector: inserter)
    }

    /// Applications whose fields accepted an Accessibility insertion and read back unchanged during this session.
    private static var applicationsIgnoringAccessibilityInsertion: Set<String> = []

    func isTargetStillFocused() -> Bool {
        guard let current = target.resolvedFocusedElement() else { return false }
        let description = Accessibility.describe(current, processIdentifier: target.processIdentifier)
        guard !description.isSecure, description.isEditable || description.acceptsSelectedTextInsertion else { return false }
        element = current
        return true
    }

    /// A readable snapshot of the field: its value, length and insertion point. Nil parts mean Accessibility does not
    /// expose them.
    private struct FieldState: Equatable {
        let value: String?
        let characterCount: Int?
        let range: CFRange?

        static func == (left: FieldState, right: FieldState) -> Bool {
            left.value == right.value && left.characterCount == right.characterCount
                && left.range?.location == right.range?.location && left.range?.length == right.range?.length
        }

        var isReadable: Bool { value != nil }
    }

    private func fieldState() -> FieldState {
        FieldState(
            value: Accessibility.string(element, kAXValueAttribute),
            characterCount: Accessibility.integer(element, kAXNumberOfCharactersAttribute),
            range: Accessibility.selectedRange(element))
    }

    /// True when the field shows that `text` arrived since `before`: the value has changed and either the insertion
    /// point sits where the new text ends or the value contains the text. The insertion point and length are read
    /// first, and the full value only once one of them has moved or cannot be read, so a long document is not read in
    /// full on every check.
    private func showsArrival(of text: String, since before: FieldState) -> Bool {
        let range = Accessibility.selectedRange(element)
        let characterCount = Accessibility.integer(element, kAXNumberOfCharactersAttribute)
        if let beforeRange = before.range, let range, let beforeCount = before.characterCount, let characterCount,
            range.location == beforeRange.location, range.length == beforeRange.length, characterCount == beforeCount
        {
            return false
        }
        guard let value = Accessibility.string(element, kAXValueAttribute), value != before.value else { return false }
        if let beforeRange = before.range, range?.location == beforeRange.location + text.utf16.count { return true }
        return value.contains(text)
    }

    /// Checks the field every 20 ms until it shows that `text` arrived or `timeout` passes. Not delivered only when the
    /// field is readable and still exactly as before. Uncertain otherwise.
    private func confirm(
        _ text: String, since before: FieldState, timeout: TimeInterval, clipboardChangeCount: Int
    ) async -> InjectionAttempt {
        let deadline = monotonicSeconds() + timeout
        while true {
            if showsArrival(of: text, since: before) { return .delivered }
            if monotonicSeconds() >= deadline { break }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        // A replaced object can retain an unchanged value even when the replacement received the text.
        // Only the exact object used by this attempt can prove non-delivery; otherwise never retry with paste.
        guard let current = target.resolvedFocusedElement(), CFEqual(element, current) else {
            return .uncertain(clipboard: .writeIfUnchanged(changeCount: clipboardChangeCount))
        }
        return before.isReadable && fieldState() == before
            ? .notDelivered : .uncertain(clipboard: .writeIfUnchanged(changeCount: clipboardChangeCount))
    }

    /// Sets `AXSelectedText` and reads the field back for up to 0.5 s. Some web views accept the call without
    /// inserting; their field reads back unchanged, so the chain can then try paste without inserting twice.
    func insertViaAccessibility(_ text: String) async -> InjectionAttempt {
        let before = fieldState()
        guard AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString) == .success
        else { return .notDelivered }
        let attempt = await confirm(text, since: before, timeout: 0.5, clipboardChangeCount: clipboardChangeCount)
        switch attempt {
        case .delivered: onLanded()
        case .notDelivered: Self.applicationsIgnoringAccessibilityInsertion.insert(target.applicationKey)
        case .uncertain: break
        }
        return attempt
    }

    /// Pastes through the clipboard. Delivered when a process read the clipboard; otherwise uncertain. Where the field
    /// is readable, the previous clipboard is restored as soon as the field shows the text.
    func paste(_ text: String) async -> InjectionAttempt {
        let before = fieldState()
        let transaction = ClipboardPasteTransaction(pasteboard: SystemPasteboard(), clock: monotonicSeconds)
        let outcome = await transaction.paste(
            text, expectedChangeCount: clipboardChangeCount, postPasteShortcut: { Self.postKey(VirtualKey.letterV, flags: .maskCommand) }, onLanded: onLanded,
            showsText: { [self] in before.isReadable && showsArrival(of: text, since: before) })
        switch outcome {
        case .landed:
            return .delivered
        case .writeFailed:
            return .notDelivered
        case .clipboardChanged:
            return .uncertain(clipboard: .preserve)
        case .notRead:
            // The posted Command-V may still be handled late, so the transcript stays on the clipboard (never the
            // previous contents, which a late paste would insert) and nothing else is tried.
            return .uncertain(clipboard: .preserve)
        }
    }

    static func postKey(_ keyCode: UInt16, flags: CGEventFlags) {
        let source = CGEventSource(stateID: .privateState)
        #if MOON_DIAGNOSTICS
        // The live check sends keys to its own fixture only. Look the fixture up before the first event: a lookup between
        // key down and key up can wait on a target that is already waiting for the pasted text from this process.
        var fixtureProcessIdentifier: pid_t?
        if Bundle.main.bundleIdentifier == LiveGUIVerification.bundleIdentifier {
            guard let fixture = LiveGUIVerification.keyboardFixture, fixture.kind != .terminal,
                  (try? fixture.field()) != nil else { return }
            fixtureProcessIdentifier = fixture.pid
        }
        #endif
        for keyDown in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(keyCode), keyDown: keyDown)
            event?.flags = flags
            event?.setIntegerValueField(.eventSourceUserData, value: HotkeyEventTap.syntheticEventMarker)
            #if MOON_DIAGNOSTICS
            if let fixtureProcessIdentifier {
                event?.postToPid(fixtureProcessIdentifier)
                continue
            }
            #endif
            event?.post(tap: .cghidEventTap)
        }
    }

    static func postCommandReturn(_ chord: KeyChord, to processIdentifier: pid_t) -> Bool {
        guard chord == .commandReturn, let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: chord.keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: chord.keyCode, keyDown: false)
        else { return false }
        for event in [down, up] {
            event.flags = .maskCommand
            event.setIntegerValueField(.eventSourceUserData, value: HotkeyEventTap.syntheticEventMarker)
            event.postToPid(processIdentifier)
        }
        return true
    }

    /// `thisMacOnly` keeps Universal Clipboard from offering the text to the user's other devices. It is true for text
    /// the app puts on the clipboard by itself, and false for a copy the user asks for.
    @discardableResult static func placeOnClipboard(
        _ text: String, thisMacOnly: Bool, pasteboard: NSPasteboard = .general
    ) -> Bool {
        pasteboard.prepareForNewContents(with: thisMacOnly ? .currentHostOnly : [])
        return pasteboard.setString(text, forType: .string)
    }

    /// Writes `text` only if nothing was written since `changeCount`, or what was written arrived from another device.
    @discardableResult static func placeOnClipboardIfUnchanged(
        _ text: String, since changeCount: Int, pasteboard: NSPasteboard = .general
    ) -> Bool {
        func mayReplace() -> Bool { pasteboard.changeCount == changeCount || pasteboard.holdsContentsFromAnotherDevice }
        guard mayReplace() else { return false }
        if !pasteboard.holdsContentsFromAnotherDevice, pasteboard.string(forType: .string) == text,
           pasteboard.changeCount == changeCount { return true }
        // Reading promised clipboard data may take time. Recheck immediately before clearing it.
        guard mayReplace() else { return false }
        return placeOnClipboard(text, thisMacOnly: true, pasteboard: pasteboard)
    }
}

extension NSPasteboard {
    /// True when the contents arrived from another device through Universal Clipboard. macOS lists this marker among
    /// the types, so the check fetches no data from the other device.
    var holdsContentsFromAnotherDevice: Bool {
        types?.contains(PasteboardType("com.apple.is-remote-clipboard")) == true
    }
}

/// The general pasteboard, or a private one in tests. The transcript is written with a data provider, so the target's
/// read on Command-V calls back here and confirms the paste.
@MainActor final class SystemPasteboard: NSObject, PasteboardAccessing, NSPasteboardItemDataProvider {
    private let pasteboard: NSPasteboard
    private var onDemandText: String?
    private var onRead: (@MainActor () -> Void)?

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
        super.init()
    }

    var changeCount: Int { pasteboard.changeCount }
    var holdsContentsFromAnotherDevice: Bool { pasteboard.holdsContentsFromAnotherDevice }

    func takeSnapshot() -> [NSPasteboardItem] {
        guard !holdsContentsFromAnotherDevice else { return [] }
        return (pasteboard.pasteboardItems ?? []).map { original in
            let copy = NSPasteboardItem()
            for type in original.types {
                if let data = original.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        }
    }

    func restore(_ snapshot: [NSPasteboardItem]) {
        pasteboard.clearContents()
        if !snapshot.isEmpty { pasteboard.writeObjects(snapshot) }
    }

    func writeOnDemand(_ text: String, onRead: @escaping @MainActor () -> Void) -> (succeeded: Bool, changeCount: Int) {
        onDemandText = text
        self.onRead = onRead
        let changeCount = pasteboard.prepareForNewContents(with: .currentHostOnly)
        let item = NSPasteboardItem()
        item.setDataProvider(self, forTypes: [.string])
        // Clipboard managers that honor the nspasteboard.org conventions skip transient entries without reading them.
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType"))
        let succeeded = pasteboard.writeObjects([item])
        if !succeeded { onDemandText = nil; self.onRead = nil }
        return (succeeded, changeCount)
    }

    func writePlainText(_ text: String) {
        onDemandText = nil
        TextInserter.placeOnClipboard(text, thisMacOnly: true, pasteboard: pasteboard)
    }

    nonisolated func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        // The pasteboard calls this on the main thread, or the block below runs there synchronously.
        nonisolated(unsafe) let item = item
        let provide = {
            MainActor.assumeIsolated {
                guard let onDemandText = self.onDemandText else { return }
                item.setString(onDemandText, forType: type)
                self.onRead?()
            }
        }
        if Thread.isMainThread { provide() } else { DispatchQueue.main.sync(execute: provide) }
    }
}
