import SwiftUI

/// The sheets the AI pane opens.
enum AISheet: Identifiable {
    case provider(RepairEndpoint)
    /// Add Provider…, from a task's menu when `purpose` is set, which then routes that task to the new provider.
    case addProvider(TextModelPurpose?)
    case modelIdentifier(TextModelPurpose, RepairEndpoint)

    var id: String {
        switch self {
        case .provider(let endpoint): "provider " + endpoint.baseURL.absoluteString
        case .addProvider(let purpose): "add \(String(describing: purpose))"
        case .modelIdentifier(let purpose, let endpoint): "model \(purpose) " + endpoint.baseURL.absoluteString
        }
    }
}

/// Routes over keys: which model each task uses comes first, then the provider keys those routes draw on, then the
/// apps no model may read.
struct AIPane: View {
    @ObservedObject var settings: DictationSettings
    @ObservedObject var catalogs: CloudModelCatalogStore
    let availability: AppleIntelligenceAvailability
    @State private var sheet: AISheet?
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var configuration: DictationConfiguration { settings.configuration }
    private var entries: [AIProviderEntry] {
        AIProviderEntry.entries(configuration: configuration) { catalogs.state(for: $0) }
    }
    /// What the catalogs must follow: each task's endpoint and whether model processing is allowed.
    private var routeEndpoints: [RepairEndpoint?] {
        TextModelPurpose.allCases.map { configuration.modelProcessingRestricted ? nil : configuration.destination(for: $0) }
    }

