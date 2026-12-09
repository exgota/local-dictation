import AppKit
import ApplicationServices
import Carbon.HIToolbox
import DictationCore
import TextProcessing

/// Follows the field a dictation was inserted into, for about a minute, to see whether the user corrects a word.
///
/// The observer holds one timer while it follows a field and none otherwise. It reads the field once a second and
/// shortly after each key press, and stops when `CorrectionObservation` concludes, when another dictation starts, or
/// when it is cancelled. It reports each conclusion, which may hold an edit or a passage the user chose to keep. It
/// never reads a field other than the one the text went into, and it reports nothing once another application holds
/// Secure Event Input.
@MainActor final class CorrectionObserver {
    /// Access to the dictated field. The accessors cross process boundaries, so each returns nil instead of waiting on
    /// an application that does not answer.
    struct Field {
        /// Secure Event Input is on, or the field turned out to be a password field. The observation is discarded.
        var isProtected: @MainActor () -> Bool
        var isFocused: @MainActor () -> Bool
        /// The length of the text and the selection, both in UTF-16 units. Nil when the field did not answer.
        var measure: @MainActor () -> (characterCount: Int?, selection: Range<Int>?)?
        var value: @MainActor () -> String?
    }

    struct Source: Equatable {
        var applicationName: String?
        var bundleIdentifier: String?
        /// Words the acoustic booster replaced in the inserted text. An edit that removes one blocks it.
        var boostedReplacements: [VocabularyBoostReplacement] = []
    }

    private struct Session {
        let identifier = UUID()
        var observation: CorrectionObservation
        let field: Field
        let source: Source
        var characterCount: Int?
        var selection: Range<Int>?
        var value: String?
        /// A key was pressed since the text was last read. Typing over a selection can change the text and leave its
        /// length and the insertion point where they were.
        var hasUnreadKeyPress = false
    }

    private let clock: @MainActor () -> TimeInterval
    private let pollInterval: TimeInterval
    private let keystrokeDelay: TimeInterval
    private let maximumFieldLength: Int
    private let onConclusion: @MainActor (CorrectionObservation.Conclusion, Source) -> Void
    private var session: Session?
    private var pollTimer: Timer?
    private var keystrokeTimer: Timer?

    /// `keystrokeDelay` must exceed the observation's keystroke latency, so that the reading after the last key
    /// press counts as showing it.
    init(
        clock: @escaping @MainActor () -> TimeInterval = monotonicSeconds, pollInterval: TimeInterval = 1,
        keystrokeDelay: TimeInterval = 0.2, maximumFieldLength: Int = CorrectionObservation.Limits().maximumFieldLength,
        onConclusion: @escaping @MainActor (CorrectionObservation.Conclusion, Source) -> Void
    ) {
        self.clock = clock
        self.pollInterval = pollInterval
        self.keystrokeDelay = keystrokeDelay
        self.maximumFieldLength = maximumFieldLength
        self.onConclusion = onConclusion
    }

    isolated deinit {
        invalidateTimers()
    }

    var isObserving: Bool { session != nil }
    /// True while a timer is scheduled. False whenever nothing is being followed.
    var hasScheduledTimer: Bool { pollTimer != nil || keystrokeTimer != nil }

    /// Starts following `field` for corrections to `insertedText`. An observation already running is discarded.
    func begin(insertedText: String, field: Field, source: Source, limits: CorrectionObservation.Limits = .init()) {
        cancel()
        guard !field.isProtected(),
              let observation = CorrectionObservation(insertedText: insertedText, startedAt: clock(), limits: limits)
        else { return }
        session = Session(observation: observation, field: field, source: source)
        let timer = Timer(timeInterval: pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        timer.tolerance = pollInterval / 4
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
        sample()
    }

    /// A key reached the focused application. The field is read once typing pauses, so the reading shows every key.
    func keyPressed(isCommit: Bool, at time: TimeInterval) {
        guard session != nil else { return }
        session?.observation.keyPressed(isCommit: isCommit, at: time)
        session?.hasUnreadKeyPress = true
        keystrokeTimer?.invalidate()
        let timer = Timer(timeInterval: keystrokeDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.keystrokeTimer = nil
                self?.sample()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        keystrokeTimer = timer
    }

    /// Another dictation is starting. The timers stop at once, and the last reading is taken on the next turn of the
    /// main run loop, so starting the recording never waits on another application.
    func dictationStarted() {
        guard let identifier = session?.identifier else { return }
        invalidateTimers()
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.session?.identifier == identifier else { return }
                self.concludeBeforeInsertion()
            }
        }
    }

    /// Text is about to be inserted. The observation ends on a reading taken now, before that text can be mistaken
    /// for an edit by the user.
    func concludeBeforeInsertion() {
        guard var current = session else { return }
        guard !current.field.isProtected() else { return cancel() }
        let reading = read(&current)
        finish(current.observation.concludeForDictation(reading: reading, at: clock()), source: current.source)
    }

    /// Stops following the field and discards what was seen.
    func cancel() {
        invalidateTimers()
        session = nil
    }

    /// Takes one reading. Called by the timers.
    func sample() {
        guard var current = session else { return }
        guard !current.field.isProtected() else { return cancel() }
        let reading = read(&current)
        let conclusion = current.observation.record(reading, at: clock())
        session = current
        if let conclusion { finish(conclusion, source: current.source) }
    }

