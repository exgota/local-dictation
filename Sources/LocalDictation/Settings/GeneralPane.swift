import AppKit
import DictationCore
import SwiftUI

struct GeneralPane: View {
    @ObservedObject var settings: DictationSettings
    let notices: SettingsNotices
    let suspendShortcuts: (Bool) -> Void
    let previewSound: () -> Void
    let openPermission: (String) -> Void
    let checkForUpdates: () -> Void
    @StateObject private var devices = AudioInputDeviceCatalog()
    @State private var capturesKey = false

    private var triggerChoices: [TriggerKey] {
        var choices: [TriggerKey] = [.function, .rightCommand, .rightOption]
        if case .key = settings.configuration.trigger { choices.append(settings.configuration.trigger) }
        return choices
    }

    var body: some View {
        Form {
            if notices.microphoneOff || notices.accessibilityOff || fnConflict || settings.pendingUpdateVersion != nil {
                Section {
                    if notices.microphoneOff {
                        notice("Microphone access is off", button: "Open System Settings") {
                            openPermission(PermissionMonitor.microphoneSettingsAnchor)
                        }.settingsAnchor(.microphone)
                    }
                    if notices.accessibilityOff {
                        notice("Accessibility access is off", button: "Open System Settings") {
                            openPermission(PermissionMonitor.accessibilitySettingsAnchor)
                        }.settingsAnchor(.accessibility)
                    }
                    if fnConflict {
                        notice("macOS also uses the fn key", detail: "Set “Press fn key to” to “Do Nothing”.",
                               color: .orange, button: "Open Keyboard Settings") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
                        }.settingsAnchor(.functionKey)
                    }
                    if let version = settings.pendingUpdateVersion {
                        notice("Version \(version) is available", icon: "arrow.down.circle.fill", color: .accentColor,
                               button: "Install update…", action: checkForUpdates).settingsAnchor(.update)
                    }
                }
            }
            Section("Dictation") {
                CompactSettingsRows {
                    Picker("Dictation key", selection: Binding(get: { triggerChoices.firstIndex(of: settings.configuration.trigger) ?? 0 }, set: {
                        if triggerChoices.indices.contains($0) { settings.configuration.trigger = triggerChoices[$0] }
                        else { capturesKey = true }
                    })) {
                        ForEach(triggerChoices.indices, id: \.self) { Text(triggerChoices[$0].displayName).tag($0) }
                        Divider()
                        Text("Other key…").tag(-1)
                    }
                    Picker("Recording mode", selection: $settings.configuration.triggerMode) {
                        Text("Press to start and stop").tag(TriggerMode.toggle)
                        Text("Hold to record").tag(TriggerMode.hold)
                        Text("Hold, or double-press to lock").tag(TriggerMode.doubleTapLock)
                    }
                }
            }
            Section("Shortcuts") {
                CompactSettingsRows {
                    LabeledContent("Paste last dictation") {
                        SettingsShortcutField(chord: $settings.configuration.repasteChord, suspendShortcuts: suspendShortcuts)
                    }
                    LabeledContent("Pause all shortcuts") {
                        SettingsShortcutField(chord: $settings.configuration.pauseChord, suspendShortcuts: suspendShortcuts)
                    }
                }
            }
            Section("Recording") {
                CompactSettingsRows {
                    Picker("Microphone", selection: $settings.configuration.inputDeviceIdentifier) {
                        Text("System default").tag(String?.none)
                        Divider()
                        ForEach(devices.devices, id: \.identifier) { Text($0.name).tag(Optional($0.identifier)) }
                        if let id = settings.configuration.inputDeviceIdentifier, !devices.devices.contains(where: { $0.identifier == id }) {
                            Text("Unavailable microphone").tag(Optional(id))
                        }
                    }
                    LabeledContent("Dictation sounds") {
                        Slider(value: $settings.configuration.cueVolume) { Text("Dictation sounds") } minimumValueLabel: {
                            Image(systemName: "speaker.slash.fill")
                        } maximumValueLabel: { Image(systemName: "speaker.wave.3.fill") } onEditingChanged: { editing in
                            if !editing { previewSound() }
                        }.labelsHidden().frame(width: 160)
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
        }
        .sheet(isPresented: $capturesKey) {
            DictationKeyCaptureSheet(suspendShortcuts: suspendShortcuts) { key in
                if let key { settings.configuration.trigger = key }
                capturesKey = false
            }
        }
    }

    private var fnConflict: Bool { notices.functionKeyConflict && settings.configuration.trigger == .function }

    private func notice(_ title: String, detail: String? = nil, icon: String = "exclamationmark.triangle.fill",
                        color: Color = .red, button: String, action: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: icon).foregroundStyle(color)
            VStack(alignment: .leading) {
                Text(title)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }.accessibilityElement(children: .combine)
            Spacer()
            Button(button, action: action).fixedSize()
        }
    }
}

/// Keep all eight General controls in view at the fixed window height.
private struct CompactSettingsRows<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        Group(subviews: content) { rows in
            VStack(spacing: 0) {
                ForEach(rows.indices, id: \.self) { index in
                    if index != rows.startIndex { Divider() }
                    rows[index].frame(minHeight: 25)
                }
            }
        }
    }
}
