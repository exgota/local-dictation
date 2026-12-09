import Foundation

/// A keyboard event as seen by the event tap. Times are seconds on a monotonic clock.
public enum HotkeyInput: Equatable, Sendable {
    case flagsChanged(keyCode: UInt16, flags: UInt64, time: TimeInterval)
    case keyDown(keyCode: UInt16, flags: UInt64, isRepeat: Bool, time: TimeInterval)
    case keyUp(keyCode: UInt16, flags: UInt64, time: TimeInterval)
    /// The tap captured Command-Return while an ordinary dictation was recording or on its way.
    case stopAndSubmit
    /// A deadline requested with `HotkeyAction.scheduleDeadline` has passed.
    case deadlineElapsed(time: TimeInterval)
}

/// What the dictation controller should do in response to keyboard input.
public enum HotkeyAction: Equatable, Sendable {
    /// Toggle mode: a clean press and release of the trigger, however long the trigger was held.
    case toggle
    /// Hold and double-tap-lock modes: the trigger went down cleanly.
    case holdBegan
    /// Hold and double-tap-lock modes: the trigger was released. After a quick tap in double-tap-lock mode,
    /// `.holdEnded` instead comes when the deadline passes or another key goes down.
    case holdEnded
    /// Another key joined the held trigger, so the press is a keyboard chord. The controller discards the recording.
    case holdInterrupted
    /// Double-tap-lock mode: a second tap locked the running recording on.
    case lockBegan
    /// Double-tap-lock mode: a clean press and release of the trigger ended the locked recording.
    case lockEnded
    case stopAndSubmit(chord: KeyChord)
    case escapePressed
    case repasteRequested
    case pauseToggled
    /// The Edit Mode chord went down: start editing the selection, or finish the instruction being recorded.
    case editRequested
    /// The Edit Mode chord was released after being held at least `editHoldDuration`, so the press was a hold.
    case editHoldEnded
    /// A modifier-only edit chord went down. Recording may begin while the chord is being disambiguated.
    case modifierEditBegan
    case modifierEditReleased(held: Bool)
    case modifierEditCancelled
    /// The caller feeds `.deadlineElapsed` at or after this time.
    case scheduleDeadline(TimeInterval)
}

public struct HotkeyConfiguration: Equatable, Sendable {
    public var trigger: TriggerKey
    public var mode: TriggerMode
    public var repasteChord: KeyChord?
    public var pauseChord: KeyChord?
    /// A second ordinary key that acts exactly like the trigger, so that a mouse button mapped to that key in the mouse's
    /// own software starts and stops dictation too.
    public var additionalTrigger: KeyChord?
    /// Starts Edit Mode, which rewrites the selected text by a spoken instruction. Nil when unassigned.
    public var editChord: KeyChord?
    public var editModifierChord: ModifierChord?
    public var stopAndSubmitOnCommandReturn: Bool

    public init(
        trigger: TriggerKey, mode: TriggerMode, repasteChord: KeyChord?, pauseChord: KeyChord?,
        additionalTrigger: KeyChord? = nil, editChord: KeyChord? = nil, editModifierChord: ModifierChord? = nil,
        stopAndSubmitOnCommandReturn: Bool = false
    ) {
        self.trigger = trigger
        self.mode = mode
        self.repasteChord = repasteChord
        self.pauseChord = pauseChord
        self.additionalTrigger = additionalTrigger
        self.editChord = editChord
        self.editModifierChord = editModifierChord
        self.stopAndSubmitOnCommandReturn = stopAndSubmitOnCommandReturn
    }
}

/// Turns raw key events into dictation actions. The machine performs no I/O and takes every time from its input, so
/// synthetic events can drive it in tests.
///
/// A trigger press is clean when no other modifier is held as it goes down and no other key is pressed before it is
/// released. Only clean presses count, so the trigger's own shortcuts (Fn-arrow, Fn-F, Right Option-letter) keep working.
public struct HotkeyStateMachine: Sendable {
    /// Longest press that still counts as a tap for double-tap-lock.
    public static let tapDuration: TimeInterval = 0.3
    /// Longest gap between the two taps of a double tap.
    public static let doubleTapInterval: TimeInterval = 0.35
    /// Shortest press of the Edit Mode chord that counts as a hold, so its release finishes the instruction.
    public static let editHoldDuration: TimeInterval = 0.5

    public var configuration: HotkeyConfiguration {
        didSet {
            if configuration.trigger != oldValue.trigger || configuration.mode != oldValue.mode
                || configuration.additionalTrigger != oldValue.additionalTrigger
            {
                resetTrigger()
            }
            if configuration.editChord != oldValue.editChord { editPressStart = nil }
            if configuration.editModifierChord != oldValue.editModifierChord { modifierEditPressStart = nil }
        }
    }
    /// While paused, only Escape and the pause chord produce actions.
    public var isPaused = false

