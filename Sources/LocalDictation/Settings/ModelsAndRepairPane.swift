import SwiftUI

struct RepairModeControl: NSViewRepresentable {
    static let disclosure = "Sends dictated text and your corrections to a provider of your choice"
    @Binding var mode: TextRepairMode
    let availability: AppleIntelligenceAvailability

    private var modes: [TextRepairMode] { availability == .unsupported ? [.off, .cloud] : TextRepairMode.allCases }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }
    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(labels: modes.map(\.title), trackingMode: .selectOne,
                                         target: context.coordinator, action: #selector(Coordinator.selectMode(_:)))
        control.segmentStyle = .automatic
        control.setAccessibilityLabel("Mode")
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.parent = self
        control.segmentCount = modes.count
        for (index, item) in modes.enumerated() {
            control.setLabel(item.title, forSegment: index)
            control.setEnabled(item != .appleIntelligence || availability != .disabledInSystemSettings, forSegment: index)
            control.setToolTip(item == .cloud ? Self.disclosure : nil, forSegment: index)
        }
        control.selectedSegment = modes.firstIndex(of: mode) ?? 0
    }

    @MainActor final class Coordinator: NSObject {
        var parent: RepairModeControl
        init(parent: RepairModeControl) { self.parent = parent }
        @objc func selectMode(_ control: NSSegmentedControl) {
            let index = control.selectedSegment
            guard parent.modes.indices.contains(index), control.isEnabled(forSegment: index) else { return }
            parent.mode = parent.modes[index]
        }
    }
}

struct ModelsAndRepairPane: View {
    @ObservedObject var settings: DictationSettings
    @ObservedObject var catalogs: CloudModelCatalogStore
    let model: ModelController.State
    let availability: AppleIntelligenceAvailability
    let focused: FocusState<SettingsAnchor?>.Binding
    let download: () -> Void
    let cancelDownload: () -> Void
    private struct EditorIdentity: Hashable {
        let field: SettingsAnchor
        let endpoint: RepairEndpoint?
    }
    @State private var editingEndpoint = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var repair: TextRepairConfiguration { settings.configuration.textRepair }

    var body: some View {
        Form {
            Section("Speech model") {
                LabeledContent("Parakeet Ultra") {
                    switch model {
                    case .ready: Label("Ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    case .notInstalled: Button("Download", action: download)
                    case .failed:
                        Text("Download failed").foregroundStyle(.red)
                        Button("Try again", action: download)
                    case .loading: ProgressView().controlSize(.small)
                    case .installing(_, let fraction):
                        ProgressView(value: fraction).frame(maxWidth: 105)
                        Text(fraction, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                        Button("Cancel", action: cancelDownload)
                    }
                }.settingsAnchor(.speechModel)
            }
            Section("Text repair") {
                LabeledContent("Mode") {
                    RepairModeControl(mode: $settings.configuration.textRepair.mode, availability: availability).fixedSize()
                }
                availabilityRow
                if repair.mode == .cloud {
                    if availability != .unsupported {
                        Toggle("Fall back to Apple Intelligence offline", isOn: Binding(get: {
                            repair.offlineFallback && availability != .disabledInSystemSettings
                        }, set: { settings.configuration.textRepair.offlineFallback = $0 }))
                        .disabled(availability == .disabledInSystemSettings)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Picker("Provider", selection: Binding(get: { repair.provider }, set: { provider in
                            var updated = repair
                            updated.provider = provider
                            updated.modelID = ""
                            settings.configuration.textRepair = updated
                        })) {
                            ForEach(CloudRepairProvider.allCases.filter { $0 != .custom }, id: \.self) {
                                Text($0.displayName).tag($0)
                            }
                            Divider()
                            Text(CloudRepairProvider.custom.displayName).tag(CloudRepairProvider.custom)
                        }
                        Text(RepairModeControl.disclosure).font(.caption).foregroundStyle(.secondary)
                    }
                    if repair.provider == .custom {
                        RepairBaseURLField(settings: settings, editingEndpoint: $editingEndpoint, focused: focused).settingsAnchor(.baseURL)
                    }
                    RepairKeyControls(settings: settings, catalogs: catalogs, endpoint: repair.endpoint, focused: focused)
                        .id(EditorIdentity(field: .key, endpoint: repair.endpoint))
                        .disabled(editingEndpoint).settingsAnchor(.key)
                    CloudModelPicker(settings: settings, catalogs: catalogs, endpoint: repair.endpoint, focused: focused)
                        .id(EditorIdentity(field: .model, endpoint: repair.endpoint))
                        .disabled(editingEndpoint).settingsAnchor(.model)
                }
            }
        }.animation(reduceMotion ? nil : .snappy(duration: 0.22), value: repair.mode)
    }

    @ViewBuilder private var availabilityRow: some View {
        if availability == .disabledInSystemSettings {
            HStack {
                let chosen = repair.mode == .appleIntelligence
                if chosen { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                VStack(alignment: .leading) {
                    Text(chosen ? "Apple Intelligence is off in System Settings" : "Turn on Apple Intelligence in System Settings")
                    if chosen { Text("Turn it on, or choose another mode.").font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                Button("Open Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension")!)
                }.fixedSize()
            }.settingsAnchor(.appleIntelligence)
        } else if availability == .preparing && (repair.mode == .appleIntelligence || (repair.mode == .cloud && repair.offlineFallback)) {
            Text("Apple Intelligence is getting ready").foregroundStyle(.secondary)
        }
    }
}

private struct RepairBaseURLField: View {
    @ObservedObject var settings: DictationSettings
    @Binding var editingEndpoint: Bool
    let focused: FocusState<SettingsAnchor?>.Binding
    @State private var draft = ""
    @State private var committed = false
    private var saved: String { settings.configuration.textRepair.baseURL }

    var body: some View {
        VStack(alignment: .leading) {
            LabeledContent("Base URL") {
                TextField("Base URL", text: $draft, prompt: Text("https://api.example.com/v1"))
                    .labelsHidden().textFieldStyle(.roundedBorder).autocorrectionDisabled().frame(maxWidth: 255)
                    .focused(focused, equals: .baseURL).onSubmit { commit() }
            }
            if !draft.isEmpty, case .failure(let reason) = RepairEndpoint.validate(draft), committed || reason == .insecure {
                Text(reason.rawValue).font(.caption).foregroundStyle(.red)
            }
        }
        .onChange(of: saved, initial: true) { draft = saved; committed = true; editingEndpoint = false }
        .onChange(of: draft) { editingEndpoint = draft != saved }
        .onDisappear { editingEndpoint = false }
        .onChange(of: focused.wrappedValue) { old, new in
            if old == .baseURL && new != .baseURL { commit() }
            if new == .baseURL { committed = false }
        }
    }

    private func commit() {
        guard settings.configuration.textRepair.provider == .custom else { return }
        draft = (try? RepairEndpoint.validate(draft).get())?.absoluteString ?? draft.trimmingCharacters(in: .whitespacesAndNewlines)
        committed = true
        editingEndpoint = false
        guard draft != saved else { return }
        var repair = settings.configuration.textRepair
        let original = repair.endpoint
        repair.baseURL = draft
        if repair.endpoint != original { repair.modelID = "" }
        settings.configuration.textRepair = repair
    }
}
