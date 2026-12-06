import AppKit
import SwiftUI
import TextProcessing
import UniformTypeIdentifiers

struct AppExceptionEntry: Identifiable {
    let id: String
    let name: String
    let url: URL?
    let builtIn: Bool

    @MainActor static func entries(for profiles: ProfileResolver, excludedApplications: Set<String> = []) -> [Self] {
        var identifiers: [String: String] = [:]
        for identifier in ProfileResolver.builtInProfiles.keys { identifiers[identifier.lowercased()] = identifier }
        for identifier in profiles.overrides.keys { identifiers[identifier.lowercased()] = identifier }
        for identifier in excludedApplications where identifiers[identifier.lowercased()] == nil {
            identifiers[identifier.lowercased()] = identifier
        }
        return identifiers.values.compactMap { identifier -> Self? in
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier)
            let hasOverride = profiles.overrides.keys.contains { $0.caseInsensitiveCompare(identifier) == .orderedSame }
            guard url != nil || hasOverride || excludedApplications.contains(where: { $0.caseInsensitiveCompare(identifier) == .orderedSame }) else { return nil }
            let name = url.map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") }
                ?? applicationNames[identifier.lowercased()] ?? identifier
            return Self(id: identifier, name: name, url: url,
                        builtIn: ProfileResolver.builtInProfiles.keys.contains { $0.caseInsensitiveCompare(identifier) == .orderedSame })
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static let applicationNames = [
        "com.1password.1password": "1Password", "com.agilebits.onepassword7": "1Password 7",
        "com.bitwarden.desktop": "Bitwarden", "com.apple.passwords": "Passwords", "com.dashlane.dashlane": "Dashlane",
        "com.lastpass.lastpass": "LastPass", "org.keepassxc.keepassxc": "KeePassXC", "com.apple.terminal": "Terminal",
        "com.googlecode.iterm2": "iTerm", "dev.warp.warp-stable": "Warp", "com.mitchellh.ghostty": "Ghostty",
        "com.microsoft.vscode": "Visual Studio Code", "com.apple.dt.xcode": "Xcode",
        "com.todesktop.230313mzl4w4u92": "Cursor", "dev.zed.zed": "Zed", "com.tinyspeck.slackmacgap": "Slack",
        "com.hnc.discord": "Discord", "ru.keepcoder.telegram": "Telegram", "net.whatsapp.whatsapp": "WhatsApp",
        "com.apple.mobilesms": "Messages",
    ]
}

struct TextAndRulesPane: View {
    @ObservedObject var settings: DictationSettings
    @State private var showsCorrections = false
    @State private var showsLearnedCorrections = false

