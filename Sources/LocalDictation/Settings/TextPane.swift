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
        "com.todesktop.230313mzl4w4u92": "Cursor", "dev.zed.zed": "Zed", "com.t3tools.t3code": "T3 Code", "com.tinyspeck.slackmacgap": "Slack",
        "com.hnc.discord": "Discord", "ru.keepcoder.telegram": "Telegram", "net.whatsapp.whatsapp": "WhatsApp",
        "com.apple.mobilesms": "Messages", "com.anthropic.claudefordesktop": "Claude", "com.openai.chat": "ChatGPT",
    ]
}

struct TextPane: View {
    @ObservedObject var settings: DictationSettings
    let vocabularyModel: ModelController.State
    let downloadVocabulary: () -> Void
    let cancelVocabularyDownload: () -> Void
    @State private var showsCorrections = false
    @State private var showsLearnedCorrections = false
    @State private var showsVoiceSnippets = false

    var body: some View {
        Form {
            Section {
                Toggle("Remove fillers and format text", isOn: Binding(
                    get: { settings.configuration.profiles.defaultProfile == .chat },
                    set: { settings.configuration.profiles.defaultProfile = $0 ? .chat : .verbatim }))
                HStack(spacing: 10) {
                    Toggle("Apply corrections", isOn: $settings.configuration.vocabularyCorrectionsEnabled)
                    Button("Edit…") { showsCorrections = true }.accessibilityLabel("Edit corrections")
                        .disabled(!settings.configuration.vocabularyCorrectionsEnabled)
                }
                HStack(spacing: 10) {
                    Toggle("Learn from corrections", isOn: $settings.configuration.correctionLearning.isEnabled)
                    Button("Show…") { showsLearnedCorrections = true }.accessibilityLabel("Show learned corrections")
                }.disabled(!settings.configuration.vocabularyCorrectionsEnabled)
                Text("When you fix a dictated word where it was typed, Local Dictation can remember the fix. It watches only that text field, for up to a minute, and nothing leaves this Mac.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            SettingsGroupSeparator()
            Section {
                LabeledContent("Vocabulary booster:") {
                    VStack(alignment: .leading, spacing: 3) {
                        if vocabularyModel == .ready {
                            Toggle("Use during dictation", isOn: $settings.configuration.vocabularyBoostingEnabled)
                        } else {
                            HStack(spacing: 8) {
                                SpeechModelStatus(model: vocabularyModel, download: downloadVocabulary,
                                                  cancelDownload: cancelVocabularyDownload, downloadTitle: "Download (103 MB)")
                            }
                        }
                        if case .failed(_, let message) = vocabularyModel {
                            Text(message).font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text("Helps recognize names and terms from the active window.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                LabeledContent("Voice snippets:") {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 10) {
                            Text(Self.snippetSummary(settings.configuration.voiceSnippets.count))
                            Button("Edit…") { showsVoiceSnippets = true }.accessibilityLabel("Edit voice snippets")
                        }
                        Text("Say a phrase such as “my calendly” to insert the link saved for it.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            SettingsGroupSeparator()
            Section {
                ApplicationList(settings: settings, exclusions: false)
            }
        }
        .sheet(isPresented: $showsCorrections) { CorrectionsSheet() }
        .sheet(isPresented: $showsLearnedCorrections) { LearnedCorrectionsSheet(settings: settings) }
        .sheet(isPresented: $showsVoiceSnippets) { VoiceSnippetsSheet(settings: settings) }
    }

    static func snippetSummary(_ count: Int) -> String {
        count == 0 ? "None" : count == 1 ? "1 snippet" : "\(count) snippets"
    }
}

/// The app rules table, or the apps excluded from repair, as one labeled row. The list ends in an Add App… row, and
/// each removable row carries its own remove button, shown while the pointer is over the row.
struct ApplicationList: View {
    @ObservedObject var settings: DictationSettings
    let exclusions: Bool
    @State private var hoveredEntry: String?
    @State private var addedEntry: String?
    @State private var listHeight: CGFloat = 0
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
        LabeledContent(exclusions ? "Excluded apps:" : "App rules:") {
            VStack(alignment: .leading, spacing: 6) {
                let applications = entries
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(applications) { entry in
                            row(entry).padding(.horizontal, SettingsListMetrics.rowHorizontalPadding)
                                .padding(.vertical, SettingsListMetrics.rowVerticalPadding).id(entry.id)
                            Divider().padding(.leading, SettingsListMetrics.dividerInset)
                        }
                        SettingsListAddRow(title: exclusions ? "Exclude App…" : "Add App…", action: add)
                            .padding(.horizontal, SettingsListMetrics.rowHorizontalPadding).padding(.vertical, 5)
                    }
                    .scrollTargetLayout()
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { listHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollPosition(id: $addedEntry, anchor: .center)
                .frame(height: min(max(listHeight, 30), SettingsListMetrics.maximumHeight))
                .settingsListFrame(firstBaseline: firstBaseline(applications.first))
                Text(exclusions ? "Exclusions apply to Repair and Edit selection. Password managers and apps set to “Do not insert” are always skipped."
                                : "Other apps follow Remove fillers and format text.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .frame(width: SettingsListMetrics.width, alignment: .leading)
            }
        }
    }

    private func firstBaseline(_ entry: AppExceptionEntry?) -> CGFloat {
        guard let entry, !exclusions else { return SettingsListMetrics.singleLineBaseline }
        return entry.builtIn ? SettingsListMetrics.twoLineBaseline : SettingsListMetrics.menuRowBaseline
    }

    private func row(_ entry: AppExceptionEntry) -> some View {
        let removable = exclusions || !entry.builtIn
        return HStack {
            HStack {
                Image(nsImage: entry.url.map { NSWorkspace.shared.icon(forFile: $0.path) }
                      ?? NSImage(systemSymbolName: "app", accessibilityDescription: nil)!)
                    .resizable().frame(width: SettingsListMetrics.iconSize, height: SettingsListMetrics.iconSize).accessibilityHidden(true)
                VStack(alignment: .leading) {
                    Text(entry.name)
                    if !exclusions && entry.builtIn { Text("Built in").font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
            }.accessibilityElement(children: .combine)
            if !exclusions {
                Picker("Text style for " + entry.name, selection: profileBinding(entry.id)) {
                    Text("Unformatted").tag(0)
                    Text("Formatted").tag(1)
                    Divider()
                    Text("Do not insert").tag(3)
                }.labelsHidden().fixedSize()
            }
            // Every row keeps the remove button's slot, hidden until hover and empty for built-in entries, so the
            // pickers line up and do not shift when the button appears.
            Button { remove(entry.id) } label: {
                Image(systemName: "minus.circle.fill").foregroundStyle(Color(nsColor: .secondaryLabelColor))
            }
            .buttonStyle(.borderless)
            .help("Remove " + entry.name)
            .accessibilityLabel("Remove " + entry.name)
            .opacity(removable && hoveredEntry == entry.id ? 1 : 0)
            .disabled(!removable)
            .accessibilityHidden(!removable)
        }
        .contentShape(Rectangle())
        .onHover { hoveredEntry = $0 ? entry.id : (hoveredEntry == entry.id ? nil : hoveredEntry) }
        .contextMenu { if removable { Button("Remove") { remove(entry.id) } } }
    }

    private func profileBinding(_ identifier: String) -> Binding<Int> {
        Binding(get: {
            switch settings.configuration.profiles.profile(forBundleIdentifier: identifier) {
            case .verbatim, .code, .terminal: 0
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
        if let entry = entries.first(where: { $0.id.caseInsensitiveCompare(identifier) == .orderedSame }) { addedEntry = entry.id; return }
        if exclusions { settings.configuration.textRepair.excludedApplications.insert(identifier) }
        else { settings.configuration.profiles.overrides[identifier] = settings.configuration.profiles.profile(forBundleIdentifier: identifier) }
        addedEntry = identifier
    }

    private func remove(_ identifier: String) {
        if exclusions {
            settings.configuration.textRepair.excludedApplications = settings.configuration.textRepair.excludedApplications.filter {
                $0.caseInsensitiveCompare(identifier) != .orderedSame
            }
        } else { settings.configuration.profiles.overrides[identifier] = nil }
        if hoveredEntry == identifier { hoveredEntry = nil }
    }
}

/// The measurements every bordered list in Settings shares: Provider keys, Excluded apps and App rules.
enum SettingsListMetrics {
    static let width: CGFloat = 300
    static let maximumHeight: CGFloat = 140
    static let iconSize: CGFloat = 20
    static let rowHorizontalPadding: CGFloat = 6
    static let rowVerticalPadding: CGFloat = 3
    /// Row padding, the icon and the stack spacing, so separators start under the text.
    static let dividerInset: CGFloat = rowHorizontalPadding + iconSize + 8
    /// Where the first row's primary text sits on its baseline, measured from the top of the list, so the row label
    /// beside the list shares that baseline. A scroll view passes no alignment out of its content, so these are fixed.
    static let singleLineBaseline: CGFloat = 18.5
    static let twoLineBaseline: CGFloat = 16
    /// A row whose pop-up menu is taller than its icon centers its text lower.
    static let menuRowBaseline: CGFloat = 20.5
}

extension View {
    /// The bordered list frame: the control background, a hairline edge and rounded corners, with the row label on
    /// the first row's baseline.
    func settingsListFrame(firstBaseline: CGFloat) -> some View {
        background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .frame(width: SettingsListMetrics.width)
            .alignmentGuide(.firstTextBaseline) { _ in firstBaseline }
    }
}

/// The last row of a bordered list, which adds an entry.
struct SettingsListAddRow: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: "plus.circle.fill")
                .labelStyle(SettingsAddRowLabelStyle())
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.accentColor)
        .pointerStyle(.link)
    }
}

/// The add row's label: the icon sits in the same 20 pt column as the icons above it.
private struct SettingsAddRowLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.icon.font(.system(size: 16)).frame(width: SettingsListMetrics.iconSize, height: SettingsListMetrics.iconSize)
            configuration.title
        }
    }
}
