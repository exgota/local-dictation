import AppKit
import Carbon.HIToolbox
import DictationCore

/// The status item's menu, in four groups: dictation actions, the pause control, app items, then Quit alone. Every row
/// carries an SF Symbol, so the symbol column stands where an empty checkmark gutter would otherwise be. Disabled amber
/// rows at the top say why the shortcuts stopped working while another app holds secure input, and why the last thing
/// asked for did not happen.
@MainActor enum StatusMenu {
    struct State {
        var recording = false
        /// The dictation key, shown as a quiet hint beside Start Dictation. A lone modifier such as fn cannot be a key
        /// equivalent, and a real one would also fire from the open menu.
        var trigger: TriggerKey = .function
        var pasteChord: KeyChord? = .defaultRepaste
        var pauseChord: KeyChord?
        /// A model can edit selected text under the current settings, so the menu offers Edit Selection.
        var offersEditSelection = false
        var editShortcut: RecordedShortcut?
        var canPaste = false
        /// History is on, or it still holds dictations saved before it was turned off.
        var showsHistory = false
        var paused = false
        /// The application using secure input, which keeps every shortcut from reaching the app.
        var secureInput: SecureInputMonitor.Holder?
        /// Why the last thing the user asked for did not happen.
        var failure: String?
        var hasPendingUpdate = false
    }

    /// The SF Symbol on each row.
    enum Symbol {
        static let start = "mic"
        static let stop = "stop.circle.fill"
        static let editSelection = "pencil.line"
        static let paste = "doc.on.clipboard"
        static let history = "clock"
        static let pause = "pause.circle"
        static let resume = "play.circle"
        static let update = "arrow.down.circle"
        static let settings = "gearshape"
        static let quit = "power"
        static let blocked = "lock.fill"
        static let failure = "exclamationmark.triangle.fill"
    }

    static let failureTitle = "Last Action Not Completed"
    /// A longer sentence continues on another line rather than widening the menu.
    static let failureLineLength = 38

