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
                Picker(selection: Binding(
                    get: { settings.configuration.profiles.defaultProfile == .chat },
                    set: { settings.configuration.profiles.defaultProfile = $0 ? .chat : .verbatim })) {
                    Text("Formatted").tag(true)
                    Text("Unformatted").tag(false)
                } label: {
                    Text("Default style")
                    Text("For apps without a rule below.")
                }
                LabeledContent {
                    HStack(spacing: 10) {
                        Button("Edit…") { showsCorrections = true }.accessibilityLabel("Edit corrections")
                            .disabled(!settings.configuration.vocabularyCorrectionsEnabled)
                        Toggle("Apply my corrections", isOn: $settings.configuration.vocabularyCorrectionsEnabled).labelsHidden()
                    }
                } label: { Text("Apply my corrections") }
                LabeledContent {
                    HStack(spacing: 10) {
                        Button("Edit…") { showsLearnedCorrections = true }.accessibilityLabel("Edit learned corrections")
                        Toggle("Learn from my fixes", isOn: $settings.configuration.correctionLearning.isEnabled).labelsHidden()
                    }
                } label: {
                    Text("Learn from my fixes")
                    Text("Remembers words you fix after dictating. Stays on this Mac.")
                }
                .disabled(!settings.configuration.vocabularyCorrectionsEnabled)
            }
            Section {
                LabeledContent {
                    if vocabularyModel == .ready {
                        Toggle("Names on screen", isOn: $settings.configuration.vocabularyBoostingEnabled).labelsHidden()
                    } else {
                        HStack(spacing: 8) {
                            SpeechModelStatus(model: vocabularyModel, download: downloadVocabulary,
                                              cancelDownload: cancelVocabularyDownload, downloadTitle: "Download (103 MB)")
                        }
                    }
                } label: {
                    Text("Names on screen")
                    if case .failed(_, let message) = vocabularyModel { Text(message) }
                    else { Text("Spells names and terms from the active window correctly.") }
                }
                LabeledContent {
                    HStack(spacing: 10) {
                        Text(Self.snippetSummary(settings.configuration.voiceSnippets.count)).foregroundStyle(.secondary)
                        Button("Edit…") { showsVoiceSnippets = true }.accessibilityLabel("Edit voice snippets")
                    }
                } label: {
                    Text("Voice snippets")
                    Text("Say a phrase to insert saved text.")
                }
            }
            ApplicationList(settings: settings, exclusions: false)
        }
        .sheet(isPresented: $showsCorrections) { CorrectionsSheet() }
        .sheet(isPresented: $showsLearnedCorrections) { LearnedCorrectionsSheet(settings: settings) }
        .sheet(isPresented: $showsVoiceSnippets) { VoiceSnippetsSheet(settings: settings) }
    }

    static func snippetSummary(_ count: Int) -> String {
        count == 0 ? "None" : count == 1 ? "1 snippet" : "\(count) snippets"
    }
}

/// What sits at the trailing end of an application row.
enum ApplicationRowAccessory: Equatable {
    /// A rule the person added, or an excluded app: a remove button while the pointer is over the row.
    case remove
    /// A built-in rule changed from its default: a reset button that restores the default.
    case restoreDefault
    /// A built-in rule at its default.
    case none

    static func of(_ entry: AppExceptionEntry, exclusions: Bool, profiles: ProfileResolver) -> Self {
        if exclusions || !entry.builtIn { return .remove }
        return profiles.overridesBuiltInStyle(of: entry.id) ? .restoreDefault : .none
    }
}

/// The text styles an app rule offers, as the rule menu orders them.
enum ApplicationTextStyle: Int, CaseIterable {
    case unformatted = 0, formatted = 1, doNotInsert = 3

    init(_ profile: TranscriptProfile) {
        switch profile {
        case .verbatim, .code, .terminal: self = .unformatted
        case .chat: self = .formatted
        case .suppressed: self = .doNotInsert
        }
    }

    var profile: TranscriptProfile {
        switch self {
        case .unformatted: .verbatim
        case .formatted: .chat
        case .doNotInsert: .suppressed
        }
    }
}

extension ProfileResolver {
    /// The built-in profile for `identifier`, compared ignoring case.
    static func builtInProfile(for identifier: String) -> TranscriptProfile? {
        builtInProfiles.first { $0.key.caseInsensitiveCompare(identifier) == .orderedSame }?.value
    }

    /// The saved override for `identifier`, compared ignoring case.
    func override(for identifier: String) -> TranscriptProfile? {
        overrides.first { $0.key.caseInsensitiveCompare(identifier) == .orderedSame }?.value
    }

    /// Whether a saved override gives a built-in app a different text style than its default.
    func overridesBuiltInStyle(of identifier: String) -> Bool {
        guard let builtIn = Self.builtInProfile(for: identifier), let saved = override(for: identifier) else { return false }
        return ApplicationTextStyle(saved) != ApplicationTextStyle(builtIn)
    }

    mutating func removeOverride(for identifier: String) {
        for key in overrides.keys where key.caseInsensitiveCompare(identifier) == .orderedSame { overrides[key] = nil }
    }

    /// Sets the rule for `identifier`. Choosing a built-in app's default style removes its override, so the app keeps
    /// following the built-in profile, such as Code or Terminal, that the menu shows as Unformatted.
    mutating func setStyle(_ style: ApplicationTextStyle, for identifier: String) {
        removeOverride(for: identifier)
        if let builtIn = Self.builtInProfile(for: identifier), ApplicationTextStyle(builtIn) == style { return }
        overrides[identifier] = style.profile
    }
}

