import SwiftUI
import TextProcessing

/// Sheet metrics shared by the provider sheets, in the proportions of the system's account sheets.
private enum ProviderSheetMetrics {
    static let width: CGFloat = 460
    static let fieldWidth: CGFloat = 260
    static let padding: CGFloat = 20
}

/// The result of a connection check, worded for the line under the key.
enum ProviderConnectionResult: Equatable {
    case connected(models: Int)
    case unlisted
    case rejected
    case rateLimited
    case unreachable(custom: Bool)

    init(_ error: Error, custom: Bool) {
        switch error {
        case TranscriptRepairFailure.http(401), TranscriptRepairFailure.http(403): self = .rejected
        case TranscriptRepairFailure.http(404) where custom: self = .unlisted
        case TranscriptRepairFailure.http(429): self = .rateLimited
        default: self = .unreachable(custom: custom)
        }
    }

    var message: String {
        switch self {
        case .connected(let count): count == 1 ? "Connected. 1 model available." : "Connected. \(count) models available."
        case .unlisted: "Connected. This server doesn’t list its models."
        case .rejected: "The provider rejected this key."
        case .rateLimited: "The provider’s rate limit was reached. Try again later."
        case .unreachable(let custom): custom ? "Couldn’t connect. Check the URL and network." : "Couldn’t connect. Check the key and network."
        }
    }

    var succeeded: Bool {
        switch self {
        case .connected, .unlisted: true
        case .rejected, .rateLimited, .unreachable: false
        }
    }
}

/// The header both provider sheets share: the mark on a large tile, the name, and a line beneath it.
private struct ProviderSheetHeader: View {
    let provider: CloudRepairProvider
    let title: String
    let subtitle: String

    var body: some View {
        HStack(spacing: 12) {
            ProviderLogoTile(provider: provider, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).lineLimit(1).truncationMode(.middle)
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// One provider: which tasks use it, its key, a connection check, its server URL when custom, and removal. Removing a
/// provider a task uses moves that task to Apple Intelligence, or to Off, after confirmation.
struct ProviderDetailSheet: View {
    @ObservedObject var settings: DictationSettings
    @ObservedObject var catalogs: CloudModelCatalogStore
    let endpoint: RepairEndpoint
    let availability: AppleIntelligenceAvailability
    let dismiss: () -> Void
    @State private var draftKey = ""
    @State private var draftURL = ""
    @State private var confirmsRemoval = false
    @State private var failure: String?
    @State private var tested = false

    private var entry: AIProviderEntry? {
        AIProviderEntry.entries(configuration: settings.configuration) { catalogs.state(for: $0) }.first { $0.endpoint == endpoint }
    }
    private var state: CloudModelCatalogStore.State { catalogs.state(for: endpoint) }
    private var custom: Bool { endpoint.provider == .custom }
    private var key: String { draftKey.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var urlChanged: Bool {
        custom && CloudRepairProvider.custom.endpoint(customURL: draftURL) != endpoint
    }
    private var hasChanges: Bool { !key.isEmpty || urlChanged }
    private var urlProblem: String? {
        guard custom, !draftURL.isEmpty, case .failure(let reason) = RepairEndpoint.validate(draftURL) else { return nil }
        return reason.rawValue
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ProviderSheetHeader(provider: endpoint.provider, title: endpoint.displayName, subtitle: usedBy)
            Form {
                if custom {
                    LabeledContent("Server URL:") {
                        VStack(alignment: .leading, spacing: 4) {
                            TextField("Server URL", text: $draftURL, prompt: Text("http://localhost:11434/v1"))
                                .labelsHidden().textFieldStyle(.roundedBorder).autocorrectionDisabled()
                                .frame(width: ProviderSheetMetrics.fieldWidth)
                            if let urlProblem { Text(urlProblem).font(.caption).foregroundStyle(.red) }
                        }
                    }
                }
                LabeledContent("API key:") {
                    SecureField("API key", text: $draftKey, prompt: Text(keyPrompt))
                        .labelsHidden().textFieldStyle(.roundedBorder).frame(width: ProviderSheetMetrics.fieldWidth)
                        .accessibilityLabel("API key for \(endpoint.displayName)")
                }
                LabeledContent("Status:") {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            if state.status == .loading {
                                ProgressView().controlSize(.small)
                                Text("Checking…").foregroundStyle(.secondary)
                            } else {
                                ProviderKeyStatusLabel(key: entry?.key ?? .missing)
                            }
                        }
                        .frame(minHeight: 18)
                        if let detail = statusDetail {
                            Text(detail).font(.caption).foregroundStyle(detailIsProblem ? Color.red : .secondary)
                                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: ProviderSheetMetrics.fieldWidth, alignment: .leading)
                                .accessibilityAddTraits(.updatesFrequently)
                        }
                        Button("Test Connection") {
                            tested = true
                            catalogs.load(endpoint, in: settings, force: true)
                        }
                        .disabled(state.status == .loading || state.status == .needsKey || state.status == .unreadableKey || hasChanges)
                        .help(hasChanges ? "Save your changes first" : "Asks the provider for its list of models")
                    }
                }
            }
            .formStyle(.columns)
            if let failure { Text(failure).font(.caption).foregroundStyle(.red) }
            HStack {
                Button("Remove Provider…", role: .destructive) { confirmsRemoval = true }
                Spacer()
                Button("Cancel", action: dismiss).keyboardShortcut(.cancelAction)
                Button(hasChanges ? "Save" : "Done") { hasChanges ? save() : dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(urlProblem != nil)
            }
        }
        .padding(ProviderSheetMetrics.padding)
        .frame(width: ProviderSheetMetrics.width)
        .onAppear { draftURL = custom ? endpoint.baseURL.absoluteString : "" }
        .alert("Remove \(endpoint.displayName)?", isPresented: $confirmsRemoval) {
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive, action: remove)
        } message: {
            Text(removalMessage)
        }
    }

