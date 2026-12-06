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
    @StateObject private var devices = AudioInputDeviceCatalog()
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
                LabeledContent("Speech model:") {
                    HStack(spacing: 8) {
                        Text("Parakeet Ultra")
                        SpeechModelStatus(model: notices.model, download: download, cancelDownload: cancelDownload)
                    }
                }.settingsAnchor(.speechModel)
                if let version = settings.pendingUpdateVersion {
                    SettingsUpdateRow(version: version, install: checkForUpdates).settingsAnchor(.update)
                }
            }
            SettingsGroupSeparator()
            Section {
                Picker("Dictation key:", selection: Binding(get: { triggerChoices.firstIndex(of: settings.configuration.trigger) ?? 0 }, set: {
                    if triggerChoices.indices.contains($0) { settings.configuration.trigger = triggerChoices[$0] }
                    else { capturesKey = true }
                })) {
                    ForEach(triggerChoices.indices, id: \.self) { Text(triggerChoices[$0].displayName).tag($0) }
                    Divider()
                    Text("Other key…").tag(-1)
                }.fixedSize()
                if !dictationKeyProblems.isEmpty { SettingsProblemFootnoteGroup(problems: dictationKeyProblems) }
                Picker("Recording mode:", selection: $settings.configuration.triggerMode) {
                    Text("Press to start and stop").tag(TriggerMode.toggle)
                    Text("Hold to record").tag(TriggerMode.hold)
                    Text("Hold, or double-press to lock").tag(TriggerMode.doubleTapLock)
                }.fixedSize()
            }
            SettingsGroupSeparator()
            Section {
                LabeledContent("Paste last dictation:") {
                    SettingsShortcutField(chord: $settings.configuration.repasteChord, suspendShortcuts: suspendShortcuts,
                                          isAssignedElsewhere: { settings.configuration.assignsChord($0, toAnotherShortcutThan: .repaste) })
                }
                LabeledContent("Stop and send:") {
                    VStack(alignment: .leading, spacing: 2) {
                        Toggle("Press ⌘↩ while dictating", isOn: $settings.configuration.stopAndSubmitOnCommandReturn)
                            .disabled(settings.configuration.commandReturnIsAssigned && !settings.configuration.stopAndSubmitOnCommandReturn)
                        Text(settings.configuration.commandReturnIsAssigned
                             ? "Reassign the existing ⌘↩ shortcut to enable this."
                             : "Outside dictation, ⌘↩ works as usual.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                LabeledContent("Edit selection:") {
                    SettingsShortcutField(shortcut: $settings.configuration.editShortcut, allowsModifierOnly: true,
                                          suspendShortcuts: suspendShortcuts,
                                          isAssignedElsewhere: { settings.configuration.assignsChord($0, toAnotherShortcutThan: .edit) })
                        .help("Use two or more modifiers, or a shortcut like Option-Shift-E. Tap to start and stop, or hold while speaking.")
                }
                LabeledContent("Pause all shortcuts:") {
                    SettingsShortcutField(chord: $settings.configuration.pauseChord, suspendShortcuts: suspendShortcuts,
                                          isAssignedElsewhere: { settings.configuration.assignsChord($0, toAnotherShortcutThan: .pause) })
                }
            }
            SettingsGroupSeparator()
            Section {
                Picker("Microphone:", selection: $settings.configuration.inputDeviceIdentifier) {
                    Text("System default").tag(String?.none)
                    Divider()
                    ForEach(devices.devices, id: \.identifier) { Text($0.name).tag(Optional($0.identifier)) }
                    if let id = settings.configuration.inputDeviceIdentifier, !devices.devices.contains(where: { $0.identifier == id }) {
                        Text("Unavailable microphone").tag(Optional(id))
                    }
                }.fixedSize()
                if notices.microphoneOff {
                    SettingsProblemFootnote(problem: .microphone { openPermission(PermissionMonitor.microphoneSettingsAnchor) })
                }
                LabeledContent("Dictation sounds:") {
                    Slider(value: $settings.configuration.cueVolume) { Text("Dictation sounds") } minimumValueLabel: {
                        Image(systemName: "speaker.slash.fill")
                    } maximumValueLabel: { Image(systemName: "speaker.wave.3.fill") } onEditingChanged: { editing in
                        if !editing { previewSound() }
                    }.labelsHidden().frame(width: 180)
                }
                Picker("Stop after silence:", selection: Binding(get: {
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
                }.fixedSize()
                Picker("Recording limit:", selection: $settings.configuration.maximumRecordingMinutes) {
                    ForEach(Array(Set([10, 20, 30, 60, settings.configuration.maximumRecordingMinutes])).sorted(), id: \.self) {
                        Text($0 == 60 ? "1 hour" : "\($0) minutes").tag($0)
                    }
                }.fixedSize()
            }
            SettingsGroupSeparator()
            Section {
                LabeledContent("Advanced:") {
                    Toggle("Use F18 as a second dictation key", isOn: $settings.configuration.acceptsAdditionalTrigger)
                        .help("For a mouse button mapped to F18")
                }
            }
        }
        .sheet(isPresented: $capturesKey) {
            DictationKeyCaptureSheet(suspendShortcuts: suspendShortcuts,
                                     isAssignedElsewhere: { settings.configuration.assignsChord($0, toAnotherShortcutThan: .dictation) }) { key in
                if let key { settings.configuration.trigger = key }
                capturesKey = false
            }
        }
    }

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