/// App rules, or the apps no model may read, as one grouped section: a row per app, then an add row. A rule the person
/// added shows a remove button while the pointer is over it; a built-in rule changed from its default shows a reset
/// button instead.
struct ApplicationList: View {
    @ObservedObject var settings: DictationSettings
    let exclusions: Bool
    @State private var hoveredEntry: String?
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
            ForEach(entries) { row($0) }
            SettingsListAddRow(title: exclusions ? "Exclude App…" : "Add App…", action: add)
        } header: {
            Text(exclusions ? "Never send text from" : "App rules")
        } footer: {
            if exclusions { Text("Password managers are always excluded.").font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func row(_ entry: AppExceptionEntry) -> some View {
        let accessory = ApplicationRowAccessory.of(entry, exclusions: exclusions, profiles: settings.configuration.profiles)
        return HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(nsImage: entry.url.map { NSWorkspace.shared.icon(forFile: $0.path) }
                      ?? NSImage(systemSymbolName: "app", accessibilityDescription: nil)!)
                    .resizable().frame(width: SettingsListMetrics.iconSize, height: SettingsListMetrics.iconSize).accessibilityHidden(true)
                Text(entry.name).lineLimit(1)
                Spacer(minLength: 8)
            }.accessibilityElement(children: .combine)
            // Every row keeps the accessory's slot, so nothing shifts when a button appears. In app rules it sits before
            // the menu, so the menus end on the same trailing edge as the controls in the sections above.
            if !exclusions { accessoryButton(accessory, entry: entry).frame(width: SettingsListMetrics.accessoryWidth) }
            if !exclusions {
                Picker("Text style for " + entry.name, selection: styleBinding(entry.id)) {
                    Text("Unformatted").tag(ApplicationTextStyle.unformatted)
                    Text("Formatted").tag(ApplicationTextStyle.formatted)
                    Divider()
                    Text("Do not insert").tag(ApplicationTextStyle.doNotInsert)
                }.labelsHidden().fixedSize()
            }
            if exclusions { accessoryButton(accessory, entry: entry).frame(width: SettingsListMetrics.accessoryWidth) }
        }
        .contentShape(Rectangle())
        .onHover { hoveredEntry = $0 ? entry.id : (hoveredEntry == entry.id ? nil : hoveredEntry) }
        .contextMenu {
            switch accessory {
            case .remove: Button("Remove") { remove(entry.id) }
            case .restoreDefault: Button("Restore Default") { settings.configuration.profiles.removeOverride(for: entry.id) }
            case .none: EmptyView()
            }
        }
    }

    @ViewBuilder private func accessoryButton(_ accessory: ApplicationRowAccessory, entry: AppExceptionEntry) -> some View {
        switch accessory {
        case .remove:
            Button { remove(entry.id) } label: {
                Image(systemName: "minus.circle.fill").foregroundStyle(Color(nsColor: .secondaryLabelColor))
            }
            .buttonStyle(.borderless)
            .help("Remove " + entry.name)
            .accessibilityLabel("Remove " + entry.name)
            .opacity(hoveredEntry == entry.id ? 1 : 0)
        case .restoreDefault:
            Button { settings.configuration.profiles.removeOverride(for: entry.id) } label: {
                Image(systemName: "arrow.counterclockwise").foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("Restore the default for " + entry.name)
            .accessibilityLabel("Restore the default for " + entry.name)
        case .none:
            Color.clear.accessibilityHidden(true)
        }
    }

    private func styleBinding(_ identifier: String) -> Binding<ApplicationTextStyle> {
        Binding(get: { ApplicationTextStyle(settings.configuration.profiles.profile(forBundleIdentifier: identifier)) },
                set: { settings.configuration.profiles.setStyle($0, for: identifier) })
    }

    private func add() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Add"
        guard panel.runModal() == .OK, let url = panel.url, let identifier = Bundle(url: url)?.bundleIdentifier,
              !entries.contains(where: { $0.id.caseInsensitiveCompare(identifier) == .orderedSame }) else { return }
        if exclusions { settings.configuration.textRepair.excludedApplications.insert(identifier) }
        else { settings.configuration.profiles.overrides[identifier] = settings.configuration.profiles.profile(forBundleIdentifier: identifier) }
    }

    private func remove(_ identifier: String) {
        if exclusions {
            settings.configuration.textRepair.excludedApplications = settings.configuration.textRepair.excludedApplications.filter {
                $0.caseInsensitiveCompare(identifier) != .orderedSame
            }
        } else { settings.configuration.profiles.removeOverride(for: identifier) }
        if hoveredEntry == identifier { hoveredEntry = nil }
    }
}

/// The measurements the application and provider rows share.
enum SettingsListMetrics {
    static let iconSize: CGFloat = 20
    /// The trailing slot for a row's remove, reset or chevron mark.
    static let accessoryWidth: CGFloat = 16
}

/// The last row of a grouped list, which adds an entry.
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
        HStack(spacing: 8) {
            configuration.icon.font(.system(size: 16)).frame(width: SettingsListMetrics.iconSize, height: SettingsListMetrics.iconSize)
            configuration.title
        }
    }
}