    private var keyPrompt: String {
        if state.location != nil { return "Enter a new key to replace the saved one" }
        return custom ? "Optional" : "Enter API key"
    }

    private var usedBy: String {
        switch entry?.usage.count ?? 0 {
        case 2: "Used by Repair and Edit selection"
        case 1: entry?.usage.contains(.repair) == true ? "Used by Repair" : "Used by Edit selection"
        default: custom ? "OpenAI-compatible server, not in use" : "Not in use"
        }
    }

    private var statusDetail: String? {
        let models = catalogs.models(for: endpoint)?.count
        switch state.status {
        case .needsKey: return "Save a key to use \(endpoint.displayName)."
        case .unreadableKey: return "Couldn’t read the saved key. Enter it again to replace it."
        case .rejected: return ProviderConnectionResult.rejected.message
        case .failed: return ProviderConnectionResult.unreachable(custom: custom).message
        case .unlisted: return ProviderConnectionResult.unlisted.message
        case .loaded:
            let storage = state.location == .deviceFile ? "Stored on this Mac." : (state.location == .keychain ? "Stored in your login Keychain." : nil)
            let listing = models.map { tested ? ProviderConnectionResult.connected(models: $0).message : ($0 == 1 ? "1 model available." : "\($0) models available.") }
            return [storage, listing].compactMap { $0 }.joined(separator: " ")
        case .idle, .loading: return nil
        }
    }

    private var detailIsProblem: Bool { [.rejected, .failed, .unreadableKey].contains(state.status) }

    private func save() {
        failure = nil
        var target = endpoint
        if urlChanged {
            guard settings.configuration.replaceCustomServer(endpoint, with: draftURL),
                  let replacement = CloudRepairProvider.custom.endpoint(customURL: draftURL) else { return }
            catalogs.forget(endpoint)
            target = replacement
        }
        if !key.isEmpty {
            do { try catalogs.secrets.save(key, for: target.account) }
            catch { failure = "Couldn’t save the key."; return }
        }
        catalogs.credentialChanged(for: target.account, in: settings)
        draftKey = ""
        dismiss()
    }

