import SwiftUI
import TextProcessing

/// Lists every correction learned from the user's edits, with how often it was seen and where, and removes them.
struct LearnedCorrectionsSheet: View {
    @ObservedObject var settings: DictationSettings
    @ObservedObject private var store: LearnedCorrectionStore
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Set<String> = []
    @State private var confirmsRemovingAll = false

    init(settings: DictationSettings) {
        self.settings = settings
        store = settings.learnedCorrections
    }

    private var threshold: Int { settings.configuration.correctionLearning.confirmationsRequired }

    var body: some View {
        let entries = store.corrections.corrections
        VStack(alignment: .leading, spacing: 12) {
            Text("Learned Corrections").font(.headline)
            if store.isUnreadable {
                Text("Learned corrections could not be read. The file has not been changed.").foregroundStyle(.secondary)
            }
            Table(entries, selection: $selection) {
                TableColumn("Replace") { entry in Text(entry.mishearing).help(entry.mishearing) }
                TableColumn("With") { entry in Text(entry.canonical).help(entry.canonical) }
                TableColumn("Seen") { entry in Text(Self.status(entry, threshold: threshold)) }.width(96)
                TableColumn("In") { entry in Text(entry.applicationName ?? "").foregroundStyle(.secondary) }.width(96)
            }
            .tableStyle(.bordered(alternatesRowBackgrounds: true)).frame(height: 194)
            .onDeleteCommand { remove() }
            .overlay {
                if entries.isEmpty && !store.isUnreadable { Text("No Learned Corrections").foregroundStyle(.secondary) }
            }
            HStack {
                Button("Remove", action: remove).disabled(selection.isEmpty)
                Button("Remove All…") { confirmsRemovingAll = true }.disabled(entries.isEmpty)
                Spacer()
                Picker("Apply after", selection: $settings.configuration.correctionLearning.confirmationsRequired) {
                    ForEach(Array(CorrectionLearningConfiguration.confirmationChoices), id: \.self) { count in
                        Text(count == 1 ? "1 correction" : "\(count) corrections").tag(count)
                    }
                }.fixedSize()
            }
            Text("A correction of words that are real words themselves, or one that does not sound like the original, needs one more.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 520)
        .onAppear { store.refresh() }
        .alert("Remove all learned corrections?", isPresented: $confirmsRemovingAll) {
            Button("Remove All", role: .destructive) {
                store.update { $0.corrections.removeAll() }
                selection = []
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Corrections you added yourself are kept.") }
    }

    /// "Applied, 3×" for a correction in use, "1 of 2" for one that awaits confirmation.
    static func status(_ entry: LearnedCorrections.Entry, threshold: Int) -> String {
        entry.isActive ? "Applied, \(entry.observations)×"
            : "\(entry.observations) of \(max(entry.observations + 1, entry.confirmationsRequired(threshold: threshold)))"
    }

    private func remove() {
        guard !selection.isEmpty else { return }
        let removed = selection
        store.update { $0.remove(removed) }
        selection = []
    }
}