    var body: some View {
        Form {
            Section("Formatting") {
                Toggle("Remove fillers and format text", isOn: Binding(
                    get: { settings.configuration.profiles.defaultProfile == .chat },
                    set: { settings.configuration.profiles.defaultProfile = $0 ? .chat : .verbatim }))
            }
            Section {
                Toggle("Apply corrections", isOn: $settings.configuration.vocabularyCorrectionsEnabled)
                LabeledContent("Corrections") {
                    Button("Edit…") { showsCorrections = true }.accessibilityLabel("Edit corrections")
                }.disabled(!settings.configuration.vocabularyCorrectionsEnabled)
                Toggle("Learn from corrections", isOn: $settings.configuration.correctionLearning.isEnabled)
                    .disabled(!settings.configuration.vocabularyCorrectionsEnabled)
                LabeledContent("Learned corrections") {
                    Button("Show…") { showsLearnedCorrections = true }.accessibilityLabel("Show learned corrections")
                }.disabled(!settings.configuration.vocabularyCorrectionsEnabled)
            } header: { Text("Corrections") } footer: {
                Text("When you fix a dictated word where it was typed, Local Dictation can remember the fix. It watches only that text field, for up to a minute, and nothing leaves this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ApplicationRulesSection(settings: settings, exclusions: false)
        }
        .sheet(isPresented: $showsCorrections) { CorrectionsSheet() }
        .sheet(isPresented: $showsLearnedCorrections) { LearnedCorrectionsSheet(settings: settings) }
    }
}

struct ApplicationRulesSection: View {
    @ObservedObject var settings: DictationSettings
    let exclusions: Bool
    @State private var selection: String?
    #if DEBUG || MOON_DIAGNOSTICS
    @Environment(\.diagnosticApplicationRules) private var diagnosticApplicationRules
    #endif

    private var entries: [AppExceptionEntry] {
        let excluded = settings.configuration.textRepair.excludedApplications
        #if DEBUG || MOON_DIAGNOSTICS
        if let diagnosticApplicationRules {
            return exclusions ? diagnosticApplicationRules.filter { excluded.contains($0.id) } : diagnosticApplicationRules
        }
        #endif
        let entries = AppExceptionEntry.entries(for: settings.configuration.profiles, excludedApplications: exclusions ? excluded : [])
        return exclusions ? entries.filter { entry in excluded.contains { $0.caseInsensitiveCompare(entry.id) == .orderedSame } } : entries
    }

    var body: some View {
        Section {
            let applications = entries
            if !applications.isEmpty {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(applications) { entry in
                            row(entry).padding(.vertical, 4)
                            if entry.id != applications.last?.id { Divider() }
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(CGFloat(applications.count) * 40, exclusions ? 150 : 80))
            }
            SettingsAddRemoveControl(removeEnabled: removable, add: add, remove: remove).fixedSize()
        } header: { Text(exclusions ? "Excluded apps" : "App rules") } footer: {
            if exclusions {
                Text("No local or cloud repair runs in these apps. Password managers and apps set to “Do not insert” are always skipped.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func row(_ entry: AppExceptionEntry) -> some View {
        HStack {
            Button { selection = entry.id } label: {
                HStack {
                    Image(nsImage: entry.url.map { NSWorkspace.shared.icon(forFile: $0.path) }
                          ?? NSImage(systemSymbolName: "app", accessibilityDescription: nil)!)
                        .resizable().frame(width: 20, height: 20)
                    VStack(alignment: .leading) {
                        Text(entry.name)
                        if !exclusions && entry.builtIn { Text("Built in").font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer()
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            .accessibilityAddTraits(selection == entry.id ? .isSelected : [])
            if !exclusions {
                Picker("Text style for " + entry.name, selection: profileBinding(entry.id)) {
                    Text("Unformatted").tag(0)
                    Text("Formatted").tag(1)
                    Divider()
                    Text("Do not insert").tag(3)
                }.labelsHidden().fixedSize()
            }
        }
        .background(selection == entry.id ? Color.accentColor.opacity(0.14) : .clear)
    }

    private var removable: Bool { entries.contains { $0.id == selection && (exclusions || !$0.builtIn) } }

    private func profileBinding(_ identifier: String) -> Binding<Int> {
        Binding(get: {
            switch settings.configuration.profiles.profile(forBundleIdentifier: identifier) {
            case .verbatim, .code: 0
            case .chat: 1
            case .suppressed: 3
            }
        }, set: { index in
            for key in settings.configuration.profiles.overrides.keys where key.caseInsensitiveCompare(identifier) == .orderedSame {
                settings.configuration.profiles.overrides[key] = nil
            }
            settings.configuration.profiles.overrides[identifier] = index == 3 ? .suppressed : index == 1 ? .chat : .verbatim
        })
    }

    private func add() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Add"
        guard panel.runModal() == .OK, let url = panel.url, let identifier = Bundle(url: url)?.bundleIdentifier else { return }
        if let entry = entries.first(where: { $0.id.caseInsensitiveCompare(identifier) == .orderedSame }) { selection = entry.id; return }
        if exclusions { settings.configuration.textRepair.excludedApplications.insert(identifier) }
        else { settings.configuration.profiles.overrides[identifier] = settings.configuration.profiles.profile(forBundleIdentifier: identifier) }
        selection = identifier
    }

    private func remove() {
        guard removable, let selection else { return }
        if exclusions {
            settings.configuration.textRepair.excludedApplications = settings.configuration.textRepair.excludedApplications.filter {
                $0.caseInsensitiveCompare(selection) != .orderedSame
            }
        } else { settings.configuration.profiles.overrides[selection] = nil }
        self.selection = nil
    }
}
