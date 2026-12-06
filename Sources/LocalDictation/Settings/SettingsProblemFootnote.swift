import SwiftUI

/// A problem written under the control it breaks, as a System Settings footer: one caption-sized sentence that ends in
/// the link that fixes it. Nothing gathers at the top of a pane.
struct SettingsProblem: Identifiable {
    /// Blocking problems stop dictation or saving and carry an orange triangle; advisory ones are drawn in secondary.
    enum Prominence { case blocking, advisory }

    let id: SettingsAnchor
    let prominence: Prominence
    /// The sentence, split around the words that become its link.
    let sentence: (lead: String, link: String, trailing: String)
    /// Why the problem matters or how to fix it, for the help tag and the accessibility hint.
    let explanation: String
    /// The action's accessibility label. It names its subject, so two “System Settings” links read distinctly.
    let actionAccessibilityLabel: String
    let action: () -> Void

    var isBlocking: Bool { prominence == .blocking }

    /// Without access, the chosen microphone records silence.
    static func microphone(open: @escaping () -> Void) -> Self {
        .init(id: .microphone, prominence: .blocking,
              sentence: ("Microphone access is off. Turn it on in ", "System Settings", "."),
              explanation: "Dictation can’t hear you until it’s on.",
              actionAccessibilityLabel: "Open System Settings, microphone access", action: open)
    }

    /// The dictation key's event tap and the paste both need Accessibility.
    static func accessibility(open: @escaping () -> Void) -> Self {
        .init(id: .accessibility, prominence: .blocking,
              sentence: ("Accessibility access is off. Turn it on in ", "System Settings", "."),
              explanation: "The dictation key and typing need it.",
              actionAccessibilityLabel: "Open System Settings, Accessibility access", action: open)
    }

    /// The fn key still works when macOS also uses it, so this is advice rather than a fault.
    static func functionKey(open: @escaping () -> Void) -> Self {
        .init(id: .functionKey, prominence: .advisory,
              sentence: ("macOS also uses fn. Set it to “Do Nothing” in ", "Keyboard Settings", "."),
              explanation: "Set “Press fn key to” to “Do Nothing” in Keyboard Settings.",
              actionAccessibilityLabel: "Open Keyboard Settings, fn key", action: open)
    }

    /// The transcript folder can’t be written.
    static func folder(choose: @escaping () -> Void) -> Self {
        .init(id: .folder, prominence: .blocking,
              sentence: ("Can’t save to this folder. ", "Choose another folder…", ""),
              explanation: "Choose another folder, or check its permissions.",
              actionAccessibilityLabel: "Choose another transcript folder", action: choose)
    }

    /// Apple Intelligence is off in macOS. It blocks repair only while it is the chosen mode.
    static func appleIntelligence(chosen: Bool, open: @escaping () -> Void) -> Self {
        .init(id: .appleIntelligence, prominence: chosen ? .blocking : .advisory,
              sentence: ("Apple Intelligence is off. Turn it on in ", "System Settings", "."),
              explanation: chosen ? "Turn it on in System Settings, or choose another mode."
                  : "Turn it on in System Settings to use it for repair.",
              actionAccessibilityLabel: "Open System Settings, Apple Intelligence", action: open)
    }
}

/// The problems under one control, as one footer: one sentence each, with a single tight spacing between them, so the
/// form's row gap does not split them.
struct SettingsProblemFootnoteGroup: View {
    let problems: [SettingsProblem]

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(problems) { SettingsProblemFootnote(problem: $0) }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// A caption-sized sentence under the control that ends in the link that fixes it. The link is a real link-style button,
/// so the pointer becomes a pointing hand over its words only, and VoiceOver reads it as a button named for its subject.
struct SettingsProblemFootnote: View {
    let problem: SettingsProblem
    /// False when the row that holds the footnote is already the problem's anchor, so the highlight is not drawn twice.
    var highlightsItself = true

    var body: some View {
        if highlightsItself { line.settingsAnchor(problem.id) } else { line }
    }

    private var line: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: problem.isBlocking ? "exclamationmark.triangle.fill" : "exclamationmark.triangle")
                .foregroundStyle(problem.isBlocking ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                .accessibilityHidden(true)
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(problem.sentence.lead).foregroundStyle(problem.isBlocking ? .primary : .secondary)
                Button(problem.sentence.link, action: problem.action)
                    .buttonStyle(.link)
                    .pointerStyle(.link)
                    .accessibilityLabel(problem.actionAccessibilityLabel)
                    .accessibilityHint(problem.explanation)
                if !problem.sentence.trailing.isEmpty {
                    Text(problem.sentence.trailing).foregroundStyle(problem.isBlocking ? .primary : .secondary)
                        .accessibilityHidden(true)
                }
            }
        }
        .font(.caption)
        .lineLimit(1)
        .help(problem.explanation)
    }
}