    private var removalMessage: String {
        var sentences: [String] = []
        if state.location != nil || !custom { sentences.append("Its API key will be deleted from this Mac.") }
        let usage = entry?.usage ?? []
        if !usage.isEmpty {
            let local = DictationConfiguration.mayChooseAppleIntelligence(availability)
            let tasks = usage.count == 2 ? "Repair and Edit selection" : (usage.contains(.repair) ? "Repair" : "Edit selection")
            if local { sentences.append("\(tasks) will switch to Apple Intelligence.") }
            else if usage.contains(.repair) { sentences.append("Repair will turn off" + (usage.count == 2 ? " and Edit selection will follow it." : ".")) }
            else { sentences.append("Edit selection will follow Repair.") }
        }
        return sentences.joined(separator: " ")
    }

    private func remove() {
        failure = nil
        var updated = settings.configuration
        updated.removeProvider(endpoint, availability: availability)
        let removesKey = !updated.usesCredential(endpoint.account)
        if removesKey {
            do { try catalogs.secrets.remove(for: endpoint.account) }
            catch { failure = "Couldn’t remove the key."; return }
        }
        settings.configuration = updated
        if custom { catalogs.forget(endpoint) }
        if removesKey { catalogs.credentialChanged(for: endpoint.account, in: settings, removed: true) }
        dismiss()
    }
}

/// Add Provider…: choose a provider, give a server URL for a custom one, enter a key (optional for a local server such
/// as Ollama), optionally check it, and add. Adding loads the provider's models at once.
struct AddProviderSheet: View {
    @ObservedObject var settings: DictationSettings
    @ObservedObject var catalogs: CloudModelCatalogStore
    let purpose: TextModelPurpose?
    let dismiss: () -> Void
    @State private var provider: CloudRepairProvider = .anthropic
    @State private var serverURL = ""
    @State private var draftKey = ""
    @State private var testing = false
    @State private var result: ProviderConnectionResult?
    @State private var failure: String?

    /// Presets that already have a saved key are edited from their own row, so only the others are offered.
    private var choices: [CloudRepairProvider] {
        [.anthropic, .openai, .openrouter].filter { provider in
            provider.endpoint().map { catalogs.state(for: $0).location == nil } ?? true
        } + [.custom]
    }
    private var key: String { draftKey.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var endpoint: RepairEndpoint? { provider.endpoint(customURL: serverURL) }
    private var canAdd: Bool { endpoint != nil && (provider == .custom || !key.isEmpty) }
    private var urlProblem: String? {
        guard provider == .custom, !serverURL.isEmpty, case .failure(let reason) = RepairEndpoint.validate(serverURL) else { return nil }
        return reason.rawValue
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ProviderSheetHeader(provider: provider, title: "Add Provider",
                                subtitle: provider == .custom ? "Any server with an OpenAI-compatible API" : "Uses the key from your \(provider.shortName) account")
            Form {
                Picker("Provider:", selection: $provider) {
                    ForEach(choices, id: \.self) { choice in
                        Label {
                            Text(choice == .custom ? "Custom Server" : choice.shortName)
                        } icon: {
                            Image(nsImage: ProviderMark.templateImage(for: choice))
                        }
                        .tag(choice)
                    }
                }
                .fixedSize()
                if provider == .custom {
                    LabeledContent("Server URL:") {
                        VStack(alignment: .leading, spacing: 4) {
                            TextField("Server URL", text: $serverURL, prompt: Text("http://localhost:11434/v1"))
                                .labelsHidden().textFieldStyle(.roundedBorder).autocorrectionDisabled()
                                .frame(width: ProviderSheetMetrics.fieldWidth)
                            if let urlProblem { Text(urlProblem).font(.caption).foregroundStyle(.red) }
                        }
                    }
                }
                LabeledContent("API key:") {
                    VStack(alignment: .leading, spacing: 4) {
                        SecureField("API key", text: $draftKey, prompt: Text(provider == .custom ? "Optional" : "Required"))
                            .labelsHidden().textFieldStyle(.roundedBorder).frame(width: ProviderSheetMetrics.fieldWidth)
                            .accessibilityLabel("API key for \(provider == .custom ? "the custom server" : provider.shortName)")
                        if provider == .custom {
                            Text("Local servers such as Ollama need no key.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                LabeledContent("") {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Button("Test Connection", action: test).disabled(!canAdd || testing)
                            if testing { ProgressView().controlSize(.small) }
                        }
                        if let result {
                            Text(result.message).font(.caption).foregroundStyle(result.succeeded ? Color.secondary : .red)
                                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: ProviderSheetMetrics.fieldWidth, alignment: .leading)
                                .accessibilityAddTraits(.updatesFrequently)
                        }
                    }
                }
            }
            .formStyle(.columns)
            if let failure { Text(failure).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel", action: dismiss).keyboardShortcut(.cancelAction)
                Button("Add", action: add).keyboardShortcut(.defaultAction).disabled(!canAdd)
            }
        }
        .padding(ProviderSheetMetrics.padding)
        .frame(width: ProviderSheetMetrics.width)
        .onAppear { provider = choices.first ?? .custom }
        .onChange(of: provider) { result = nil }
        .onChange(of: draftKey) { result = nil }
        .onChange(of: serverURL) { result = nil }
    }

