import SwiftUI
import TextProcessing

/// Edits the voice snippets: phrases that, said on their own or inside a dictation, insert saved text instead.
struct VoiceSnippetsSheet: View {
    @ObservedObject var settings: DictationSettings
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [VoiceSnippet] = []
    @State private var selection: Set<UUID> = []
    @State private var errorMessage: String?
    @FocusState private var focused: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Voice Snippets").font(.headline)
            if let errorMessage { Text(errorMessage).foregroundStyle(.secondary) }
            VStack(spacing: 0) {
                Table($rows, selection: $selection) {
                    TableColumn("When I say") { $row in
                        TextField("", text: $row.trigger).textFieldStyle(.plain).focused($focused, equals: row.id).help(row.trigger)
                    }
                    TableColumn("Insert") { $row in
                        TextField("", text: $row.expansion).textFieldStyle(.plain).help(row.expansion)
                    }
                }
                .tableStyle(.bordered(alternatesRowBackgrounds: true)).frame(height: 194)
                .onDeleteCommand { remove() }
                .overlay { if rows.isEmpty { Text("No Voice Snippets").foregroundStyle(.secondary) } }
                HStack(spacing: 0) {
                    SettingsAddRemoveControl(removeEnabled: !selection.isEmpty, add: add, remove: remove).fixedSize()
                    Spacer()
                }.padding(.top, 8)
            }
            Text("A snippet replaces its phrase when you say it alone or between other words. Case and punctuation are ignored.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Done") { if save() { dismiss() } }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 520)
        .onAppear { rows = settings.configuration.voiceSnippets }
    }

    private func add() {
        let row = VoiceSnippet(trigger: "", expansion: "")
        rows.append(row)
        selection = [row.id]
        DispatchQueue.main.async { focused = row.id }
    }

    private func remove() {
        rows.removeAll { selection.contains($0.id) }
        selection = []
    }

    private func save() -> Bool {
        let completed = rows.filter { !$0.trigger.trimmingCharacters(in: .whitespaces).isEmpty || !$0.expansion.isEmpty }
        guard completed.allSatisfy({ !VoiceSnippetExpander.normalizedWords($0.trigger).isEmpty && !$0.expansion.isEmpty }) else {
            errorMessage = "Enter a phrase and the text to insert for each snippet."
            return false
        }
        let phrases = completed.map { VoiceSnippetExpander.normalizedWords($0.trigger) }
        guard Set(phrases).count == phrases.count else {
            errorMessage = "Each phrase can belong to only one snippet."
            return false
        }
        settings.configuration.voiceSnippets = completed
        return true
    }
}
