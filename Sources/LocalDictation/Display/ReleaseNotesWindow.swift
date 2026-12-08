import AppKit
import SwiftUI

/// What 2.0 adds, in two groups: what already works, and what stays off until it is set up. Every statement comes from
/// the changelog and the code behind it.
enum ReleaseNotes {
    static let title = "What’s New in 2.0"

    struct Item: Identifiable {
        let name: String
        let detail: String
        /// Where to turn it on. Nil for what already works.
        var location: String?
        var id: String { name }
    }

    static let workingNow = [
        Item(name: "Quiet speech", detail: "Whispered and quiet words are no longer dropped."),
        Item(name: "Fits around the cursor", detail: "Spacing and capitals follow the text around it, except in terminals."),
        Item(name: "Reorganized Settings",
             detail: "General, Text, AI and History. Apps that no model may read are in AI, under Never send text from."),
    ]

    static let offUntilSetUp = [
        Item(name: "Names on screen",
             detail: "Spells names from the active window. A name it puts in your text goes where the text goes, including cloud Repair and history.",
             location: "Settings → Text, 103 MB download"),
        Item(name: "Learn from my fixes",
             detail: "Needs Apply my corrections on. Remembers words you fix, and blocks a Names on screen swap that you undo.",
             location: "Settings → Text"),
        Item(name: "Edit selection",
             detail: "Say how to change selected text. It uses your Repair model or Apple Intelligence unless you pick another in Settings → AI. A cloud model receives the selected text and your instruction.",
             location: "Settings → General for a shortcut, or the menu"),
        Item(name: "Stop and send with ⌘↩", detail: "Presses ⌘↩ once the text is in.", location: "Settings → General"),
        // On for a new installation, off after an upgrade, and idle in both until a button sends F18.
        Item(name: "Mouse button",
             detail: "Turn on F18 also starts dictation if it is off, then map a button to F18 in the mouse’s own software.",
             location: "Settings → General"),
        Item(name: "Voice snippets", detail: "Say a phrase to insert text you saved.", location: "Settings → Text"),
    ]
}

/// The release notes open by themselves once, for someone upgrading from 1.x, and never on a fresh install.
struct ReleaseNotesAnnouncement {
    static let defaultsKey = "ReleaseNotesAnnouncement"
    private static let due = "due", done = "done"
    var defaults = UserDefaults.standard

    /// Records, at the first launch that looks, whether this is an upgrade: every version since 1.0 writes
    /// `settings.json` the first time it runs. Call before this launch creates the file.
    func recordFirstLaunch(settingsFileExists: Bool) {
        guard defaults.string(forKey: Self.defaultsKey) == nil else { return }
        defaults.set(settingsFileExists ? Self.due : Self.done, forKey: Self.defaultsKey)
    }

    var isDue: Bool { defaults.string(forKey: Self.defaultsKey) == Self.due }

    func markShown() { defaults.set(Self.done, forKey: Self.defaultsKey) }
}

struct ReleaseNotesView: View {
    let openSettings: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(ReleaseNotes.title).font(.title2.weight(.semibold))
            group("Working Now", ReleaseNotes.workingNow)
            group("Off Until You Set Them Up", ReleaseNotes.offUntilSetUp)
            HStack {
                Spacer()
                Button("Open Settings…", action: openSettings)
                Button("Done", action: close).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 500)
        .onExitCommand(perform: close)
    }

    private func group(_ heading: String, _ items: [ReleaseNotes.Item]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(heading).font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(item.name).fontWeight(.medium)
                        Spacer()
                        if let location = item.location { Text(location).font(.caption).foregroundStyle(.secondary) }
                    }
                    Text(item.detail).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

@MainActor final class ReleaseNotesWindowController: NSWindowController {
    init(openSettings: @escaping () -> Void) {
        super.init(window: nil)
        window = Self.makeWindow(openSettings: { [weak self] in
            self?.close()
            openSettings()
        }, close: { [weak self] in self?.close() })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static func makeWindow(openSettings: @escaping () -> Void = {}, close: @escaping () -> Void = {}) -> NSWindow {
        let hosting = NSHostingController(rootView: ReleaseNotesView(openSettings: openSettings, close: close))
        hosting.sizingOptions = [.preferredContentSize]
        let window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable]
        window.title = "What’s New"
        window.isReleasedWhenClosed = false
        // The hosting controller sizes the window only once it is shown, so size it here for centering.
        window.setContentSize(hosting.view.fittingSize)
        return window
    }

    func show() {
        guard let window else { return }
        if !window.isVisible { window.center() }
        showWindow(nil)
        ApplicationPresence.shared.bringToFront(window)
    }
}
