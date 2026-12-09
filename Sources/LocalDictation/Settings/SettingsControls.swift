import AppKit
import Carbon.HIToolbox
import DictationCore
import SwiftUI

/// The standard add and remove control that sits under a list.
struct SettingsAddRemoveControl: NSViewRepresentable {
    var removeEnabled: Bool
    let add: () -> Void
    let remove: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(
            images: [NSImage(systemSymbolName: "plus", accessibilityDescription: "Add")!, NSImage(systemSymbolName: "minus", accessibilityDescription: "Remove")!],
            trackingMode: .momentary, target: context.coordinator, action: #selector(Coordinator.clicked(_:)))
        control.segmentStyle = .smallSquare
        return control
    }
    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.parent = self
        control.setEnabled(removeEnabled, forSegment: 1)
    }
    @MainActor final class Coordinator: NSObject {
        var parent: SettingsAddRemoveControl
        init(_ parent: SettingsAddRemoveControl) { self.parent = parent }
        @objc func clicked(_ sender: NSSegmentedControl) {
            if sender.selectedSegment == 0 { parent.add() } else { parent.remove() }
        }
    }
}

/// The same native bezel as the pop-up menus, so the shortcut fields share their fill and corners.
struct SettingsShortcutBezel: NSViewRepresentable {
    let title: String
    let recording: Bool
    let action: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: title, target: context.coordinator, action: #selector(Coordinator.clicked))
        button.bezelStyle = .push
        return button
    }
    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.parent = self
        button.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.systemFontSize),
            .foregroundColor: recording ? NSColor.white : NSColor.labelColor,
        ])
        button.bezelColor = recording ? .controlAccentColor : nil
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSButton, context: Context) -> CGSize? {
        CGSize(width: 140, height: nsView.intrinsicContentSize.height)
    }
    @MainActor final class Coordinator: NSObject {
        var parent: SettingsShortcutBezel
        init(_ parent: SettingsShortcutBezel) { self.parent = parent }
        @objc func clicked() { parent.action() }
    }
}


/// Read-only selectable text that reports its selection, so a misheard word can become a correction.
struct HistorySelectableText: NSViewRepresentable {
    let text: String
    var identity: Int64?
    @Binding var selection: String

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.autohidesScrollers = true
        let view = scroll.documentView as! NSTextView
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.font = .systemFont(ofSize: 13)
        view.textColor = .labelColor
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.delegate = context.coordinator
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        let view = scroll.documentView as! NSTextView
        if view.string != text || context.coordinator.displayedIdentity != identity {
            context.coordinator.displayedIdentity = identity
            view.string = text
            view.setSelectedRange(NSRange(location: 0, length: 0))
        }
    }
    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: HistorySelectableText
        var displayedIdentity: Int64?
        init(_ parent: HistorySelectableText) { self.parent = parent }
        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            let range = view.selectedRange()
            parent.selection = range.length > 0 ? (view.string as NSString).substring(with: range) : ""
        }
    }
}


enum RecordedShortcut {
    case key(KeyChord)
    case modifiers(ModifierChord)

    var displayName: String {
        switch self {
        case .key(let chord): chord.displayName
        case .modifiers(let chord): chord.displayName
        }
    }
}

struct SettingsShortcutField: View {
    @Binding private var shortcut: RecordedShortcut?
    private let allowsModifierOnly: Bool
    private let suspendShortcuts: (Bool) -> Void
    /// A chord another shortcut already uses is refused with a beep, and recording continues.
    private let isAssignedElsewhere: (KeyChord) -> Bool
    @State private var recording = false
    @State private var monitor: Any?
    @State private var recordedModifiers: ModifierSet = []
    @State private var ignoresModifierRelease = false

    init(chord: Binding<KeyChord?>, suspendShortcuts: @escaping (Bool) -> Void,
         isAssignedElsewhere: @escaping (KeyChord) -> Bool) {
        self.init(shortcut: Binding(get: { chord.wrappedValue.map(RecordedShortcut.key) }, set: { value in
            if case .key(let recorded) = value { chord.wrappedValue = recorded }
            else { chord.wrappedValue = nil }
        }), allowsModifierOnly: false, suspendShortcuts: suspendShortcuts, isAssignedElsewhere: isAssignedElsewhere)
    }

    init(shortcut: Binding<RecordedShortcut?>, allowsModifierOnly: Bool, suspendShortcuts: @escaping (Bool) -> Void,
         isAssignedElsewhere: @escaping (KeyChord) -> Bool) {
        self._shortcut = shortcut
        self.allowsModifierOnly = allowsModifierOnly
        self.suspendShortcuts = suspendShortcuts
        self.isAssignedElsewhere = isAssignedElsewhere
    }

