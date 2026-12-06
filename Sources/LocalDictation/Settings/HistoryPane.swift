import SwiftUI

struct HistoryPane: View {
    @ObservedObject var settings: DictationSettings
    /// Saved dictations stay reachable after history is turned off, so they can still be read or cleared.
    let hasStoredHistory: Bool
    let showHistory: () -> Void
    @State private var folderMenu = 0

    var body: some View {
        Form {
            Section {
                HStack(spacing: 10) {
                    Toggle("Keep a list of dictations", isOn: $settings.configuration.keepsHistory)
                    Button("Show…", action: showHistory).accessibilityLabel("Show dictation history")
                        .disabled(!settings.configuration.keepsHistory && !hasStoredHistory)
                }
            }
            SettingsGroupSeparator()
            Section {
                Toggle("Save text files", isOn: $settings.configuration.transcriptFolder.isEnabled)
                LabeledContent("Folder:") {
                    VStack(alignment: .leading, spacing: 4) {
                        Picker("Folder", selection: $folderMenu) {
                            Label(settings.configuration.transcriptFolder.url.lastPathComponent, systemImage: "folder").tag(0)
                            Divider()
                            Text("Other…").tag(1)
                        }
                        .labelsHidden().fixedSize()
                        .onChange(of: folderMenu) {
                            if folderMenu == 1 { folderMenu = 0; chooseFolder() }
                        }
                        if settings.failedTranscriptFolder == settings.configuration.transcriptFolder.url {
                            SettingsProblemFootnote(problem: .folder(choose: chooseFolder), highlightsItself: false)
                        }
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
