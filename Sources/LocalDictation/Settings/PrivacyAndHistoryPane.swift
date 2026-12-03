import SwiftUI

struct PrivacyAndHistoryPane: View {
    @ObservedObject var settings: DictationSettings
    let showHistory: () -> Void
    @State private var folderMenu = 0

    var body: some View {
        Form {
            ApplicationRulesSection(settings: settings, exclusions: true)
            Section("History") {
                Toggle("Keep a list of dictations", isOn: $settings.configuration.keepsHistory)
                LabeledContent("Dictation history") {
                    Button("Show…", action: showHistory).accessibilityLabel("Show dictation history")
                }.disabled(!settings.configuration.keepsHistory)
                Toggle("Save text files", isOn: $settings.configuration.transcriptFolder.isEnabled)
                VStack(alignment: .leading) {
                    Picker("Folder", selection: $folderMenu) {
                        Label(settings.configuration.transcriptFolder.url.lastPathComponent, systemImage: "folder").tag(0)
                        Divider()
                        Text("Other…").tag(1)
                    }
                    .onChange(of: folderMenu) {
                        if folderMenu == 1 { folderMenu = 0; chooseFolder() }
                    }
                    if settings.failedTranscriptFolder == settings.configuration.transcriptFolder.url {
                        Text("Can’t save to this folder").font(.caption).foregroundStyle(.red)
                    }
                }.disabled(!settings.configuration.transcriptFolder.isEnabled).settingsAnchor(.folder)
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.directoryURL = settings.configuration.transcriptFolder.url.deletingLastPathComponent()
        if panel.runModal() == .OK, let url = panel.url {
            settings.configuration.transcriptFolder.path = (url.path as NSString).abbreviatingWithTildeInPath
        }
    }
}