    private func finish(_ conclusion: CorrectionObservation.Conclusion, source: Source) {
        cancel()
        let finding = conclusion.edit != nil ? "edit found" : conclusion.keptPassage != nil ? "text kept" : "no edit"
        dictationLog.notice("correction observation ended: \(conclusion.ending.rawValue), \(finding)")
        onConclusion(conclusion, source)
    }

    private func invalidateTimers() {
        pollTimer?.invalidate()
        pollTimer = nil
        keystrokeTimer?.invalidate()
        keystrokeTimer = nil
    }

    /// Reads the length and selection first, and the text only when one of them moved or a key was pressed, so a long
    /// document is not copied on every reading.
    private func read(_ session: inout Session) -> FieldReading {
        let isFocused = session.field.isFocused()
        guard let measurement = session.field.measure(), (measurement.characterCount ?? 0) <= maximumFieldLength else {
            session.value = nil
            return FieldReading(isFocused: isFocused, value: nil)
        }
        let isUnchanged = !session.hasUnreadKeyPress && measurement.characterCount != nil && measurement.selection != nil
            && session.value != nil && measurement.characterCount == session.characterCount
            && measurement.selection == session.selection
        if !isUnchanged {
            session.value = session.field.value()
            session.hasUnreadKeyPress = false
        }
        session.characterCount = measurement.characterCount
        session.selection = measurement.selection
        return FieldReading(isFocused: isFocused, value: session.value, insertionPoint: measurement.selection?.upperBound)
    }
}

extension CorrectionObserver {
    /// Follows the field for corrections to the text just inserted into `target`. Learning must be turned on, and the
    /// target must pass the protections that text repair observes: no password field, no Secure Event Input, no
    /// password manager, no "Do not insert" profile and no excluded application.
    func follow(
        _ text: String, in target: InsertionTarget, configuration: DictationConfiguration,
        boostedReplacements: [VocabularyBoostReplacement] = []
    ) {
        guard configuration.correctionLearning.isEnabled, configuration.vocabularyCorrectionsEnabled,
              TranscriptRepairPermission.context(for: target, configuration: configuration).permitsRepair,
              let field = AccessibilityCorrectionField(target: target) else { return }
        begin(insertedText: text, field: field.field,
              source: .init(applicationName: target.applicationName, bundleIdentifier: target.bundleIdentifier,
                            boostedReplacements: boostedReplacements))
    }

    /// A key went down and reached the focused application. Return and Enter may send the text.
    func keyDown(_ event: TappedKeyEvent) {
        guard isObserving else { return }
        keyPressed(isCommit: event.keyCode == VirtualKey.carriageReturn || event.keyCode == VirtualKey.keypadEnter, at: event.time)
    }
}

/// The Accessibility element a dictation was inserted into, read for `CorrectionObserver`. Every call waits at most
/// `messagingTimeout` for the application to answer.
@MainActor final class AccessibilityCorrectionField {
    private static let messagingTimeout: Float = 0.2

    private let target: InsertionTarget
    private let application: AXUIElement
    private var element: AXUIElement
    private var foundSecureField = false

    /// Nil when the target has no focused element, when that element is a password field, or when its text cannot be
    /// read.
    init?(target: InsertionTarget) {
        guard target.setupTextTarget == nil, !target.wasSecure, let element = target.resolvedFocusedElement() else { return nil }
        let description = Accessibility.describe(element, processIdentifier: target.processIdentifier)
        guard !description.isSecure, description.isValueReadable else { return nil }
        self.target = target
        self.element = element
        application = AXUIElementCreateApplication(target.processIdentifier)
        AXUIElementSetMessagingTimeout(application, Self.messagingTimeout)
        AXUIElementSetMessagingTimeout(element, Self.messagingTimeout)
    }

    var field: CorrectionObserver.Field {
        .init(isProtected: { [self] in foundSecureField || IsSecureEventInputEnabled() }, isFocused: { [self] in isFocused() },
              measure: { [self] in measure() }, value: { [self] in Accessibility.string(element, kAXValueAttribute) })
    }

    /// Web views replace the focused object while it keeps focus. A replacement is followed only when it passes the
    /// same identity check as an insertion.
    private func isFocused() -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier,
              let focused = Accessibility.element(application, kAXFocusedUIElementAttribute) else { return false }
        if CFEqual(focused, element) { return true }
        guard let replacement = target.resolvedFocusedElement() else { return false }
        guard Accessibility.string(replacement, kAXSubroleAttribute) != kAXSecureTextFieldSubrole else {
            foundSecureField = true
            return false
        }
        AXUIElementSetMessagingTimeout(replacement, Self.messagingTimeout)
        element = replacement
        return true
    }

    private func measure() -> (characterCount: Int?, selection: Range<Int>?)? {
        let attributes = [kAXNumberOfCharactersAttribute, kAXSelectedTextRangeAttribute] as CFArray
        var result: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, attributes, [], &result) == .success, let result else { return nil }
        let values = result as [AnyObject]
        guard values.count == 2 else { return nil }
        var selection: Range<Int>?
        var range = CFRange()
        if CFGetTypeID(values[1]) == AXValueGetTypeID(), AXValueGetValue(values[1] as! AXValue, .cfRange, &range),
           range.location >= 0, range.length >= 0 {
            selection = range.location..<(range.location + range.length)
        }
        return ((values[0] as? NSNumber)?.intValue, selection)
    }
}
