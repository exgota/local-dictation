import SwiftUI
import TextProcessing

struct RepairKeyControls: View {
    @ObservedObject var settings: DictationSettings
    @ObservedObject var catalogs: CloudModelCatalogStore
    let purpose: TextModelPurpose
    let endpoint: RepairEndpoint?
    let focused: FocusState<SettingsAnchor?>.Binding
    @State private var draft = ""
    @State private var confirmsRemoval = false
    @State private var feedback = ""
    @State private var feedbackColor = Color.secondary
    @State private var testIdentifier: UUID?

    private var repair: TextRepairConfiguration { settings.configuration[keyPath: purpose.configuration] }
    private var anchors: RepairFieldAnchors { .init(purpose) }
    private var catalogState: CloudModelCatalogStore.State { catalogs.state(for: purpose) }
    private var saved: Bool { catalogState.location != nil }
    private var key: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var modelID: String? { repair.resolvedModel(catalog: catalogs.models(for: repair.endpoint)) }
    private var persistentError: String? {
        if catalogState.status == .unreadableKey { return "Couldn’t read the saved key. Enter it again to replace it." }
        if catalogState.problem == .rejectedKey { return "The provider rejected this key." }
        if catalogState.problem == .missingModel { return "Model not found." }
        return nil
    }

    var body: some View {
        LabeledContent("API key:") { VStack(alignment: .leading, spacing: 6) {
            HStack {
                SecureField("API key", text: $draft, prompt: Text(saved ? "Replace saved key" : (repair.provider == .custom ? "Optional" : "Enter API key")))
                    .labelsHidden().textFieldStyle(.roundedBorder).frame(width: 200).accessibilityLabel("API key for \(repair.provider.displayName)")
                    .focused(focused, equals: anchors.key).onSubmit(save)
                    .onChange(of: draft) { testIdentifier = nil }
                Button("Save", action: save).buttonStyle(.borderedProminent)
                    .keyboardShortcut(focused.wrappedValue == anchors.key ? .defaultAction : nil)
                    .disabled(key.isEmpty || repair.endpoint == nil)
            }
            HStack(spacing: 6) {
                Button("Test") { testIdentifier = UUID() }
                    .disabled((!saved && repair.provider != .custom) || repair.endpoint == nil || modelID == nil
                              || !draft.isEmpty || testIdentifier != nil || catalogState.status == .unreadableKey)
                Button("Remove…") { confirmsRemoval = true }.disabled(!saved && catalogState.status != .unreadableKey)
                Text(testIdentifier != nil ? "Testing connection…" : (persistentError ?? feedback))
                    .font(.caption).foregroundStyle(persistentError == nil ? feedbackColor : .red)
                    .frame(minHeight: 16).accessibilityAddTraits(.updatesFrequently)
            }
        } }
        .alert("Remove the saved API key?", isPresented: $confirmsRemoval) {
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive, action: remove)
        } message: {
            Text("Local Dictation uses this key for Repair and Edit selection with \(repair.provider == .custom ? "this custom provider" : repair.provider.displayName). You can enter a new key in either section.")
        }
        .onChange(of: modelID) { testIdentifier = nil; feedback = "" }
        .onDisappear { draft = ""; testIdentifier = nil }
        .task(id: testIdentifier) {
            guard let id = testIdentifier, let endpoint = repair.endpoint, let modelID else { return }
            let snapshot = repair
            let client = CloudRepairClient(endpoint: endpoint, modelID: modelID, secrets: catalogs.secrets, session: catalogs.session,
                maySend: { @MainActor in
                    !settings.configuration.modelProcessingRestricted
                        && settings.configuration[keyPath: purpose.configuration] == snapshot && snapshot.mode == .cloud
                })
            do {
                try await client.testConnection(purpose: purpose)
                guard testIdentifier == id, !Task.isCancelled else { return }
                catalogs.record(nil, for: snapshot, in: settings, test: true, purpose: purpose)
                feedback = "Connection successful."
                feedbackColor = .green
            } catch {
                guard testIdentifier == id, !Task.isCancelled else { return }
                catalogs.record(error as? TranscriptRepairFailure ?? .provider, for: snapshot, in: settings, test: true, purpose: purpose)
                feedbackColor = .red
                feedback = (error as? TranscriptRepairFailure) == .http(429) ? "Provider rate limit reached. Try again later."
                    : (snapshot.provider == .custom ? "Connection failed. Check the URL and network." : "Connection failed. Check the key and network.")
            }
            testIdentifier = nil
        }
    }

    private func save() {
        guard !key.isEmpty, let account = endpoint?.account, repair.endpoint == endpoint, repair.mode == .cloud else { return }
        testIdentifier = nil
        do {
            try catalogs.secrets.save(key, for: account)
            draft = ""
            catalogs.credentialChanged(for: account, in: settings)
            feedback = catalogState.location == .deviceFile ? "Saved on this Mac" : "Saved in Keychain"
            feedbackColor = .secondary
        } catch { feedback = "Couldn’t save the key."; feedbackColor = .red }
    }

    private func remove() {
        guard let account = endpoint?.account, repair.endpoint == endpoint, repair.mode == .cloud else { return }
        testIdentifier = nil
        do {
            try catalogs.secrets.remove(for: account)
            catalogs.credentialChanged(for: account, in: settings, removed: true)
            draft = ""
            feedback = "Key removed."
            feedbackColor = .secondary
        } catch { feedback = "Couldn’t remove the key."; feedbackColor = .red }
    }
}
