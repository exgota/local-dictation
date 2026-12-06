import SwiftUI

struct CloudModelPicker: View {
    @ObservedObject var settings: DictationSettings
    @ObservedObject var catalogs: CloudModelCatalogStore
    let purpose: TextModelPurpose
    let endpoint: RepairEndpoint?
    let focused: FocusState<SettingsAnchor?>.Binding
    @State private var enteringID = false
    @State private var draft = ""

    private var repair: TextRepairConfiguration { settings.configuration[keyPath: purpose.configuration] }
    private var anchors: RepairFieldAnchors { .init(purpose) }
    private var catalogState: CloudModelCatalogStore.State { catalogs.state(for: purpose) }
    private var models: [CloudModel]? { catalogs.models(for: repair.endpoint) }
    private var recommended: String? {
        var automatic = repair
        automatic.modelID = ""
        return automatic.resolvedModel(catalog: models)
    }
    private var manual: Bool {
        enteringID || catalogState.status == .unlisted || (!repair.modelID.isEmpty && !(models ?? []).contains { $0.id == repair.modelID })
    }
    private var placeholder: String? {
        if repair.endpoint == nil { return "Enter base URL to load models" }
        if repair.provider != .custom && catalogState.location == nil { return "Save API key to load models" }
        if catalogState.status == .loading && models == nil { return "Loading models…" }
        return nil
    }
    private var note: String? {
        if catalogState.status == .unlisted { return "This server doesn’t list models. Enter a model ID." }
        if catalogState.status == .failed { return models == nil ? "Couldn’t load models." : "Couldn’t refresh models." }
        if catalogState.status == .loaded, manual, !repair.modelID.isEmpty {
            return "Not listed by \(repair.provider == .custom ? "this server" : repair.provider.shortName). Use Test to check it."
        }
        return nil
    }

    private enum Choice: Hashable { case automatic, model(String), custom, none }
    private var choice: Binding<Choice> {
        Binding(get: {
            if manual { return .custom }
            if !repair.modelID.isEmpty && repair.modelID != recommended { return .model(repair.modelID) }
            return recommended == nil ? .none : .automatic
        }, set: { selected in
            switch selected {
            case .custom: enteringID = true; draft = repair.modelID; focused.wrappedValue = anchors.model
            case .automatic: enteringID = false; settings.configuration[keyPath: purpose.configuration].modelID = ""
            case .model(let id): enteringID = false; settings.configuration[keyPath: purpose.configuration].modelID = id
            case .none: break
            }
        })
    }

    var body: some View {
        LabeledContent("Model:") { VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                if let placeholder {
                    Picker("Model", selection: .constant(0)) { Text(placeholder).tag(0) }.labelsHidden().disabled(true)
                        .frame(maxWidth: 260, alignment: .leading)
                } else {
                    let remaining = (models ?? []).filter { $0.id != recommended }
                    if repair.provider == .openrouter, (models?.count ?? 0) > 30 {
                        Menu {
                            if let recommended { modelButton(recommendedTitle(recommended), .automatic) }
                            let groups = Dictionary(grouping: remaining) { $0.vendor ?? $0.id }
                            ForEach(groups.keys.sorted(), id: \.self) { vendor in
                                Menu(vendor) {
                                    ForEach(groups[vendor] ?? []) { modelButton($0.title, .model($0.id)) }
                                }
                            }
                            Divider()
                            modelButton("Custom…", .custom)
                        } label: {
                            Text(manual ? "Custom…" : (models?.first { $0.id == repair.resolvedModel(catalog: models) }?.title
                                ?? repair.resolvedModel(catalog: models) ?? "Choose a model")).lineLimit(1)
                        }.frame(maxWidth: 260, alignment: .leading).accessibilityLabel("Model")
                    } else {
                        Picker("Model", selection: choice) {
                            if choice.wrappedValue == .none { Text("Choose a model").tag(Choice.none).disabled(true) }
                            if let recommended { Text(recommendedTitle(recommended)).tag(Choice.automatic) }
                            ForEach(remaining) { Text($0.title).tag(Choice.model($0.id)) }
                            Divider()
                            Text("Custom…").tag(Choice.custom)
                        }.labelsHidden().frame(maxWidth: 260, alignment: .leading)
                    }
                }
                if catalogState.status == .loading { ProgressView().controlSize(.small).frame(width: 22) }
                else {
                    Button { catalogs.load(settings, force: true, purpose: purpose) } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.borderless).frame(width: 22).help("Refresh models").accessibilityLabel("Refresh models")
                        .disabled(placeholder != nil || catalogState.status == .unreadableKey)
                }
            }.fixedSize()
            if placeholder == nil && manual {
                TextField("Model ID", text: $draft, prompt: Text(recommended ?? "Model ID")).labelsHidden().textFieldStyle(.roundedBorder).frame(width: 260)
                    .accessibilityLabel("Model ID").autocorrectionDisabled().focused(focused, equals: anchors.model)
                    .onAppear { draft = repair.modelID }
                    .onSubmit { commit(); focused.wrappedValue = nil }
                    .onChange(of: focused.wrappedValue) { old, new in if old == anchors.model && new != anchors.model { commit() } }
            }
            if let note, placeholder == nil {
                Text(note).font(.caption).foregroundStyle(catalogState.status == .failed ? Color.red : .secondary)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 260, alignment: .leading)
                    .accessibilityAddTraits(.updatesFrequently)
            }
        } }
    }

    private func recommendedTitle(_ id: String) -> String {
        (models?.first { $0.id == id }?.title ?? id) + " (Recommended)"
    }

    private func modelButton(_ title: String, _ selection: Choice) -> some View {
        Button { choice.wrappedValue = selection } label: {
            if choice.wrappedValue == selection { Label(title, systemImage: "checkmark") }
            else { Text(title) }
        }
    }

    private func commit() {
        guard repair.mode == .cloud, repair.endpoint == endpoint else { return }
        settings.configuration[keyPath: purpose.configuration].modelID = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        enteringID = false
    }
}