    /// Asks for the model list with the draft key. Nothing is saved.
    private func test() {
        guard let endpoint else { return }
        testing = true
        result = nil
        let key = key, session = catalogs.session
        Task {
            do {
                let models = try await CloudModelCatalog.fetch(endpoint: endpoint, key: key.isEmpty ? nil : key, session: session, mayLoad: { true })
                result = .connected(models: models.count)
            } catch {
                result = ProviderConnectionResult(error, custom: endpoint.provider == .custom)
            }
            testing = false
        }
    }

    private func add() {
        guard let endpoint else { return }
        failure = nil
        if !key.isEmpty {
            do { try catalogs.secrets.save(key, for: endpoint.account) }
            catch { failure = "Couldn’t save the key."; return }
        }
        var updated = settings.configuration
        if endpoint.provider == .custom { updated.addCustomServer(endpoint.baseURL.absoluteString) }
        if let purpose { updated.setRoute(.model(endpoint, ""), for: purpose) }
        settings.configuration = updated
        catalogs.credentialChanged(for: endpoint.account, in: settings)
        dismiss()
    }
}

/// Other Model…: a model ID the provider does not list, such as one a local server loads on request.
struct ModelIdentifierSheet: View {
    let endpoint: RepairEndpoint
    let current: String
    let finish: (String?) -> Void
    @State private var identifier = ""

    private var trimmed: String { identifier.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ProviderSheetHeader(provider: endpoint.provider, title: "Other Model", subtitle: endpoint.displayName)
            Form {
                LabeledContent("Model ID:") {
                    TextField("Model ID", text: $identifier, prompt: Text(endpoint.provider.recommendedModel ?? "model-name"))
                        .labelsHidden().textFieldStyle(.roundedBorder).autocorrectionDisabled()
                        .frame(width: ProviderSheetMetrics.fieldWidth)
                        .onSubmit { if !trimmed.isEmpty { finish(trimmed) } }
                }
            }
            .formStyle(.columns)
            HStack {
                Spacer()
                Button("Cancel") { finish(nil) }.keyboardShortcut(.cancelAction)
                Button("Use Model") { finish(trimmed) }.keyboardShortcut(.defaultAction).disabled(trimmed.isEmpty)
            }
        }
        .padding(ProviderSheetMetrics.padding)
        .frame(width: 400)
        .onAppear { identifier = current }
    }
}