    private enum Session: Equatable {
        case idle
        case holding
        case awaitingSecondTap(deadline: TimeInterval)
        /// `armed` becomes true once the press that locked the recording is released.
        case locked(armed: Bool)
    }

    private enum TriggerPress {
        case released
        case unclean
        case clean(startTime: TimeInterval)

        var isDown: Bool {
            if case .released = self { return false }
            return true
        }
    }

    private var awaitingCommandReturn = false
    private var pressedModifiers: Set<UInt16> = []
    private var triggerPress: TriggerPress = .released
    private var session: Session = .idle
    /// When the Edit Mode chord went down, while it is held.
    private var editPressStart: TimeInterval?
    private var modifierEditPressStart: TimeInterval?
    private var modifierEditBlocked = false

    public init(configuration: HotkeyConfiguration) {
        self.configuration = configuration
    }

    /// Forgets any hold, lock or pending second tap, for when the controller ended the dictation by other means. The
    /// state of the physical keys is kept.
    public mutating func resetSession() {
        awaitingCommandReturn = false
        session = .idle
    }

    public mutating func resetKeyPresses() {
        resetTrigger()
        pressedModifiers.removeAll()
        editPressStart = nil
        modifierEditPressStart = nil
        modifierEditBlocked = false
    }

    private mutating func resetTrigger() {
        awaitingCommandReturn = false
        session = .idle
        triggerPress = .released
    }

    public mutating func handle(_ input: HotkeyInput) -> [HotkeyAction] {
        switch input {
        case .stopAndSubmit:
            if triggerPress.isDown { triggerPress = .unclean }
            resetSession()
            return [.stopAndSubmit(chord: .commandReturn)]
        case .flagsChanged(let keyCode, let flags, let time):
            return handleFlagsChanged(keyCode: keyCode, flags: flags, time: time)
        case .keyDown(let keyCode, let flags, let isRepeat, let time):
            awaitingCommandReturn = false
            let actions = interruptModifierEdit()
            return actions + handleKeyDown(keyCode: keyCode, flags: flags, isRepeat: isRepeat, time: time)
        case .keyUp(let keyCode, _, let time):
            if let start = editPressStart, keyCode == configuration.editChord?.keyCode {
                editPressStart = nil
                return !isPaused && time - start >= Self.editHoldDuration ? [.editHoldEnded] : []
            }
            guard triggerChord(forKeyCode: keyCode) != nil, triggerPress.isDown else { return [] }
            if awaitingCommandReturn {
                awaitingCommandReturn = false
                let actions = interrupt()
                return actions + release(time: time)
            }
            return release(time: time)
        case .deadlineElapsed(let time):
            if case .awaitingSecondTap(let deadline) = session, time >= deadline {
                session = .idle
                return [.holdEnded]
            }
            return []
        }
    }

    // MARK: Events

    private mutating func handleFlagsChanged(keyCode: UInt16, flags: UInt64, time: TimeInterval) -> [HotkeyAction] {
        let editActions = handleModifierEditFlags(keyCode: keyCode, flags: flags, time: time)
        if editActions.contains(.modifierEditBegan) {
            awaitingCommandReturn = false
            return handleTriggerFlags(keyCode: keyCode, flags: flags, time: time, beginsModifierEdit: true) + editActions
        }
        return editActions + handleTriggerFlags(keyCode: keyCode, flags: flags, time: time)
    }

    private mutating func handleModifierEditFlags(keyCode: UInt16, flags: UInt64, time: TimeInterval) -> [HotkeyAction] {
        guard let chord = configuration.editModifierChord else { return [] }
        let modifiers = ModifierChord.modifiers(flagsChanged: flags)
        if modifiers.isDisjoint(with: chord.modifiers) { modifierEditBlocked = false }
        guard !isPaused else { modifierEditPressStart = nil; return [] }
        if let start = modifierEditPressStart {
            if keyCode == VirtualKey.capsLock || !modifiers.isSubset(of: chord.modifiers) {
                return interruptModifierEdit()
            }
            guard modifiers != chord.modifiers else { return [] }
            modifierEditPressStart = nil
            return [.modifierEditReleased(held: time - start >= Self.editHoldDuration)]
        }
        guard !modifierEditBlocked, modifiers == chord.modifiers,
              EventFlagBits.isModifierDown(keyCode: keyCode, flags: flags) == true else { return [] }
        modifierEditPressStart = time
        return [.modifierEditBegan]
    }

    private mutating func interruptModifierEdit() -> [HotkeyAction] {
        guard modifierEditPressStart != nil else { return [] }
        modifierEditPressStart = nil
        modifierEditBlocked = true
        return [.modifierEditCancelled]
    }