    static func populate(_ menu: NSMenu, state: State, target: AnyObject?) {
        menu.removeAllItems()
        menu.minimumWidth = 252
        menu.autoenablesItems = false
        // No row has a checkmark, so no row reserves its column.
        menu.showsStateColumn = false
        if let holder = state.secureInput {
            menu.addItem(blockedItem(holder))
            menu.addItem(.separator())
        }
        if let failure = state.failure {
            menu.addItem(failureItem(failure))
            menu.addItem(.separator())
        }
        // The menu starts and stops dictation even while shortcuts are paused or blocked: pausing and secure input stop
        // only the keys, not `DictationController.toggle()`.
        let dictation = item(state.recording ? "Stop Dictation" : "Start Dictation",
                             symbol: state.recording ? Symbol.stop : Symbol.start, #selector(ApplicationDelegate.toggleDictation))
        if state.recording { dictation.image = tinted(Symbol.stop, [.white, .systemRed]) }
        // A hint teaches a key only while the key works.
        let keysWork = !state.paused && state.secureInput == nil
        if keysWork { dictation.badge = NSMenuItemBadge(string: triggerHint(state.trigger)) }
        menu.addItem(dictation)
        if state.offersEditSelection {
            let edit = item("Edit Selection", symbol: Symbol.editSelection, #selector(ApplicationDelegate.toggleEditSelection))
            switch state.editShortcut {
            case .key(let chord):
                // A chord with fn, or on a key AppKit cannot name, is shown the way the dictation key is.
                if !setShortcut(chord, on: edit), keysWork { edit.badge = NSMenuItemBadge(string: chord.displayName) }
            case .modifiers(let chord):
                if keysWork { edit.badge = NSMenuItemBadge(string: chord.displayName) }
            case nil: break
            }
            // An edit cannot start during a recording, and Stop Dictation finishes a spoken instruction.
            edit.isEnabled = !state.recording
            menu.addItem(edit)
        }
        let paste = item("Paste Last Text", symbol: Symbol.paste, #selector(ApplicationDelegate.repasteLastTranscript))
        setShortcut(state.pasteChord, on: paste)
        paste.isEnabled = state.canPaste
        menu.addItem(paste)
        if state.showsHistory { menu.addItem(item("History…", symbol: Symbol.history, #selector(ApplicationDelegate.showHistory))) }
        menu.addItem(.separator())
        let pause = item(state.paused ? "Resume Shortcuts" : "Pause Shortcuts", symbol: state.paused ? Symbol.resume : Symbol.pause,
                         #selector(ApplicationDelegate.togglePause))
        setShortcut(state.pauseChord, on: pause)
        menu.addItem(pause)
        menu.addItem(.separator())
        if state.hasPendingUpdate {
            menu.addItem(item("Install Update…", symbol: Symbol.update, #selector(ApplicationDelegate.checkForUpdates)))
        }
        let settings = item("Settings…", symbol: Symbol.settings, #selector(ApplicationDelegate.showSettings))
        settings.keyEquivalent = ","
        menu.addItem(settings)
        menu.addItem(.separator())
        let quit = item("Quit Local Dictation", symbol: Symbol.quit, #selector(NSApplication.terminate(_:)))
        quit.keyEquivalent = "q"
        menu.addItem(quit)
        for item in menu.items where item.action != nil {
            item.target = item.action == #selector(NSApplication.terminate(_:)) ? NSApp : target
        }
    }

    /// The dictation key as the hint names it: “fn”, “Right ⌥”, or a chord such as “⌃F5”.
    static func triggerHint(_ trigger: TriggerKey) -> String {
        switch trigger {
        case .function: "fn"
        case .rightOption: "Right ⌥"
        case .rightCommand: "Right ⌘"
        case .key(let chord): chord.displayName
        }
    }

    /// A disabled row naming the application that holds secure input, with how it clears.
    private static func blockedItem(_ holder: SecureInputMonitor.Holder) -> NSMenuItem {
        let title = "Shortcuts Blocked by " + (holder.knownApplicationName ?? "Secure Input")
        let blocked = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        blocked.image = tinted(Symbol.blocked, [.systemOrange])
        blocked.subtitle = "Resumes when secure input ends."
        blocked.isEnabled = false
        keepImageVisible(blocked)
        return blocked
    }

    /// A disabled row with the reason below its title.
    private static func failureItem(_ reason: String) -> NSMenuItem {
        let failure = NSMenuItem(title: failureTitle, action: nil, keyEquivalent: "")
        failure.image = tinted(Symbol.failure, [.white, .systemOrange])
        failure.subtitle = wrapped(reason, lineLength: failureLineLength)
        failure.isEnabled = false
        keepImageVisible(failure)
        return failure
    }

    /// `text` with each sentence starting its own line, and broken between words into lines of at most `lineLength`
    /// characters.
    static func wrapped(_ text: String, lineLength: Int) -> String {
        var lines: [String] = []
        var startsSentence = true
        for word in text.split(separator: " ") {
            if !startsSentence, let line = lines.last, line.count + 1 + word.count <= lineLength {
                lines[lines.count - 1] = line + " " + word
            } else {
                lines.append(String(word))
            }
            startsSentence = word.hasSuffix(".")
        }
        return lines.joined(separator: "\n")
    }

    private static func item(_ title: String, symbol: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        keepImageVisible(item)
        return item
    }

    /// `NSMenuItemImageVisibility.visible`. The property is set by key because the macOS 26 SDK, which can still build
    /// this app, does not declare it.
    static let visibleImage = 1
    static let imageVisibilityKey = "preferredImageVisibility"

    /// From macOS 27, AppKit hides menu item images unless the item asks to show them. The symbol column is part of this
    /// menu's design, so every row asks.
    private static func keepImageVisible(_ item: NSMenuItem) {
        guard #available(macOS 27.0, *), item.responds(to: NSSelectorFromString("setPreferredImageVisibility:")) else { return }
        item.setValue(visibleImage, forKey: imageVisibilityKey)
    }

    /// A symbol drawn in `colors`, one per layer, rather than the menu's text color. A disabled row keeps the colors,
    /// so the amber lock still reads as a warning.
    private static func tinted(_ symbol: String, _ colors: [NSColor]) -> NSImage? {
        NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: colors))
    }

    /// Shows `chord` as the row's key equivalent. False when AppKit cannot express it.
    @discardableResult private static func setShortcut(_ chord: KeyChord?, on item: NSMenuItem) -> Bool {
        guard let chord, let equivalent = keyEquivalent(for: chord.keyCode),
              chord.modifiers.subtracting([.control, .option, .shift, .command]).isEmpty else { return false }
        item.keyEquivalent = equivalent
        var modifiers: NSEvent.ModifierFlags = []
        if chord.modifiers.contains(.control) { modifiers.insert(.control) }
        if chord.modifiers.contains(.option) { modifiers.insert(.option) }
        if chord.modifiers.contains(.shift) { modifiers.insert(.shift) }
        if chord.modifiers.contains(.command) { modifiers.insert(.command) }
        item.keyEquivalentModifierMask = modifiers
        return true
    }

    private static func keyEquivalent(for keyCode: UInt16) -> String? {
        guard !VirtualKey.modifierKeys.contains(keyCode) else { return nil }
        let special: [Int: Int] = [
            kVK_Space: 0x20, kVK_Return: 0x0D, kVK_Tab: 0x09, kVK_Delete: 0x08, kVK_Escape: 0x1B,
            kVK_ForwardDelete: NSDeleteFunctionKey, kVK_LeftArrow: NSLeftArrowFunctionKey,
            kVK_RightArrow: NSRightArrowFunctionKey, kVK_UpArrow: NSUpArrowFunctionKey,
            kVK_DownArrow: NSDownArrowFunctionKey, kVK_Home: NSHomeFunctionKey, kVK_End: NSEndFunctionKey,
            kVK_PageUp: NSPageUpFunctionKey, kVK_PageDown: NSPageDownFunctionKey,
        ]
        if let scalar = special[Int(keyCode)].flatMap(UnicodeScalar.init) { return String(scalar) }
        if let name = VirtualKey.functionKeys[keyCode], let number = Int(name.dropFirst()),
           let scalar = UnicodeScalar(NSF1FunctionKey + number - 1) { return String(scalar) }
        let name = KeyDisplayNames.name(of: keyCode).lowercased()
        return name.unicodeScalars.count == 1 && name.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) } ? name : nil
    }
}

extension DictationConfiguration {
    /// Whether any model could edit a selection under these settings, before the focused app is considered. It follows
    /// `TranscriptRepairPermission.consent`: the provider the task sends to, or else Apple Intelligence where the task
    /// may use it.
    func permitsSelectionEditing(availability: AppleIntelligenceAvailability) -> Bool {
        guard !modelProcessingRestricted else { return false }
        if destination(for: .selectionEdit) != nil { return true }
        return availability == .available && (selectionEdit.mode != .cloud || selectionEdit.offlineFallback)
    }
}