    var body: some View {
        Form {
            Section {
                // A missing model and an unusable server URL both show in the Repair menu itself.
                LabeledContent("Repair:") { routeMenu(.repair) }.settingsAnchor(.model).settingsAnchor(.baseURL)
                LabeledContent("Edit selection:") { routeMenu(.selectionEdit) }
                availabilityRow
                Text(configuration.privacySentences.joined(separator: "\n"))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: SettingsListMetrics.width, alignment: .leading)
                    .accessibilityAddTraits(.updatesFrequently)
                if showsFallback {
                    LabeledContent("Fallback:") {
                        Toggle("Use Apple Intelligence when a provider is unreachable", isOn: fallback)
                            .disabled(availability == .disabledInSystemSettings)
                    }
                }
            }
            SettingsGroupSeparator()
            Section {
                ProviderKeyList(entries: entries, open: { sheet = .provider($0) }, add: { sheet = .addProvider(nil) })
                    .settingsAnchor(.key)
            }
            SettingsGroupSeparator()
            Section {
                ApplicationList(settings: settings, exclusions: true)
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: showsFallback)
        .onChange(of: routeEndpoints, initial: true) {
            for purpose in TextModelPurpose.allCases { catalogs.load(settings, purpose: purpose) }
        }
        .onAppear { catalogs.refresh(settings) }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .provider(let endpoint):
                ProviderDetailSheet(settings: settings, catalogs: catalogs, endpoint: endpoint, availability: availability) { self.sheet = nil }
            case .addProvider(let purpose):
                AddProviderSheet(settings: settings, catalogs: catalogs, purpose: purpose) { self.sheet = nil }
            case .modelIdentifier(let purpose, let endpoint):
                ModelIdentifierSheet(endpoint: endpoint, current: currentModelIdentifier(purpose, endpoint)) { identifier in
                    if let identifier { settings.configuration.setRoute(.model(endpoint, identifier), for: purpose) }
                    self.sheet = nil
                }
            }
        }
    }

    private func routeMenu(_ purpose: TextModelPurpose) -> some View {
        AIRoutePopUpButton(contents: menuContents(purpose), choose: { route in
            settings.configuration.setRoute(route, for: purpose)
        }, addProvider: { sheet = .addProvider(purpose) },
           enterModelIdentifier: { sheet = .modelIdentifier(purpose, $0) })
        .fixedSize()
    }

    func menuContents(_ purpose: TextModelPurpose) -> AIRoutePopUpButton.Contents {
        Self.menuContents(purpose, configuration: configuration, entries: entries, catalogs: catalogs, availability: availability)
    }

    /// The task's menu: every listed provider that has a key or needs none, and the one the task uses even without a key.
    static func menuContents(_ purpose: TextModelPurpose, configuration: DictationConfiguration, entries: [AIProviderEntry],
                             catalogs: CloudModelCatalogStore, availability: AppleIntelligenceAvailability) -> AIRoutePopUpButton.Contents {
        let route = configuration.route(for: purpose)
        var selectedModel: String?
        if case .model(let endpoint, _) = route {
            selectedModel = configuration[keyPath: purpose.configuration].resolvedModel(catalog: catalogs.models(for: endpoint))
        }
        let sections = entries.compactMap { entry -> AIRoutePopUpButton.Section? in
            let endpoint = entry.endpoint
            let routed: Bool
            if case .model(endpoint, _) = route { routed = true } else { routed = false }
            guard endpoint.provider == .custom || entry.key != .missing || routed else { return nil }
            let catalog = catalogs.models(for: endpoint), state = catalogs.state(for: endpoint)
            let note: String?
            switch state.status {
            case .needsKey: note = "Add a key in Provider keys"
            case .unreadableKey: note = "Can’t read the saved key"
            case .rejected: note = "The provider rejected the key"
            case .loading where catalog == nil: note = "Loading models…"
            case .failed where catalog == nil: note = "Couldn’t load models"
            case .unlisted: note = "This server doesn’t list models"
            default: note = nil
            }
            return .init(endpoint: endpoint, menu: AIModelMenu.make(for: endpoint, catalog: catalog, selected: routed ? selectedModel : nil),
                         note: note, acceptsModelIdentifier: endpoint.provider == .custom || catalog == nil)
        }
        return .init(purpose: purpose, route: route, selectedModel: selectedModel, availability: availability, sections: sections)
    }

    private func currentModelIdentifier(_ purpose: TextModelPurpose, _ endpoint: RepairEndpoint) -> String {
        guard case .model(endpoint, let identifier) = configuration.route(for: purpose) else { return "" }
        return identifier
    }

    private var showsFallback: Bool {
        availability != .unsupported && TextModelPurpose.allCases.contains { configuration.destination(for: $0) != nil }
    }

    /// One switch for both tasks. It reads as on only when every task that uses a provider may fall back.
    private var fallback: Binding<Bool> {
        Binding(get: {
            guard availability != .disabledInSystemSettings else { return false }
            let cloud = TextModelPurpose.allCases.filter { configuration.destination(for: $0) != nil }
            return cloud.allSatisfy { configuration[keyPath: $0.configuration].offlineFallback }
        }, set: { enabled in
            settings.configuration.textRepair.offlineFallback = enabled
            settings.configuration.selectionEdit.offlineFallback = enabled
        })
    }

    @ViewBuilder private var availabilityRow: some View {
        let usesIntelligence = configuration.route(for: .repair) == .appleIntelligence || configuration.route(for: .selectionEdit) == .appleIntelligence
        if availability == .disabledInSystemSettings {
            SettingsProblemFootnote(problem: .appleIntelligence(chosen: usesIntelligence) {
                openURL(SettingsAttention.appleIntelligenceSettingsURL)
            })
        } else if availability == .preparing && (usesIntelligence || showsFallback) {
            Text("Apple Intelligence is getting ready").font(.caption).foregroundStyle(.secondary)
        } else if availability == .unsupported && usesIntelligence {
            Text("Apple Intelligence is unavailable on this Mac.").font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// The bordered list of providers. Each row opens the provider's sheet; an empty list says so and offers Add Provider….
struct ProviderKeyList: View {
    let entries: [AIProviderEntry]
    let open: (RepairEndpoint) -> Void
    let add: () -> Void
    @State private var listHeight: CGFloat = 0

    var body: some View {
        LabeledContent("Provider keys:") {
            VStack(alignment: .leading, spacing: 6) {
                ScrollView {
                    VStack(spacing: 0) {
                        if entries.isEmpty {
                            emptyRow.padding(.horizontal, SettingsListMetrics.rowHorizontalPadding).padding(.vertical, 5)
                            Divider().padding(.leading, SettingsListMetrics.dividerInset)
                        }
                        ForEach(entries) { entry in
                            row(entry).padding(.horizontal, SettingsListMetrics.rowHorizontalPadding)
                                .padding(.vertical, SettingsListMetrics.rowVerticalPadding)
                            Divider().padding(.leading, SettingsListMetrics.dividerInset)
                        }
                        SettingsListAddRow(title: "Add Provider…", action: add)
                            .padding(.horizontal, SettingsListMetrics.rowHorizontalPadding).padding(.vertical, 5)
                    }
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { listHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(max(listHeight, 30), SettingsListMetrics.maximumHeight))
                .settingsListFrame(firstBaseline: SettingsListMetrics.twoLineBaseline)
                Text("Each key is stored on this Mac and sent only to its provider.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .frame(width: SettingsListMetrics.width, alignment: .leading)
            }
        }
    }

    private func row(_ entry: AIProviderEntry) -> some View {
        Button { open(entry.endpoint) } label: {
            HStack(spacing: 8) {
                ProviderLogoTile(provider: entry.endpoint.provider, size: SettingsListMetrics.iconSize)
                VStack(alignment: .leading, spacing: 0) {
                    Text(entry.endpoint.displayName).lineLimit(1).truncationMode(.middle)
                    Text(entry.usageLabel).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                ProviderKeyStatusLabel(key: entry.key)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(entry.endpoint.displayName), \(entry.usageLabel), \(entry.statusLabel)")
        .accessibilityHint("Shows the key and models for this provider")
        .accessibilityAddTraits(.isButton)
    }

    private var emptyRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "key").font(.system(size: 13)).foregroundStyle(.secondary)
                .frame(width: SettingsListMetrics.iconSize, height: SettingsListMetrics.iconSize)
            VStack(alignment: .leading, spacing: 0) {
                Text("No provider keys").foregroundStyle(.secondary)
                Text("Add one to use a cloud model.").font(.caption).foregroundStyle(.tertiary)
            }
            Spacer()
        }
        .accessibilityElement(children: .combine)
    }
}

struct ProviderKeyStatusLabel: View {
    let key: AIProviderEntry.KeyStatus

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: key == .missing ? "circle" : "circle.fill")
                .font(.system(size: 7, weight: .semibold))
                .foregroundStyle(color)
            Text(key.label).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var color: Color {
        switch key {
        case .saved: .green
        case .rejected: .red
        case .unreadable: .orange
        case .missing: .secondary
        }
    }
}