    private mutating func handleTriggerFlags(keyCode: UInt16, flags: UInt64, time: TimeInterval,
                                            beginsModifierEdit: Bool = false) -> [HotkeyAction] {
        guard let isDown = EventFlagBits.isModifierDown(keyCode: keyCode, flags: flags) else { return [] }
        let otherModifiersHeld = !pressedModifiers.subtracting([keyCode]).isEmpty
        if isDown { pressedModifiers.insert(keyCode) } else { pressedModifiers.remove(keyCode) }

        if awaitingCommandReturn {
            awaitingCommandReturn = false
            let actions = interrupt()
            if !isDown && keyCode == configuration.trigger.modifierKeyCode { return actions + release(time: time) }
            return actions
        }
        // A held trigger normally cancels on any second modifier. Give Command its following key
        // so an opted-in hold can finish with Command-Return. Other chords still interrupt.
        if !beginsModifierEdit, configuration.stopAndSubmitOnCommandReturn, session == .holding, isDown,
           keyCode != configuration.trigger.modifierKeyCode,
           keyCode == VirtualKey.command || keyCode == VirtualKey.rightCommand {
            awaitingCommandReturn = true
            return []
        }
        if keyCode == configuration.trigger.modifierKeyCode {
            if isDown && !triggerPress.isDown { return press(time: time, clean: !otherModifiersHeld && !beginsModifierEdit) }
            if !isDown && triggerPress.isDown { return release(time: time) }
            return []
        }
        // Another modifier went down while the trigger is held or a double tap is pending.
        return isDown ? interrupt() : []
    }

    private mutating func handleKeyDown(keyCode: UInt16, flags: UInt64, isRepeat: Bool, time: TimeInterval)
        -> [HotkeyAction]
    {
        if let chord = triggerChord(forKeyCode: keyCode) {
            if isRepeat || triggerPress.isDown { return [] }
            if chord.matches(keyCode: keyCode, flags: flags) { return press(time: time, clean: true) }
        }
        var actions = interrupt()
        guard !isRepeat else { return actions }
        if keyCode == VirtualKey.escape {
            actions.append(.escapePressed)
        } else if configuration.pauseChord?.matches(keyCode: keyCode, flags: flags) == true {
            actions.append(.pauseToggled)
        } else if !isPaused && configuration.repasteChord?.matches(keyCode: keyCode, flags: flags) == true {
            actions.append(.repasteRequested)
        } else if !isPaused && configuration.editChord?.matches(keyCode: keyCode, flags: flags) == true {
            editPressStart = time
            actions.append(.editRequested)
        }
        return actions
    }

    // MARK: Trigger

    /// The ordinary-key trigger, configured or additional, whose key code is `keyCode`.
    private func triggerChord(forKeyCode keyCode: UInt16) -> KeyChord? {
        if let chord = configuration.trigger.chord, chord.keyCode == keyCode { return chord }
        if let chord = configuration.additionalTrigger, chord.keyCode == keyCode { return chord }
        return nil
    }

    private mutating func press(time: TimeInterval, clean: Bool) -> [HotkeyAction] {
        triggerPress = clean ? .clean(startTime: time) : .unclean
        guard !isPaused, clean else { return [] }
        switch configuration.mode {
        case .toggle:
            return []
        case .hold:
            session = .holding
            return [.holdBegan]
        case .doubleTapLock:
            switch session {
            case .awaitingSecondTap(let deadline) where time <= deadline:
                session = .locked(armed: false)
                return [.lockBegan]
            case .locked:
                return []
            default:
                session = .holding
                return [.holdBegan]
            }
        }
    }

    private mutating func release(time: TimeInterval) -> [HotkeyAction] {
        let completedPress = triggerPress
        triggerPress = .released
        guard !isPaused else { return [] }
        switch configuration.mode {
        case .toggle:
            if case .clean = completedPress { return [.toggle] }
            return []
        case .hold:
            guard session == .holding else { return [] }
            session = .idle
            return [.holdEnded]
        case .doubleTapLock:
            switch session {
            case .holding:
                if case .clean(let startTime) = completedPress, time - startTime < Self.tapDuration {
                    let deadline = time + Self.doubleTapInterval
                    session = .awaitingSecondTap(deadline: deadline)
                    return [.scheduleDeadline(deadline)]
                }
                session = .idle
                return [.holdEnded]
            case .locked(armed: false):
                session = .locked(armed: true)
                return []
            case .locked(armed: true):
                guard case .clean = completedPress else { return [] }
                session = .idle
                return [.lockEnded]
            default:
                return []
            }
        }
    }

    /// Another key went down. If the trigger is down, its press is no longer clean. A hold in progress ends with
    /// `.holdInterrupted`, and a pending second tap ends with `.holdEnded`.
    private mutating func interrupt() -> [HotkeyAction] {
        if triggerPress.isDown { triggerPress = .unclean }
        switch session {
        case .holding where triggerPress.isDown:
            session = .idle
            return [.holdInterrupted]
        case .awaitingSecondTap:
            // Typing between the taps: the first tap was not the start of a double tap.
            session = .idle
            return [.holdEnded]
        default:
            return []
        }
    }
}