    var body: some View {
        SettingsShortcutBezel(title: Self.title(shortcut, recording: recording), recording: recording) { recording ? stop() : start() }
        .overlay(alignment: .trailing) {
            if shortcut != nil && !recording {
                Button { shortcut = nil } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                    .buttonStyle(.plain).accessibilityLabel("Clear Shortcut").padding(.trailing, 7)
            }
        }
        .onDisappear { stop() }
    }

    /// The field's title: the shortcut, a prompt while recording, or an invitation to click when there is none.
    static func title(_ shortcut: RecordedShortcut?, recording: Bool) -> String {
        recording ? "Type Shortcut" : (shortcut?.displayName ?? "Click to Record")
    }

    private func start() {
        recording = true
        recordedModifiers = []
        ignoresModifierRelease = false
        suspendShortcuts(true)
        let events: NSEvent.EventTypeMask = allowsModifierOnly ? [.keyDown, .flagsChanged, .leftMouseDown] : [.keyDown, .leftMouseDown]
        monitor = NSEvent.addLocalMonitorForEvents(matching: events) { event in
            if event.type == .leftMouseDown { stop(); return event }
            let flags = UInt64(event.modifierFlags.rawValue)
            if event.type == .flagsChanged {
                recordModifiers(event, flags: flags)
                return event
            }
            let modifiers = ModifierSet(eventFlags: flags)
            recordedModifiers = []
            ignoresModifierRelease = !modifiers.isEmpty || flags & EventFlagBits.secondaryFunction != 0
            guard !event.isARepeat else { return nil }
            if event.keyCode == VirtualKey.escape { stop(); return nil }
            if modifiers.isEmpty && (event.keyCode == kVK_Delete || event.keyCode == kVK_ForwardDelete) {
                shortcut = nil
                stop()
                return nil
            }
            guard !modifiers.intersection([.control, .option, .command]).isEmpty else { NSSound.beep(); return nil }
            let recorded = KeyChord(keyCode: event.keyCode, modifiers: modifiers)
            guard !isAssignedElsewhere(recorded) else { NSSound.beep(); return nil }
            shortcut = .key(recorded)
            stop()
            return nil
        }
    }

    private func recordModifiers(_ event: NSEvent, flags: UInt64) {
        guard let isDown = EventFlagBits.isModifierDown(keyCode: event.keyCode, flags: flags) else { return }
        let held = ModifierChord.modifiers(flagsChanged: flags)
        if ignoresModifierRelease {
            if held.isEmpty { ignoresModifierRelease = false }
        } else if isDown {
            recordedModifiers = held
        } else if held.isEmpty && !recordedModifiers.isEmpty {
            defer { recordedModifiers = [] }
            guard let recorded = ModifierChord(recordedModifiers) else { NSSound.beep(); return }
            shortcut = .modifiers(recorded)
            stop()
        }
    }

    private func stop() {
        guard recording || monitor != nil else { return }
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        suspendShortcuts(false)
    }
}

struct DictationKeyCaptureSheet: View {
    var suspendShortcuts: (Bool) -> Void
    /// A chord another shortcut already uses is refused with a beep, and the sheet keeps waiting.
    var isAssignedElsewhere: (KeyChord) -> Bool = { _ in false }
    let finish: (TriggerKey?) -> Void
    @State private var monitor: Any?

    var body: some View {
        VStack(spacing: 16) {
            Text("Press the key you want to use.").font(.headline)
            HStack { Spacer(); Button("Cancel") { finish(nil) }.keyboardShortcut(.cancelAction) }
        }
        .padding(20).frame(width: 320)
        .onAppear {
            suspendShortcuts(true)
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { event in
                if event.type == .flagsChanged {
                    guard EventFlagBits.isModifierDown(keyCode: event.keyCode, flags: UInt64(event.modifierFlags.rawValue)) == true else { return event }
                    switch event.keyCode {
                    case VirtualKey.function: finish(.function)
                    case VirtualKey.rightCommand: finish(.rightCommand)
                    case VirtualKey.rightOption: finish(.rightOption)
                    default: return event
                    }
                    return nil
                }
                if event.keyCode == VirtualKey.escape { finish(nil); return nil }
                let modifiers = ModifierSet(eventFlags: UInt64(event.modifierFlags.rawValue))
                let chord = KeyChord(keyCode: event.keyCode, modifiers: modifiers)
                guard VirtualKey.functionKeys[event.keyCode] != nil || !modifiers.isEmpty, !isAssignedElsewhere(chord) else {
                    NSSound.beep(); return nil
                }
                finish(.key(chord))
                return nil
            }
        }
        .onDisappear {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            suspendShortcuts(false)
        }
    }
}
