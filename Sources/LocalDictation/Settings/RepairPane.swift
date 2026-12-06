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

struct RepairPane: View {
    @ObservedObject var settings: DictationSettings
    @ObservedObject var catalogs: CloudModelCatalogStore
    let availability: AppleIntelligenceAvailability
    let focused: FocusState<SettingsAnchor?>.Binding
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    private var repair: TextRepairConfiguration { settings.configuration.textRepair }
    private var selection: SelectionEditConfiguration { settings.configuration.selectionEdit }

    var body: some View {
        Form {
            Section {
                LabeledContent("Mode:") {
                    RepairModeControl(mode: $settings.configuration.textRepair.mode, availability: availability).fixedSize()
                }
                availabilityRow
                if repair.mode == .cloud {
                    Text(RepairModeControl.disclosure + ". Audio stays on this Mac.").font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 300, alignment: .leading)
                }
            }
            if repair.mode == .cloud {
                SettingsGroupSeparator()
                Section {
                    CloudRepairFields(settings: settings, catalogs: catalogs, purpose: .repair,
                                      availability: availability, focused: focused)
                }
            }
            SettingsGroupSeparator()
            Section {
                Picker("Edit selection:", selection: $settings.configuration.selectionEdit.mode) {
                    ForEach(SelectionEditMode.allCases, id: \.self) { mode in
                        if mode != .appleIntelligence || availability != .unsupported || selection.mode == .appleIntelligence {
                            Text(mode.title).tag(mode)
                        }
                    }
                }.fixedSize()
                if selection.mode == .cloud {
                    Text("Sends the selected text and spoken instruction to this provider.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 300, alignment: .leading)
                    CloudRepairFields(settings: settings, catalogs: catalogs, purpose: .selectionEdit,
                                      availability: availability, focused: focused)
                } else if selection.mode == .followRepair {
                    Text("Uses Repair’s cloud model if enabled, with Apple Intelligence when available.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 300, alignment: .leading)
                } else if availability == .unsupported {
                    Text("Apple Intelligence is unavailable on this Mac.").font(.caption).foregroundStyle(.secondary)
                }
            }
            SettingsGroupSeparator()
            Section {
                ApplicationList(settings: settings, exclusions: true)
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: repair.mode)
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: selection.mode)
    }

    @ViewBuilder private var availabilityRow: some View {
        if availability == .disabledInSystemSettings {
            SettingsProblemFootnote(problem: .appleIntelligence(chosen: repair.mode == .appleIntelligence || selection.mode == .appleIntelligence) {
                openURL(SettingsAttention.appleIntelligenceSettingsURL)
            })
        } else if availability == .preparing && (repair.mode == .appleIntelligence || (repair.mode == .cloud && repair.offlineFallback)
                                                  || selection.mode != .cloud || selection.offlineFallback) {
            Text("Apple Intelligence is getting ready").foregroundStyle(.secondary)
        }
    }
}

struct RepairFieldAnchors {
    let baseURL: SettingsAnchor
    let key: SettingsAnchor
    let model: SettingsAnchor

    init(_ purpose: TextModelPurpose) {
        switch purpose {
        case .repair: (baseURL, key, model) = (.baseURL, .key, .model)
        case .selectionEdit: (baseURL, key, model) = (.selectionBaseURL, .selectionKey, .selectionModel)
        }
    }
}

private struct CloudRepairFields: View {
    private struct EditorIdentity: Hashable {
        let field: SettingsAnchor
        let endpoint: RepairEndpoint?
    }
    @ObservedObject var settings: DictationSettings
    @ObservedObject var catalogs: CloudModelCatalogStore
    let purpose: TextModelPurpose
    let availability: AppleIntelligenceAvailability
    let focused: FocusState<SettingsAnchor?>.Binding
    @State private var editingEndpoint = false

    private var configuration: Binding<TextRepairConfiguration> {
        $settings.configuration[dynamicMember: purpose.configuration]
    }

    var body: some View {
        let repair = configuration.wrappedValue
        let anchors = RepairFieldAnchors(purpose)
        Picker("Provider:", selection: Binding(get: { configuration.wrappedValue.provider }, set: { provider in
            var updated = configuration.wrappedValue
            updated.provider = provider
            updated.modelID = ""
            configuration.wrappedValue = updated
        })) {
            ForEach(CloudRepairProvider.allCases.filter { $0 != .custom }, id: \.self) {
                Text($0.displayName).tag($0)
            }
            Divider()
            Text(CloudRepairProvider.custom.displayName).tag(CloudRepairProvider.custom)
        }.fixedSize()
        if repair.provider == .custom {
            RepairBaseURLField(configuration: configuration, editingEndpoint: $editingEndpoint, focused: focused, anchor: anchors.baseURL)
                .settingsAnchor(anchors.baseURL)
        }
        RepairKeyControls(settings: settings, catalogs: catalogs, purpose: purpose, endpoint: repair.endpoint, focused: focused)
            .id(EditorIdentity(field: anchors.key, endpoint: repair.endpoint)).disabled(editingEndpoint).settingsAnchor(anchors.key)
            .onChange(of: repair.endpoint, initial: true) { catalogs.load(settings, purpose: purpose) }
        CloudModelPicker(settings: settings, catalogs: catalogs, purpose: purpose, endpoint: repair.endpoint, focused: focused)
            .id(EditorIdentity(field: anchors.model, endpoint: repair.endpoint)).disabled(editingEndpoint).settingsAnchor(anchors.model)
        if availability != .unsupported {
            Toggle("Fall back to Apple Intelligence offline", isOn: Binding(get: {
                repair.offlineFallback && availability != .disabledInSystemSettings
            }, set: { configuration.offlineFallback.wrappedValue = $0 }))
            .disabled(availability == .disabledInSystemSettings)
        }
    }
}

private struct RepairBaseURLField: View {
    @Binding var configuration: TextRepairConfiguration
    @Binding var editingEndpoint: Bool
    let focused: FocusState<SettingsAnchor?>.Binding
    let anchor: SettingsAnchor
    @State private var draft = ""
    @State private var committed = false
    private var saved: String { configuration.baseURL }

    var body: some View {
        LabeledContent("Base URL:") {
            VStack(alignment: .leading, spacing: 4) {
                TextField("Base URL", text: $draft, prompt: Text("https://api.example.com/v1"))
                    .labelsHidden().textFieldStyle(.roundedBorder).autocorrectionDisabled().frame(width: 260)
                    .focused(focused, equals: anchor).onSubmit { commit() }
                if !draft.isEmpty, case .failure(let reason) = RepairEndpoint.validate(draft), committed || reason == .insecure {
                    Text(reason.rawValue).font(.caption).foregroundStyle(.red)
                }
            }
        }
        .onChange(of: saved, initial: true) { draft = saved; committed = true; editingEndpoint = false }
        .onChange(of: draft) { editingEndpoint = draft != saved }
        .onDisappear { editingEndpoint = false }
        .onChange(of: focused.wrappedValue) { old, new in
            if old == anchor && new != anchor { commit() }
            if new == anchor { committed = false }
        }
    }

    private func commit() {
        guard configuration.provider == .custom else { return }
        draft = (try? RepairEndpoint.validate(draft).get())?.absoluteString ?? draft.trimmingCharacters(in: .whitespacesAndNewlines)
        committed = true
        editingEndpoint = false
        guard draft != saved else { return }
        var repair = configuration
        let original = repair.endpoint
        repair.baseURL = draft
        if repair.endpoint != original { repair.modelID = "" }
        configuration = repair
    }
}
