import DictationCore
import SwiftUI

struct GeneralPane: View {
    @ObservedObject var settings: DictationSettings
    let notices: SettingsNotices
    let suspendShortcuts: (Bool) -> Void
    let previewSound: () -> Void
    let openPermission: (String) -> Void
    let download: () -> Void
    let cancelDownload: () -> Void
    let checkForUpdates: () -> Void
    let showReleaseNotes: () -> Void
    @ObservedObject private var devices = AudioInputDeviceCatalog.shared
    @ObservedObject private var openAtLogin = OpenAtLoginController.shared
    @State private var capturesKey = false
    @Environment(\.openURL) private var openURL

    private var triggerChoices: [TriggerKey] {
        var choices: [TriggerKey] = [.function, .rightCommand, .rightOption]
        if case .key = settings.configuration.trigger { choices.append(settings.configuration.trigger) }
        return choices
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Speech model") {
                    HStack(spacing: 8) {
                        Text("Parakeet Ultra").foregroundStyle(.secondary)
                        SpeechModelStatus(model: notices.model, download: download, cancelDownload: cancelDownload)
                    }
                }.settingsAnchor(.speechModel)
                if let version = settings.pendingUpdateVersion {
                    SettingsUpdateRow(version: version, install: checkForUpdates).settingsAnchor(.update)
                }
                Toggle("Open at login", isOn: Binding(get: { openAtLogin.isEnabled }, set: { openAtLogin.setEnabled($0) }))
            }
            Section {
                Picker("Dictation key", selection: Binding(get: { triggerChoices.firstIndex(of: settings.configuration.trigger) ?? 0 }, set: {
                    if triggerChoices.indices.contains($0) { settings.configuration.trigger = triggerChoices[$0] }
                    else { capturesKey = true }
                })) {
                    ForEach(triggerChoices.indices, id: \.self) { Text(triggerChoices[$0].displayName).tag($0) }
                    Divider()
                    Text("Other key…").tag(-1)
                }
                if !dictationKeyProblems.isEmpty { SettingsProblemFootnoteGroup(problems: dictationKeyProblems) }
                // One line keeps General inside a small screen with Open at login added; the help tag says why F18.
                Toggle("F18 also starts dictation", isOn: $settings.configuration.acceptsAdditionalTrigger)
                    .help("For a mouse button mapped to F18 in the mouse’s own software.")
                Picker("Recording mode", selection: $settings.configuration.triggerMode) {
                    ForEach(Self.recordingModes, id: \.mode) { Text($0.title).tag($0.mode) }
                }
            }
            Section {
                LabeledContent("Paste last dictation") {
                    SettingsShortcutField(chord: $settings.configuration.repasteChord, suspendShortcuts: suspendShortcuts,
                                          isAssignedElsewhere: { settings.configuration.assignsChord($0, toAnotherShortcutThan: .repaste) })
                }
                LabeledContent("Edit selection") {
                    SettingsShortcutField(shortcut: $settings.configuration.editShortcut, allowsModifierOnly: true,
                                          suspendShortcuts: suspendShortcuts,
                                          isAssignedElsewhere: { settings.configuration.assignsChord($0, toAnotherShortcutThan: .edit) })
                        .help("Use two or more modifiers, or a shortcut like Option-Shift-E. Tap to start and stop, or hold while speaking.")
                }
                LabeledContent("Pause all shortcuts") {
                    SettingsShortcutField(chord: $settings.configuration.pauseChord, suspendShortcuts: suspendShortcuts,
                                          isAssignedElsewhere: { settings.configuration.assignsChord($0, toAnotherShortcutThan: .pause) })
                }
                Toggle(isOn: $settings.configuration.stopAndSubmitOnCommandReturn) {
                    Text("Stop and send with ⌘↩")
                    Text(settings.configuration.commandReturnIsAssigned
                         ? "Reassign the other ⌘↩ shortcut to use this."
                         : Self.stopAndSendExplanation)
                }
                .disabled(settings.configuration.commandReturnIsAssigned && !settings.configuration.stopAndSubmitOnCommandReturn)
            }
            Section {
                Picker("Microphone", selection: $settings.configuration.inputDeviceIdentifier) {
                    Text("System default").tag(String?.none)
                    Divider()
                    ForEach(devices.devices, id: \.identifier) { Text($0.name).tag(Optional($0.identifier)) }
                    if let id = settings.configuration.inputDeviceIdentifier, !devices.devices.contains(where: { $0.identifier == id }) {
                        Text("Unavailable microphone").tag(Optional(id))
                    }
                }
                if notices.microphoneOff {
                    SettingsProblemFootnote(problem: .microphone { openPermission(PermissionMonitor.microphoneSettingsAnchor) })
                }
                LabeledContent("Dictation sounds") {
                    Slider(value: $settings.configuration.cueVolume) { Text("Dictation sounds") } minimumValueLabel: {
                        Image(systemName: "speaker.slash.fill").foregroundStyle(.secondary)
                    } maximumValueLabel: { Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary) } onEditingChanged: { editing in
                        if !editing { previewSound() }
                    }.labelsHidden().frame(width: 180)
                }
                Picker("Stop after silence", selection: Binding(get: {
                    settings.configuration.stopsAfterSilence ? settings.configuration.silenceStopSeconds : nil
                }, set: { seconds in
                    settings.configuration.stopsAfterSilence = seconds != nil
                    if let seconds { settings.configuration.silenceStopSeconds = seconds }
                })) {
                    Text("Never").tag(Double?.none)
                    Divider()
                    ForEach(Array(Set([2, 3, 5, 8, settings.configuration.silenceStopSeconds])).sorted(), id: \.self) {
                        Text("\($0.formatted()) seconds").tag(Optional($0))
                    }
                }
                Picker("Recording limit", selection: $settings.configuration.maximumRecordingMinutes) {
                    ForEach(Array(Set([10, 20, 30, 60, settings.configuration.maximumRecordingMinutes])).sorted(), id: \.self) {
                        Text($0 == 60 ? "1 hour" : "\($0) minutes").tag($0)
                    }
                }
            }
        }
        // The link sits in the form's bottom margin: a row or a section footer pushes General past a small screen.
        .contentMargins(.bottom, 12, for: .scrollContent)
        .overlay(alignment: .bottomTrailing) {
            Button(ReleaseNotes.title + "…", action: showReleaseNotes)
                .buttonStyle(.link)
                .font(.footnote)
                .padding(.trailing, 20)
                .padding(.bottom, 9)
        }
        .sheet(isPresented: $capturesKey) {
            DictationKeyCaptureSheet(suspendShortcuts: suspendShortcuts,
                                     isAssignedElsewhere: { settings.configuration.assignsChord($0, toAnotherShortcutThan: .dictation) }) { key in
                if let key { settings.configuration.trigger = key }
                capturesKey = false
            }
        }
    }

    /// What Stop and send with ⌘↩ does once the text is in: it presses the same chord, not a plain Return.
    static let stopAndSendExplanation = "Inserts the text, then presses ⌘↩."

    /// The recording modes in menu order, with the names the Recording mode menu shows.
    static let recordingModes: [(mode: TriggerMode, title: String)] = [
        (.toggle, "Toggle"), (.hold, "Push to talk"), (.doubleTapLock, "Push to talk, double-press to lock"),
    ]

    private var fnConflict: Bool { notices.functionKeyConflict && settings.configuration.trigger == .function }

    /// The problems that stop the dictation key working, blocking first. They read as one footer under the key.
    private var dictationKeyProblems: [SettingsProblem] {
        var problems: [SettingsProblem] = []
        if notices.accessibilityOff {
            problems.append(.accessibility { openPermission(PermissionMonitor.accessibilitySettingsAnchor) })
        }
        if fnConflict { problems.append(.functionKey { openURL(SettingsAttention.keyboardSettingsURL) }) }
        return problems
    }
}

/// The download state of the speech model, beside its name.
struct SpeechModelStatus: View {
    let model: ModelController.State
    let download: () -> Void
    let cancelDownload: () -> Void

    var downloadTitle = "Download"

    var body: some View {
        switch model {
        case .ready: Label("Ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .notInstalled: Button(downloadTitle, action: download)
        case .failed(let stage, _):
            Text(stage == .download ? "Download failed" : "Couldn’t load").foregroundStyle(.red)
            Button("Try again", action: download)
        case .loading: ProgressView().controlSize(.small)
        case .installing(let phase, let fraction):
            ProgressView(value: fraction).frame(width: 90).accessibilityLabel(phase.displayName).help(phase.displayName)
            Text(fraction, format: .percent.precision(.fractionLength(0))).monospacedDigit()
            Button("Cancel", action: cancelDownload)
        }
    }
}
